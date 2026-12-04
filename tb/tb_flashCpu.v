`timescale 1ns / 1ps
module tb_flashCpu;
    reg clk=0, reset_n=0;
    always #12.5 clk=~clk; // Same 40-MHz system clock as the board.
    GSR GSR(.GSRI(1'b1));
    wire valid, instr, ready, trap;
    wire [31:0] address,wdata,rdata;
    wire [3:0] wstrb;
    wire irq;
    picorv32 #(.ENABLE_COUNTERS(0),.ENABLE_COUNTERS64(0),
        .TWO_CYCLE_COMPARE(1),.TWO_CYCLE_ALU(1),
        .ENABLE_IRQ(1),.LATCHED_IRQ(32'hffffffef),
        .PROGADDR_RESET(32'h100),.PROGADDR_IRQ(0),.STACKADDR(32'h8000)) cpu(
        .clk(clk),.resetn(reset_n),.trap(trap),
        .mem_valid(valid),.mem_instr(instr),.mem_ready(ready),
        .mem_addr(address),.mem_wdata(wdata),.mem_wstrb(wstrb),.mem_rdata(rdata),
        .irq({27'd0,irq,4'd0}),.pcpi_wr(1'b0),.pcpi_rd(0),.pcpi_wait(1'b0),.pcpi_ready(1'b0));
    reg [31:0] code_memory[0:4095];
    reg [4095:0] program_path, flash_path;
    reg [119:0] expected_version;
    wire [8*47-1:0] expected_boot_banner =
        {"[FW ",expected_version,"] Welcome to GW1NR9 RISC-V",8'h0d,8'h0a};
    reg boot_banner_done=0, early_boot_only;
    integer uart_column=0;
    reg [7:0] expected_prefix_byte;
    reg boot_mode, bad_constants, blank_flash, uart_bound_mode, cache_fault;
    reg [31:0] data_memory[0:4095];
    wire d_valid; wire [31:0] d_addr,d_wdata; wire [3:0] d_wstrb;
    reg [31:0] uart_tail=0;
    reg selftest_done=0;
    reg display_skip_seen=0, skip_line_done=0;
    reg [7:0] saved_sector[0:4095];
    integer init_index, verify_index, selftest_passes=0, selftest_failures=0;
    integer uart_count=0, uart_count_at_footer=0, bounded_count=0;
    always @(posedge clk) if(d_valid) begin
        if(d_wstrb[0]) data_memory[d_addr[13:2]][7:0]<=d_wdata[7:0];
        if(d_wstrb[1]) data_memory[d_addr[13:2]][15:8]<=d_wdata[15:8];
        if(d_wstrb[2]) data_memory[d_addr[13:2]][23:16]<=d_wdata[23:16];
        if(d_wstrb[3]) data_memory[d_addr[13:2]][31:24]<=d_wdata[31:24];
    end
    wire p_valid;wire [31:0] p_addr;
    wire f_valid,f_instr,f_ready,f_done;
    wire [31:0] f_addr,f_wdata,f_rdata;wire [3:0] f_wstrb;
    // Diagnostic regression only: emulate the observed low-two-bit corruption
    // on one window word. This does not change the hardware RTL.
    wire [31:0] f_bus_rdata = f_rdata | ((cache_fault && !f_instr &&
        f_wstrb==0 && f_addr==32'h7ff000) ? 32'h3 : 32'h0);
    wire c_valid,c_ready;wire [31:0] c_addr,c_wdata,c_rdata;wire [3:0] c_wstrb;
    wire u_valid;wire [31:0] u_wdata;wire [3:0] u_wstrb;
    busManager router(
        .clk(clk),.reset_n(reset_n),.mem_valid(valid),.mem_instr(instr),.mem_ready(ready),
        .mem_addr(address),.mem_wdata(wdata),.mem_wstrb(wstrb),.mem_rdata(rdata),
        .flash_valid(p_valid),.flash_addr(p_addr),.flash_ready(p_valid),.flash_rdata(code_memory[p_addr[13:2]]),
        .sram_valid(d_valid),.sram_addr(d_addr),.sram_wdata(d_wdata),.sram_wstrb(d_wstrb),
        .sram_ready(d_valid),.sram_rdata(data_memory[d_addr[13:2]]),.mmio_valid(u_valid),.mmio_ready(u_valid),
        .mmio_wdata(u_wdata),.mmio_wstrb(u_wstrb),.mmio_rdata(32'h00010000),
        .psramcfg_ready(1'b1),.psramcfg_rdata(1),.swapcfg_ready(1'b1),.swapcfg_rdata(0),
        .psramtx_ready(1'b1),.psramtx_rdata(0),.font_ready(1'b1),.font_rdata(0),
        .gpucfg_ready(1'b1),.gpucfg_rdata(0),
        .spiflash_valid(f_valid),.spiflash_instr(f_instr),.spiflash_ready(f_ready),
        .spiflash_addr(f_addr),.spiflash_wdata(f_wdata),.spiflash_wstrb(f_wstrb),.spiflash_rdata(f_bus_rdata),
        .spiflash_response_done(f_done),
        .spiflashcfg_valid(c_valid),.spiflashcfg_ready(c_ready),.spiflashcfg_addr(c_addr),
        .spiflashcfg_wdata(c_wdata),.spiflashcfg_wstrb(c_wstrb),.spiflashcfg_rdata(c_rdata));
    wire cs_n,sck,mosi,miso;
    flashController #(.SPI_HALF_PERIOD(2),.TIMEOUT_CYCLES(1000000)) flash(
        .clk(clk),.reset_n(reset_n),.mem_valid(f_valid),.mem_instr(f_instr),.mem_ready(f_ready),
        .mem_addr(f_addr),.mem_wdata(f_wdata),.mem_wstrb(f_wstrb),.mem_rdata(f_rdata),.mem_response_done(f_done),
        .cfg_valid(c_valid),.cfg_ready(c_ready),.cfg_addr(c_addr[11:0]),.cfg_wdata(c_wdata),
        .cfg_wstrb(c_wstrb),.cfg_rdata(c_rdata),.irq(irq),
        .spi_cs_n(cs_n),.spi_clk(sck),.spi_mosi(mosi),.spi_miso(miso));
    spiNorModel chip(.cs_n(cs_n),.sck(sck),.mosi(mosi),.miso(miso));
    initial begin
        if(!$value$plusargs("program=%s",program_path)) $fatal(1,"program path required");
        boot_mode=$test$plusargs("boot");
        early_boot_only=$test$plusargs("bootonly");
        if(boot_mode && !$value$plusargs("version=%s",expected_version))
            $fatal(1,"compiled firmware version required");
        bad_constants=$test$plusargs("badconst");
        blank_flash=$test$plusargs("blank");
        cache_fault=$test$plusargs("cachefault");
        uart_bound_mode=$test$plusargs("uartbound");
        for(init_index=0;init_index<4096;init_index=init_index+1) code_memory[init_index]=0;
        $readmemh(program_path,code_memory);
        #1;
        if(boot_mode) begin
            if(blank_flash) begin
                // No +flash argument: a standalone UART image must test an
                // entirely erased chip without any preprogrammed signature.
                for(init_index=0;init_index<16384;init_index=init_index+1)
                    chip.memory[init_index]=8'hff;
            end else begin
                if(!$value$plusargs("flash=%s",flash_path)) $fatal(1,"flash image required");
                $readmemh(flash_path,chip.memory);
            end
            if(bad_constants)
                for(init_index=0;init_index<4096;init_index=init_index+1)
                    chip.memory[init_index]=8'hff;
            // The model aliases its 16-KiB backing array. Last physical sector
            // maps to 0x3000; use nonuniform data to verify complete restoration.
            for(init_index=0;init_index<4096;init_index=init_index+1) begin
                saved_sector[init_index]=blank_flash ? 8'hff :
                    (init_index ^ (init_index>>5) ^ 8'h69);
                chip.memory[12288+init_index]=saved_sector[init_index];
            end
        end else begin
        chip.memory[0]=8'h13;chip.memory[1]=8'h09;chip.memory[2]=8'h19;chip.memory[3]=8'h00;
        chip.memory[4]=8'h67;chip.memory[5]=8'h80;chip.memory[6]=8'h00;chip.memory[7]=8'h00;
        end
        #29;@(negedge clk);reset_n=1;
    end
    task verify_completed_tests;
        begin
            if(!selftest_done || selftest_passes!=(cache_fault ? 2 : 10) ||
               selftest_failures!=(cache_fault ? 1 : 0))
                $fatal(1,"firmware test totals are incorrect");
            if(flash.valid!==2'b11 || flash.active0!==0 || flash.active1!==32'h800)
                $fatal(1,"firmware did not restore the boot window mappings");
            if(flash.irq_flags[3:0]!=0) $fatal(1,"uncleared access fault after tests");
            if(chip.erase_count!=(cache_fault ? 0 : 3) || chip.program_count!=(cache_fault ? 0 : 48))
                $fatal(1,"unexpected physical writes: erase=%0d program=%0d",chip.erase_count,chip.program_count);
            for(verify_index=0;verify_index<4096;verify_index=verify_index+1)
                if(chip.memory[12288+verify_index]!==saved_sector[verify_index])
                    $fatal(1,"test sector not restored, byte %0d",verify_index);
        end
    endtask
    always @(posedge clk) begin
        if(reset_n && trap) $fatal(1,"CPU trap, PC=%h",cpu.reg_pc);
        // Before the first complete welcome line, runtime RAM and every
        // peripheral except UART must be untouched, including Flash MMIO.
        if(reset_n && boot_mode && !boot_banner_done && valid &&
           !instr && address!==32'h01000000)
            $fatal(1,"early banner touched non-UART data address %h, PC=%h",address,cpu.reg_pc);
        if(boot_mode && u_valid && u_wstrb[0]) begin
            if(!boot_banner_done) begin
                if(uart_column>=47 || u_wdata[7:0]!==
                   expected_boot_banner[(46-uart_column)*8+:8])
                    $fatal(1,"early welcome/version differs at byte %0d",uart_column);
                if(u_wdata[7:0]==8'h0a) boot_banner_done=1;
            end
            // Every line, including early boot and failure diagnostics, must
            // identify the exact compiled image used by this regression.
            case(uart_column)
                0: expected_prefix_byte="[";
                1: expected_prefix_byte="F";
                2: expected_prefix_byte="W";
                3: expected_prefix_byte=" ";
                19: expected_prefix_byte="]";
                20: expected_prefix_byte=" ";
                default: expected_prefix_byte=0;
            endcase
            if(uart_column>=4 && uart_column<19)
                expected_prefix_byte=expected_version[(18-uart_column)*8+:8];
            if(uart_column<21 && u_wdata[7:0]!==expected_prefix_byte)
                $fatal(1,"wrong/missing firmware version prefix at column %0d",uart_column);
            uart_column=(u_wdata[7:0]==8'h0a) ? 0 : uart_column+1;
            uart_count=uart_count+1;
            uart_tail<={uart_tail[23:0],u_wdata[7:0]};
            $write("%c",u_wdata[7:0]);
            if(early_boot_only && boot_banner_done) begin
                $display("PASS: complete early assembly welcome/version before any non-UART data access");
                $finish;
            end
            if({uart_tail[23:0],u_wdata[7:0]}==32'h4641494c) begin
                selftest_failures=selftest_failures+1;
                if(!cache_fault) $fatal(1,"compiled hardware self-test reported FAIL");
            end
            if((bad_constants || blank_flash) && u_wdata[7:0]==8'hff)
                $fatal(1,"invalid Flash constants were emitted as text");
            if({uart_tail[23:0],u_wdata[7:0]}==32'h50415353)
                selftest_passes=selftest_passes+1;
            if({uart_tail[23:0],u_wdata[7:0]}==32'h444f4e45)
                selftest_done=1;
            if({uart_tail[23:0],u_wdata[7:0]}==32'h534b4950) begin
                display_skip_seen=1;
                if(!bad_constants && !blank_flash)
                    $fatal(1,"valid assets were not recognized");
            end
            if({uart_tail[15:0],u_wdata[7:0]}==24'h424f42) begin
                if(bad_constants || blank_flash)
                    $fatal(1,"display demo entered with an invalid assets image");
                verify_completed_tests;
                $display("\nPASS: compiled firmware, ten UART Flash tests, physical sector restoration, constants remapped, screen demo reached");
                $finish;
            end
            if(display_skip_seen && u_wdata[7:0]==8'h0a) begin
                uart_count_at_footer=uart_count;
                skip_line_done=1;
            end
        end
        if(uart_bound_mode && u_valid && u_wstrb[0]) begin
            if(u_wstrb==4'hf) begin
                if(u_wdata!==32'h600dcafe || bounded_count!=265)
                    $fatal(1,"bounded UART test failed: result=%h characters=%0d",u_wdata,bounded_count);
                $display("PASS: real PicoRV32 bounded UART strings, missing NUL, explicit bound, terminator, NULL and zero length");
                $finish;
            end else begin
                if((bounded_count<263 && u_wdata[7:0]!==8'h58) ||
                   (bounded_count==263 && u_wdata[7:0]!==8'h4f) ||
                   (bounded_count==264 && u_wdata[7:0]!==8'h4b) || bounded_count>264)
                    $fatal(1,"bounded UART output exceeded/violated its limit at character %0d",bounded_count);
                bounded_count=bounded_count+1;
            end
        end
        if(!boot_mode && !uart_bound_mode && u_valid && |u_wstrb) begin
            if(u_wdata!==32'h600dcafe) $fatal(1,"CPU reported failure PC=%h IRQflags=%h",cpu.reg_pc,flash.irq_flags);
            $display("PASS: real PicoRV32 zero load -> RAM IRQ -> explicit mapping -> Flash execution -> NX IRQ -> authorized retry");
            $finish;
        end
    end
    always @(posedge cs_n) if(boot_mode && reset_n &&
        (chip.opcode==8'h20 || chip.opcode==8'h02) && chip.address[23:12]!==12'h7ff)
        $fatal(1,"firmware wrote outside the final Flash sector: %h",chip.address);
    initial begin
        wait(skip_line_done);
        #1000000;
        if(uart_count!=uart_count_at_footer || uart_count>(cache_fault ? 3072 : 1024) || cpu.reg_pc>=32'h4000)
            $fatal(1,"missing-assets path continued printing or left resident code");
        verify_completed_tests;
        if(cache_fault)
            $display("PASS: cache-corruption diagnostic path reports failure and leaves physical Flash unchanged");
        else if(blank_flash)
            $display("PASS: standalone UART firmware on entirely blank Flash, ten hardware tests, erased sector restored, only display skipped");
        else
            $display("PASS: missing assets do not block ten hardware tests; original nonuniform sector restored; only display skipped");
        $finish;
    end
    initial begin #100000000;$fatal(1,"CPU test timeout PC=%h state=%h",cpu.reg_pc,cpu.cpu_state);end
endmodule
