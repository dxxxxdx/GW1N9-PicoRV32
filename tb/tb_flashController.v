`timescale 1ns / 1ps
module tb_flashController;
    reg clk=0, reset_n=0;
    always #5 clk=~clk;
    GSR GSR(.GSRI(1'b1));
    reg mem_valid=0, mem_instr=0;
    reg [31:0] mem_addr=0, mem_wdata=0;
    reg [3:0] mem_wstrb=0;
    wire mem_ready; wire [31:0] mem_rdata;
    reg response_done=0;
    reg cfg_valid=0;
    reg [11:0] cfg_addr=0;
    reg [31:0] cfg_wdata=0;
    reg [3:0] cfg_wstrb=0;
    wire cfg_ready; wire [31:0] cfg_rdata;
    wire irq, cs_n, sck, mosi, miso;
    flashController #(.SPI_HALF_PERIOD(1),.TIMEOUT_CYCLES(1000000)) dut(
        .clk(clk),.reset_n(reset_n),.mem_valid(mem_valid),.mem_instr(mem_instr),
        .mem_addr(mem_addr),.mem_wdata(mem_wdata),.mem_wstrb(mem_wstrb),
        .mem_ready(mem_ready),.mem_rdata(mem_rdata),.mem_response_done(response_done),
        .cfg_valid(cfg_valid),.cfg_ready(cfg_ready),.cfg_addr(cfg_addr),
        .cfg_wdata(cfg_wdata),.cfg_wstrb(cfg_wstrb),.cfg_rdata(cfg_rdata),
        .irq(irq),.spi_cs_n(cs_n),.spi_clk(sck),.spi_mosi(mosi),.spi_miso(miso));
    spiNorModel chip(.cs_n(cs_n),.sck(sck),.mosi(mosi),.miso(miso));
    reg [31:0] value, flags;
    reg [7:0] preserved[0:2047];
    integer i, n;
    task masked_store_cases;
        input [31:0] address;
        reg [31:0] saved, expected;
        integer mask, lane;
        begin
            memory_access(address,0,0,0); saved=value;
            for(mask=1;mask<16;mask=mask+1) begin
                memory_access(address,32'h11223344,15,0);
                memory_access(address,32'ha1b2c3d4,mask,0);
                expected=32'h11223344;
                for(lane=0;lane<4;lane=lane+1)
                    if(mask & (1<<lane)) expected[lane*8 +: 8]=(32'ha1b2c3d4 >> (lane*8));
                memory_access(address,0,0,0);
                if(value!==expected)
                    $fatal(1,"partial store corrupted adjacent bytes addr=%h mask=%h got=%h expected=%h",address,mask,value,expected);
            end
            memory_access(address,saved,15,0);
        end
    endtask
    task cfg;
        input [11:0] a; input [31:0] d; input write_access;
        begin
            @(negedge clk); cfg_addr=a;cfg_wdata=d;cfg_wstrb=write_access?15:0;cfg_valid=1;
            @(posedge clk); while(!cfg_ready) @(posedge clk);
            value=cfg_rdata;
            @(negedge clk);cfg_valid=0;cfg_wstrb=0;
            repeat(2) @(posedge clk);
        end
    endtask
    task memory_access;
        input [31:0] a,d; input [3:0] mask; input instruction;
        begin
            @(negedge clk);mem_valid=1;mem_addr=a;mem_wdata=d;mem_wstrb=mask;mem_instr=instruction;
            @(posedge clk);while(!mem_ready) @(posedge clk);
            value=mem_rdata;
            // Simulate the extra router response register: IRQ must not fire early.
            @(negedge clk);mem_valid=0;
            if(dut.access_fault_pending && irq) $fatal(1,"IRQ before CPU response");
            repeat(2) @(posedge clk);
            @(negedge clk);response_done=1;
            @(negedge clk);response_done=0;
            repeat(2) @(posedge clk);
        end
    endtask
    task wait_idle;
        begin
            n=0;
            cfg(12'h004,0,0);
            while(value[4]) begin
                n=n+1; if(n>100000) $fatal(1,"command hang state %d",dut.command_state);
                cfg(12'h004,0,0);
            end
            cfg(12'h03c,0,0);
            if(value!=0) $fatal(1,"command result %d",value);
        end
    endtask
    task load_window;
        input integer w; input [31:0] a;
        begin
            cfg(12'h00c,w,1);cfg(w?12'h014:12'h010,a,1);cfg(12'h008,1,1);wait_idle;
        end
    endtask
    initial begin
        #30; @(negedge clk);reset_n=1;
        cfg(12'h008,5,1);wait_idle;cfg(12'h044,0,0);
        if(value!==32'hef4017) $fatal(1,"bad ID %h",value);
        cfg(12'h02c,31,1);
        memory_access(32'h2000,0,0,0);
        if(value!==0 || !irq) $fatal(1,"miss must return zero then IRQ");
        cfg(12'h028,0,0);flags=value;cfg(12'h028,0,0);
        if(value!==flags || value[0]!==1) $fatal(1,"flags cleared on read");
        cfg(12'h02c,31,1);if(irq) $fatal(1,"IRQ not acknowledged");
        load_window(0,0);load_window(1,32'h2000);
        memory_access(0,0,0,0);
        if(value!=={chip.memory[3],chip.memory[2],chip.memory[1],chip.memory[0]}) $fatal(1,"bad load %h",value);
        memory_access(0,32'h11223344,4'b0101,0);
        memory_access(0,0,0,0);
        if(value!=={chip.memory[3],8'h22,chip.memory[1],8'h44}) $fatal(1,"byte lane corruption %h",value);
        // Every strobe combination, both banks, and the final aligned word:
        // partial writes must preserve all unselected bytes across entries.
        masked_store_cases(0);
        masked_store_cases(32'h7fc);
        masked_store_cases(32'h2000);
        masked_store_cases(32'h27fc);
        memory_access(32'h2000,32'hdeadbeef,15,0);
        for(i=0;i<2048;i=i+1) preserved[i]=chip.memory[2048+i];
        cfg(12'h00c,0,1);cfg(12'h008,2,1);
        cfg(12'h020,0,0);if(value[1] || value[3]) $fatal(1,"other window not invalidated immediately");
        memory_access(0,0,0,0);if(value!==0 || !irq) $fatal(1,"busy read fault");
        wait_idle;
        if(chip.erase_count!=1 || chip.program_count!=16) $fatal(1,"bad erase/page split %d %d",chip.erase_count,chip.program_count);
        if(chip.memory[0]!==8'h44 || chip.memory[2]!==8'h22) $fatal(1,"source not programmed");
        for(i=0;i<2048;i=i+1) if(chip.memory[2048+i]!==preserved[i]) $fatal(1,"preserved half lost at %d",i);
        if({chip.memory[8195],chip.memory[8194],chip.memory[8193],chip.memory[8192]}===32'hdeadbeef)
            $fatal(1,"discarded dirty window was written back");
        cfg(12'h02c,31,1);
        memory_access(0,0,0,1);if(value!==32'h6f || !irq) $fatal(1,"NX fetch must not return protected instruction");
        cfg(12'h02c,31,1);cfg(12'h024,1,1);
        memory_access(0,32'h00008067,15,0);
        memory_access(0,0,0,1);if(value!==32'h8067) $fatal(1,"executable write tags");
        cfg(12'h024,0,1);memory_access(0,32'h00000000,1,0);
        memory_access(0,0,0,1);if(value!==32'h6f) $fatal(1,"partial NX overwrite not enforced");
        // Re-authorize only the overwritten byte. The other three execution
        // bits must have survived the preceding read/merge/full-entry write.
        cfg(12'h02c,31,1);cfg(12'h024,1,1);
        memory_access(0,32'h00000067,1,0);
        memory_access(0,0,0,1);if(value!==32'h8067) $fatal(1,"partial store lost untouched execution tags");
        cfg(12'h024,0,1);
        cfg(12'h02c,31,1);
        memory_access(32'h00800000,0,0,0);if(value!==0 || !irq) $fatal(1,"capacity alias");
        cfg(12'h02c,31,1);
        // Repeat commit using upper half as source, preserving the lower half.
        cfg(12'h00c,0,1);cfg(12'h008,3,1);load_window(0,32'h800);
        for(i=0;i<2048;i=i+1) preserved[i]=chip.memory[i];
        memory_access(32'h800,32'hcafef00d,15,0);
        cfg(12'h00c,0,1);cfg(12'h008,2,1);wait_idle;
        for(i=0;i<2048;i=i+1) if(chip.memory[i]!==preserved[i]) $fatal(1,"lower half lost");
        if({chip.memory[2051],chip.memory[2050],chip.memory[2049],chip.memory[2048]}!==32'hcafef00d) $fatal(1,"upper source not programmed");
        cfg(12'h02c,31,1);
        memory_access(32'h800,32'h12345678,15,0);
        chip.protect=1;
        cfg(12'h00c,0,1);cfg(12'h008,2,1);
        cfg(12'h004,0,0);while(value[4]) cfg(12'h004,0,0);
        cfg(12'h03c,0,0);if(value!=4) $fatal(1,"WEL refusal not detected");
        chip.protect=0;chip.block_writes=1;cfg(12'h02c,31,1);
        cfg(12'h008,2,1);
        cfg(12'h004,0,0);while(value[4]) cfg(12'h004,0,0);
        cfg(12'h03c,0,0);if(value!=5) $fatal(1,"readback mismatch not detected");
        chip.block_writes=0;chip.force_busy=1;cfg(12'h02c,31,1);
        cfg(12'h008,5,1);
        repeat(1000020) @(posedge clk);
        cfg(12'h028,0,0);if(!value[3]) $fatal(1,"missing timeout flag");
        cfg(12'h004,0,0);if(!value[4]) $fatal(1,"WIP timeout falsely marked idle");
        chip.force_busy=0;
        cfg(12'h004,0,0);while(value[4]) cfg(12'h004,0,0);
        cfg(12'h03c,0,0);if(value!=3) $fatal(1,"timeout result lost");
        $display("PASS: SPI windows, sticky/delayed IRQ, execution, both RMW halves, WEL/protection, readback and WIP timeout");
        $finish;
    end
    initial begin #200000000; $fatal(1,"global timeout"); end
endmodule
