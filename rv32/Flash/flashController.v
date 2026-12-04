`timescale 1ns / 1ps
`default_nettype none

// Two software-managed 2-KiB windows over an 8-MiB byte-addressed SPI NOR.
// CPU responses are finite. Fault IRQ is armed after the CPU-side handshake.
module flashController #(
    parameter [31:0] CPU_BASE = 32'h1000_0000,
    parameter [31:0] CAPACITY = 32'h0080_0000,
    parameter integer SPI_HALF_PERIOD = 2,
    parameter integer TIMEOUT_CYCLES = 40_000_000
) (
    input wire clk, reset_n,
    input wire mem_valid, mem_instr,
    output reg mem_ready,
    input wire [31:0] mem_addr, mem_wdata,
    input wire [3:0] mem_wstrb,
    output reg [31:0] mem_rdata,
    input wire mem_response_done,
    input wire cfg_valid,
    output reg cfg_ready,
    input wire [11:0] cfg_addr,
    input wire [31:0] cfg_wdata,
    input wire [3:0] cfg_wstrb,
    output reg [31:0] cfg_rdata,
    output wire irq,
    output wire spi_cs_n, spi_clk, spi_mosi,
    input wire spi_miso
);
    localparam C_IDLE=0, C_READ0=1, C_WAIT0=2, C_WAIT1=3,
               C_WRITE0=4, C_WRITE1=5, C_RESPONSE=6,
               C_WRITE_GAP=7, C_WRITE_DONE=8;
    localparam Q_IDLE=0, Q_POLL=1, Q_POLL_WAIT=2, Q_READ=3,
               Q_READ_WAIT=4, Q_READ_FINISH=5, Q_WREN=6, Q_WREN_WAIT=7,
               Q_ERASE=8, Q_ERASE_WAIT=9, Q_PROGRAM=10, Q_PROGRAM_WAIT=11,
               Q_ID=12, Q_ID_WAIT=13, Q_CLEAR=14, Q_WEL=15, Q_WEL_WAIT=16,
               Q_VERIFY=17, Q_VERIFY_WAIT=18, Q_VERIFY_FINISH=19;
    localparam A_LOAD=0, A_BACKUP=1, A_PROGRAM=2, A_NEXT_PAGE=3, A_ID=4;
    localparam F_MISS=32'h1, F_BUSY=32'h2, F_EXEC=32'h4,
               F_COMMAND=32'h8, F_DONE=32'h10;
    reg [3:0] cpu_state;
    reg [4:0] command_state /* synthesis syn_encoding="onehot" */;
    reg [2:0] poll_action;
    reg [1:0] phase;
    reg [31:0] requested0, requested1;
    reg [11:0] resident0, resident1;
    wire [31:0] active0={9'd0,resident0,11'd0};
    wire [31:0] active1={9'd0,resident1,11'd0};
    reg [1:0] valid, dirty;
    reg selected, enable_execute, load_execute;
    reg cpu_bank, cpu_instruction, cpu_execute;
    reg [9:0] cpu_index;
    reg [31:0] cpu_data;
    reg [3:0] cpu_mask;
    reg [15:0] cpu_low;
    reg [1:0] cpu_low_execute;
    reg [3:0] cpu_write_execute;
    reg cfg_seen;
    reg [31:0] cfg_read_value;
    reg source_bank, operation_execute, backup_read;
    reg [23:0] operation_offset, sector_offset;
    reg [11:0] read_count;
    reg [9:0] clear_index;
    reg [7:0] low_byte;
    reg [3:0] program_page;
    reg [8:0] program_count;
    reg [15:0] program_word;
    reg word_valid, read_pending;
    function integer counter_width;
        input integer maximum;
        begin counter_width=0;
            while(maximum>0) begin counter_width=counter_width+1; maximum=maximum>>1; end
        end
    endfunction
    reg [counter_width(TIMEOUT_CYCLES)-1:0] command_timer;
    reg [31:0] result, jedec_id;
    reg timed_out, verify_failed;
    reg [31:0] irq_flags, irq_enable, fault_address, fault_info, fault_data;
    reg irq_armed, access_fault_pending;
    reg [31:0] events, clear_events;
    wire command_busy = command_state != Q_IDLE;
    wire hit0 = valid[0] && mem_addr[31:11] == active0[31:11];
    wire hit1 = valid[1] && mem_addr[31:11] == active1[31:11];
    wire [31:0] requested = selected ? requested1 : requested0;
    wire [31:0] current = selected ? active1 : active0;
    wire [31:0] other = selected ? active0 : active1;
    wire [31:0] status = {23'd0, dirty, valid, command_busy,
                         command_busy && phase==3,
                         command_busy && phase==2,
                         command_busy && phase==1,
                         command_busy && phase==0};
    assign irq = irq_armed && |(irq_flags & irq_enable);

    reg spi_start, spi_addressed;
    reg [7:0] spi_opcode;
    reg [23:0] spi_address;
    reg [12:0] spi_read_length;
    reg [8:0] spi_write_length;
    wire spi_busy, spi_done, spi_rx_valid, spi_tx_ready;
    wire [7:0] spi_rx_data;
    wire spi_tx_valid = word_valid && program_count < 256;
    wire [7:0] spi_tx_data = program_count[0] ? program_word[15:8] : program_word[7:0];
    flashSpi #(.HALF_PERIOD(SPI_HALF_PERIOD)) serial (
        .clk(clk), .reset_n(reset_n), .start(spi_start),
        .opcode(spi_opcode), .has_address(spi_addressed), .address(spi_address),
        .read_length(spi_read_length), .write_length(spi_write_length),
        .busy(spi_busy), .done(spi_done),
        .tx_data(spi_tx_data), .tx_valid(spi_tx_valid), .tx_ready(spi_tx_ready),
        .rx_data(spi_rx_data), .rx_valid(spi_rx_valid),
        .spi_cs_n(spi_cs_n), .spi_clk(spi_clk), .spi_mosi(spi_mosi), .spi_miso(spi_miso)
    );

    reg ram_we, ram_wbank, ram_re, ram_rbank;
    reg [9:0] ram_windex, ram_rindex;
    reg [15:0] ram_wdata;
    reg [1:0] ram_wexecute;
    wire [15:0] ram_rdata;
    wire [1:0] ram_rexecute;
    flashWindowRam storage (
        .clk(clk), .write_enable(ram_we), .write_bank(ram_wbank),
        .write_index(ram_windex), .write_data(ram_wdata),
        .write_execute(ram_wexecute),
        .read_enable(ram_re), .read_bank(ram_rbank), .read_index(ram_rindex),
        .read_data(ram_rdata), .read_execute(ram_rexecute)
    );
    // Busy commands own RAM; CPU faults never touch it. No third block RAM.
    always @* begin
        ram_we=0; ram_re=0; ram_wbank=cpu_bank; ram_rbank=cpu_bank;
        ram_windex=cpu_index; ram_rindex=cpu_index;
        ram_wdata=cpu_data[15:0];
        ram_wexecute=cpu_write_execute[1:0];
        if (cpu_state==C_READ0) ram_re=1;
        if (cpu_state==C_WAIT0) begin ram_re=1; ram_rindex=cpu_index+1'b1; end
        if (cpu_state==C_WRITE0) ram_we=|cpu_mask[1:0];
        if (cpu_state==C_WRITE1 || cpu_state==C_WRITE_DONE) begin
            ram_we=(cpu_state==C_WRITE1) && |cpu_mask[3:2];
            ram_windex=cpu_index+1'b1;
            ram_wdata=cpu_data[31:16]; ram_wexecute=cpu_write_execute[3:2];
        end
        if (command_state==Q_READ_WAIT && spi_rx_valid && read_count[0]) begin
            ram_we=1; ram_wbank=backup_read ? !source_bank : source_bank;
            ram_windex=read_count[10:1]; ram_wdata={spi_rx_data,low_byte};
            ram_wexecute={2{operation_execute && !backup_read}};
        end
        if (command_state==Q_VERIFY_WAIT && spi_rx_valid && !read_count[0]) begin
            ram_re=1;
            ram_rbank=(read_count[11]==operation_offset[11]) ? source_bank : !source_bank;
            ram_rindex=read_count[10:1];
        end
        if (command_state==Q_CLEAR) begin
            ram_we=1; ram_wbank=source_bank; ram_windex=clear_index;
            ram_wdata=16'hffff; ram_wexecute=0;
        end
        if (command_state==Q_PROGRAM_WAIT && !word_valid && !read_pending && program_count<256) begin
            ram_re=1;
            ram_rbank=(program_page[3]==operation_offset[11]) ? source_bank : !source_bank;
            ram_rindex={program_page[2:0],program_count[7:1]};
        end
    end

    always @* begin
        case (cfg_addr)
            12'h000: cfg_read_value=32'h464c_5331; // FLS1
            12'h004: cfg_read_value=status;
            12'h00c: cfg_read_value={31'd0,selected};
            12'h010: cfg_read_value=requested0;
            12'h014: cfg_read_value=requested1;
            12'h018: cfg_read_value=active0;
            12'h01c: cfg_read_value=active1;
            12'h020: cfg_read_value={28'd0,dirty,valid};
            12'h024: cfg_read_value={31'd0,enable_execute};
            12'h028: cfg_read_value=irq_flags;
            12'h030: cfg_read_value=fault_address;
            12'h034: cfg_read_value=fault_info;
            12'h038: cfg_read_value=fault_data;
            12'h03c: cfg_read_value=result;
            12'h040: cfg_read_value={31'd0,load_execute};
            12'h044: cfg_read_value=jedec_id;
            12'h048: cfg_read_value=irq_enable;
            12'h04c: cfg_read_value=CAPACITY;
            default: cfg_read_value=0;
        endcase
    end

    task access_fault;
        input [31:0] cause;
        begin
            events=events|cause;
            if (!(|irq_flags[3:0])) begin
                irq_armed<=0;
                fault_address<=CPU_BASE+mem_addr;
                fault_info<={26'd0,mem_wstrb,|mem_wstrb,mem_instr};
                fault_data<=mem_wdata;
            end
            access_fault_pending<=1;
            // Self-loop for denied fetch: never execute protected bytes, even
            // with IRQ masked. Data reads return zero; denied stores are dropped.
            mem_rdata<=mem_instr ? 32'h0000_006f : 32'd0;
            mem_ready<=1; cpu_state<=C_RESPONSE;
        end
    endtask

    always @(posedge clk) begin
        mem_ready<=0; cfg_ready<=0; spi_start<=0;
        events=0; clear_events=0;
        if (!reset_n) begin
            cpu_state<=C_IDLE; command_state<=Q_IDLE; phase<=0; poll_action<=0;
            requested0<=0; requested1<=32'h800; resident0<=0; resident1<=0;
            valid<=0; dirty<=0; selected<=0; enable_execute<=0; load_execute<=0;
            cfg_seen<=0; cpu_bank<=0; cpu_index<=0; cpu_data<=0; cpu_mask<=0;
            cpu_instruction<=0; cpu_execute<=0; cpu_low<=0;
            cpu_low_execute<=0; cpu_write_execute<=0;
            mem_rdata<=0; cfg_rdata<=0; source_bank<=0; operation_execute<=0; backup_read<=0;
            operation_offset<=0; sector_offset<=0; read_count<=0; low_byte<=0;
            program_page<=0; program_count<=0; program_word<=0;
            word_valid<=0; read_pending<=0; clear_index<=0;
            command_timer<=0; result<=0; jedec_id<=0; timed_out<=0; verify_failed<=0;
            irq_flags<=0; irq_enable<=32'hf; irq_armed<=0; access_fault_pending<=0;
            fault_address<=0; fault_info<=0; fault_data<=0;
            spi_addressed<=0; spi_opcode<=0; spi_address<=0;
            spi_read_length<=0; spi_write_length<=0;
        end else begin
            if (access_fault_pending && mem_response_done) begin
                access_fault_pending<=0; irq_armed<=1;
            end
            case (cpu_state)
                C_IDLE: if (mem_valid) begin
                    if (command_busy) access_fault(F_BUSY);
                    else if (mem_addr>=CAPACITY || !(hit0||hit1)) access_fault(F_MISS);
                    else begin
                        cpu_bank<=hit1; cpu_index<={mem_addr[10:2],1'b0};
                        cpu_data<=mem_wdata; cpu_mask<=mem_wstrb;
                        cpu_instruction<=mem_instr; cpu_execute<=enable_execute;
                        cpu_write_execute<={4{enable_execute}};
                        // Full words overwrite every byte and execution bit.
                        // Partial writes first read both old 18-bit entries.
                        cpu_state<=(&mem_wstrb) ? C_WRITE0 : C_READ0;
                    end
                end
                C_READ0: cpu_state<=C_WAIT0;
                C_WAIT0: begin
                    cpu_low<=ram_rdata; cpu_low_execute<=ram_rexecute;
                    cpu_state<=C_WAIT1;
                end
                C_WAIT1: begin
                    if (|cpu_mask) begin
                        // Preserve unselected data AND its per-byte execute bit.
                        // RAM receives only complete 18-bit writes afterwards.
                        cpu_data<={cpu_mask[3] ? cpu_data[31:24] : ram_rdata[15:8],
                                   cpu_mask[2] ? cpu_data[23:16] : ram_rdata[7:0],
                                   cpu_mask[1] ? cpu_data[15:8] : cpu_low[15:8],
                                   cpu_mask[0] ? cpu_data[7:0] : cpu_low[7:0]};
                        cpu_write_execute<={cpu_mask[3] ? cpu_execute : ram_rexecute[1],
                                            cpu_mask[2] ? cpu_execute : ram_rexecute[0],
                                            cpu_mask[1] ? cpu_execute : cpu_low_execute[1],
                                            cpu_mask[0] ? cpu_execute : cpu_low_execute[0]};
                        cpu_state<=C_WRITE0;
                    end else if (cpu_instruction && !((&cpu_low_execute) && (&ram_rexecute)))
                        access_fault(F_EXEC);
                    else begin
                        mem_rdata<={ram_rdata,cpu_low}; mem_ready<=1; cpu_state<=C_RESPONSE;
                    end
                end
                // Hold each entry's address/data through its write edge, leave
                // a full idle cycle between entries, and ACK only after both
                // physical writes are complete. CPU back-to-back stores wait.
                C_WRITE0: cpu_state<=C_WRITE_GAP;
                C_WRITE_GAP: cpu_state<=C_WRITE1;
                C_WRITE1: cpu_state<=C_WRITE_DONE;
                C_WRITE_DONE: begin
                    dirty[cpu_bank]<=1; mem_ready<=1; mem_rdata<=0; cpu_state<=C_RESPONSE;
                end
                C_RESPONSE: if (!mem_valid) cpu_state<=C_IDLE;
                default: cpu_state<=C_IDLE;
            endcase

            if (!cfg_valid) cfg_seen<=0;
            if (cfg_valid && !cfg_seen) begin
                cfg_seen<=1; cfg_ready<=1; cfg_rdata<=cfg_read_value;
                if (|cfg_wstrb) begin
                    case(cfg_addr)
                        12'h00c: if(cfg_wstrb[0]) selected<=cfg_wdata[0];
                        12'h010: begin
                            if(cfg_wstrb[0]) requested0[7:0]<=cfg_wdata[7:0];
                            if(cfg_wstrb[1]) requested0[15:8]<=cfg_wdata[15:8];
                            if(cfg_wstrb[2]) requested0[23:16]<=cfg_wdata[23:16];
                            if(cfg_wstrb[3]) requested0[31:24]<=cfg_wdata[31:24];
                        end
                        12'h014: begin
                            if(cfg_wstrb[0]) requested1[7:0]<=cfg_wdata[7:0];
                            if(cfg_wstrb[1]) requested1[15:8]<=cfg_wdata[15:8];
                            if(cfg_wstrb[2]) requested1[23:16]<=cfg_wdata[23:16];
                            if(cfg_wstrb[3]) requested1[31:24]<=cfg_wdata[31:24];
                        end
                        12'h024: if(cfg_wstrb[0]) enable_execute<=cfg_wdata[0];
                        12'h040: if(cfg_wstrb[0]) load_execute<=cfg_wdata[0];
                        12'h048: if(cfg_wstrb[0]) irq_enable<={28'd0,cfg_wdata[3:0]};
                        12'h02c: if(cfg_wstrb[0]) clear_events=cfg_wdata & 32'h1f;
                        12'h008: if(cfg_wstrb[0]) begin
                            if(command_busy || cpu_state!=C_IDLE || mem_valid) begin
                                events=events|F_COMMAND; result<=1; irq_armed<=1;
                            end else if(cfg_wdata==3) begin
                                valid[selected]<=0; dirty[selected]<=0; result<=0;
                            end else if(cfg_wdata==5) begin
                                command_state<=Q_POLL; poll_action<=A_ID;
                                phase<=0; command_timer<=0; timed_out<=0; result<=0;
                            end else if(cfg_wdata==2 && valid[selected]) begin
                                source_bank<=selected; operation_offset<={1'b0,current[22:11],11'd0};
                                sector_offset<={current[23:12],12'd0};
                                valid[!selected]<=0; dirty[!selected]<=0;
                                backup_read<=1; operation_execute<=0;
                                command_state<=Q_POLL; poll_action<=A_BACKUP;
                                phase<=0; command_timer<=0; timed_out<=0; result<=0;
                            end else if((cfg_wdata==1 || cfg_wdata==4) && requested<CAPACITY &&
                                        requested[10:0]==0 && !dirty[selected] &&
                                        !(valid[!selected] && requested==other)) begin
                                source_bank<=selected; operation_offset<={1'b0,requested[22:11],11'd0};
                                operation_execute<=load_execute; backup_read<=0;
                                valid[selected]<=0; dirty[selected]<=0;
                                command_timer<=0; timed_out<=0; result<=0;
                                if(cfg_wdata==4) begin clear_index<=0; phase<=0; command_state<=Q_CLEAR; end
                                else begin phase<=0; command_state<=Q_POLL; poll_action<=A_LOAD; end
                            end else begin events=events|F_COMMAND; result<=2; irq_armed<=1; end
                        end
                        default: begin end
                    endcase
                end
            end

            if(command_busy && !timed_out) begin
                command_timer<=command_timer+1'b1;
                if(command_timer==TIMEOUT_CYCLES-1) begin
                    timed_out<=1; result<=3; events=events|F_COMMAND; irq_armed<=1;
                end
            end
            case(command_state)
                Q_POLL: if(!spi_busy) begin
                    spi_opcode<=8'h05; spi_addressed<=0; spi_read_length<=1; spi_write_length<=0;
                    spi_start<=1; command_state<=Q_POLL_WAIT;
                end
                Q_POLL_WAIT: if(spi_done) begin
                    if(spi_rx_data[0]) command_state<=Q_POLL;
                    else if(timed_out) begin command_state<=Q_IDLE; events=events|F_DONE; end
                    else case(poll_action)
                        A_LOAD,A_BACKUP: begin phase<=1; command_state<=Q_READ; end
                        A_PROGRAM: begin phase<=3; program_page<=0; command_state<=Q_WREN; end
                        A_NEXT_PAGE: begin
                            if(program_page==15) begin
                                phase<=1; command_state<=Q_VERIFY;
                            end else begin program_page<=program_page+1'b1; command_state<=Q_WREN; end
                        end
                        default: command_state<=Q_ID;
                    endcase
                end
                Q_READ: if(!spi_busy) begin
                    spi_opcode<=8'h03; spi_addressed<=1;
                    spi_address<=backup_read ? (sector_offset | (operation_offset[11] ? 24'h0 : 24'h800)) : operation_offset;
                    spi_read_length<=2048; spi_write_length<=0; spi_start<=1;
                    read_count<=0; command_state<=Q_READ_WAIT;
                end
                Q_READ_WAIT: begin
                    if(spi_rx_valid) begin
                        if(!read_count[0]) low_byte<=spi_rx_data;
                        read_count<=read_count+1'b1;
                    end
                    if(spi_done) command_state<=Q_READ_FINISH;
                end
                Q_READ_FINISH: begin
                    if(timed_out) begin command_state<=Q_IDLE; events=events|F_DONE; end
                    else if(backup_read) begin phase<=2; command_state<=Q_WREN; end
                    else begin
                        valid[source_bank]<=1;
                        if(source_bank) resident1<=operation_offset[22:11]; else resident0<=operation_offset[22:11];
                        command_state<=Q_IDLE; events=events|F_DONE;
                    end
                end
                Q_WREN: if(!spi_busy) begin
                    spi_opcode<=8'h06; spi_addressed<=0; spi_read_length<=0; spi_write_length<=0;
                    spi_start<=1; command_state<=Q_WREN_WAIT;
                end
                Q_WREN_WAIT: if(spi_done) command_state<=Q_WEL;
                Q_WEL: if(!spi_busy) begin
                    spi_opcode<=8'h05; spi_addressed<=0; spi_read_length<=1; spi_write_length<=0;
                    spi_start<=1; command_state<=Q_WEL_WAIT;
                end
                Q_WEL_WAIT: if(spi_done) begin
                    if(timed_out) begin command_state<=Q_IDLE; events=events|F_DONE; end
                    else if(!spi_rx_data[1]) begin
                        result<=4; events=events|F_COMMAND; irq_armed<=1; command_state<=Q_IDLE;
                    end else command_state<=phase==2 ? Q_ERASE : Q_PROGRAM;
                end
                Q_ERASE: if(!spi_busy) begin
                    spi_opcode<=8'h20; spi_addressed<=1; spi_address<=sector_offset;
                    spi_read_length<=0; spi_write_length<=0; spi_start<=1; command_state<=Q_ERASE_WAIT;
                end
                Q_ERASE_WAIT: if(spi_done) begin command_state<=Q_POLL; poll_action<=A_PROGRAM; end
                Q_PROGRAM: if(!spi_busy) begin
                    spi_opcode<=8'h02; spi_addressed<=1; spi_address<={sector_offset[23:12],program_page,8'd0};
                    spi_read_length<=0; spi_write_length<=256; spi_start<=1;
                    program_count<=0; word_valid<=0; read_pending<=0; command_state<=Q_PROGRAM_WAIT;
                end
                Q_PROGRAM_WAIT: begin
                    if(ram_re) read_pending<=1;
                    if(read_pending) begin program_word<=ram_rdata; word_valid<=1; read_pending<=0; end
                    if(spi_tx_ready && spi_tx_valid) begin
                        program_count<=program_count+1'b1;
                        if(program_count[0]) word_valid<=0;
                    end
                    if(spi_done) begin command_state<=Q_POLL; poll_action<=A_NEXT_PAGE; end
                end
                Q_VERIFY: if(!spi_busy) begin
                    spi_opcode<=8'h03; spi_addressed<=1; spi_address<=sector_offset;
                    spi_read_length<=4096; spi_write_length<=0; spi_start<=1;
                    read_count<=0; verify_failed<=0; command_state<=Q_VERIFY_WAIT;
                end
                Q_VERIFY_WAIT: begin
                    if(spi_rx_valid) begin
                        if(!read_count[0]) low_byte<=spi_rx_data;
                        else if({spi_rx_data,low_byte}!=ram_rdata) verify_failed<=1;
                        read_count<=read_count+1'b1;
                    end
                    if(spi_done) command_state<=Q_VERIFY_FINISH;
                end
                Q_VERIFY_FINISH: begin
                    command_state<=Q_IDLE; events=events|F_DONE;
                    if(verify_failed) begin result<=5; events=events|F_COMMAND; irq_armed<=1; end
                    else if(!timed_out) dirty[source_bank]<=0;
                end
                Q_ID: if(!spi_busy) begin
                    spi_opcode<=8'h9f; spi_addressed<=0; spi_read_length<=3; spi_write_length<=0;
                    spi_start<=1; jedec_id<=0; command_state<=Q_ID_WAIT;
                end
                Q_ID_WAIT: begin
                    if(spi_rx_valid) jedec_id<={8'd0,jedec_id[15:0],spi_rx_data};
                    if(spi_done) begin command_state<=Q_IDLE; events=events|F_DONE; end
                end
                Q_CLEAR: begin
                    clear_index<=clear_index+1'b1;
                    if(clear_index==1023) begin
                        valid[source_bank]<=1; dirty[source_bank]<=1;
                        if(source_bank) resident1<=operation_offset[22:11]; else resident0<=operation_offset[22:11];
                        command_state<=Q_IDLE; events=events|F_DONE;
                    end
                end
                default: begin end
            endcase
            irq_flags<=(irq_flags & ~clear_events)|events;
        end
    end
endmodule
`default_nettype wire
