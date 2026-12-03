`timescale 1ns / 1ps

module tb_busManager;
    reg clk = 1'b0;
    reg reset_n = 1'b0;
    always #5 clk = ~clk;

    reg mem_valid = 1'b0;
    reg mem_instr = 1'b0;
    wire mem_ready;
    reg [31:0] mem_addr = 32'd0;
    reg [31:0] mem_wdata = 32'h1234_5678;
    reg [3:0] mem_wstrb = 4'b0101;
    wire [31:0] mem_rdata;

    wire flash_valid, flash_instr;
    reg flash_ready = 1'b0;
    wire [31:0] flash_addr, flash_wdata;
    wire [3:0] flash_wstrb;
    reg [31:0] flash_rdata = 32'hf100_0001;
    wire sram_valid, sram_instr;
    reg sram_ready = 1'b0;
    wire [31:0] sram_addr, sram_wdata;
    wire [3:0] sram_wstrb;
    reg [31:0] sram_rdata = 32'h5200_0002;
    wire mmio_valid, mmio_instr;
    reg mmio_ready = 1'b0;
    wire [31:0] mmio_addr, mmio_wdata;
    wire [3:0] mmio_wstrb;
    reg [31:0] mmio_rdata = 32'h4d00_0003;
    wire psramcfg_valid, psramcfg_instr;
    reg psramcfg_ready = 1'b0;
    wire [31:0] psramcfg_addr, psramcfg_wdata;
    wire [3:0] psramcfg_wstrb;
    reg [31:0] psramcfg_rdata = 32'h4850_5331;
    wire swapcfg_valid, swapcfg_instr;
    reg swapcfg_ready = 1'b0;
    wire [31:0] swapcfg_addr, swapcfg_wdata;
    wire [3:0] swapcfg_wstrb;
    reg [31:0] swapcfg_rdata = 32'h5357_5031;
    wire psramtx_valid, psramtx_instr;
    reg psramtx_ready = 1'b0;
    wire [31:0] psramtx_addr, psramtx_wdata;
    wire [3:0] psramtx_wstrb;
    reg [31:0] psramtx_rdata = 32'h5052_5131;
    wire font_valid, font_instr;
    reg font_ready = 1'b0;
    wire [31:0] font_addr, font_wdata;
    wire [3:0] font_wstrb;
    reg [31:0] font_rdata = 32'h464e_5432;
    wire gpucfg_valid, gpucfg_instr;
    reg gpucfg_ready = 1'b0;
    wire [31:0] gpucfg_addr, gpucfg_wdata;
    wire [3:0] gpucfg_wstrb;
    reg [31:0] gpucfg_rdata = 32'h4750_5531;
    wire unmapped_valid;

    busManager dut (
        .clk(clk), .reset_n(reset_n),
        .mem_valid(mem_valid), .mem_instr(mem_instr), .mem_ready(mem_ready),
        .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb),
        .mem_rdata(mem_rdata),
        .flash_valid(flash_valid), .flash_instr(flash_instr),
        .flash_ready(flash_ready), .flash_addr(flash_addr),
        .flash_wdata(flash_wdata), .flash_wstrb(flash_wstrb),
        .flash_rdata(flash_rdata),
        .sram_valid(sram_valid), .sram_instr(sram_instr),
        .sram_ready(sram_ready), .sram_addr(sram_addr),
        .sram_wdata(sram_wdata), .sram_wstrb(sram_wstrb),
        .sram_rdata(sram_rdata),
        .mmio_valid(mmio_valid), .mmio_instr(mmio_instr),
        .mmio_ready(mmio_ready), .mmio_addr(mmio_addr),
        .mmio_wdata(mmio_wdata), .mmio_wstrb(mmio_wstrb),
        .mmio_rdata(mmio_rdata),
        .psramcfg_valid(psramcfg_valid), .psramcfg_instr(psramcfg_instr),
        .psramcfg_ready(psramcfg_ready), .psramcfg_addr(psramcfg_addr),
        .psramcfg_wdata(psramcfg_wdata), .psramcfg_wstrb(psramcfg_wstrb),
        .psramcfg_rdata(psramcfg_rdata),
        .swapcfg_valid(swapcfg_valid), .swapcfg_instr(swapcfg_instr),
        .swapcfg_ready(swapcfg_ready), .swapcfg_addr(swapcfg_addr),
        .swapcfg_wdata(swapcfg_wdata), .swapcfg_wstrb(swapcfg_wstrb),
        .swapcfg_rdata(swapcfg_rdata),
        .psramtx_valid(psramtx_valid), .psramtx_instr(psramtx_instr),
        .psramtx_ready(psramtx_ready), .psramtx_addr(psramtx_addr),
        .psramtx_wdata(psramtx_wdata), .psramtx_wstrb(psramtx_wstrb),
        .psramtx_rdata(psramtx_rdata),
        .font_valid(font_valid), .font_instr(font_instr),
        .font_ready(font_ready), .font_addr(font_addr),
        .font_wdata(font_wdata), .font_wstrb(font_wstrb),
        .font_rdata(font_rdata),
        .gpucfg_valid(gpucfg_valid), .gpucfg_instr(gpucfg_instr),
        .gpucfg_ready(gpucfg_ready), .gpucfg_addr(gpucfg_addr),
        .gpucfg_wdata(gpucfg_wdata), .gpucfg_wstrb(gpucfg_wstrb),
        .gpucfg_rdata(gpucfg_rdata), .unmapped_valid(unmapped_valid)
    );

    task clear_ready;
        begin
            flash_ready = 0; sram_ready = 0; mmio_ready = 0;
            psramcfg_ready = 0; swapcfg_ready = 0; psramtx_ready = 0;
            font_ready = 0; gpucfg_ready = 0;
        end
    endtask

    task check_route;
        input [31:0] address;
        input [7:0] expected;
        input [31:0] localAddress;
        input [31:0] expectedData;
        begin
            @(negedge clk);
            clear_ready;
            mem_addr = address;
            mem_valid = 1'b1;
            case (expected)
                8'b1000_0000: flash_ready = 1;
                8'b0100_0000: sram_ready = 1;
                8'b0010_0000: mmio_ready = 1;
                8'b0001_0000: psramcfg_ready = 1;
                8'b0000_1000: swapcfg_ready = 1;
                8'b0000_0100: psramtx_ready = 1;
                8'b0000_0010: font_ready = 1;
                8'b0000_0001: gpucfg_ready = 1;
                default: begin end
            endcase
            #1;
            if ({flash_valid, sram_valid, mmio_valid, psramcfg_valid,
                 swapcfg_valid, psramtx_valid, font_valid, gpucfg_valid} !== expected)
                $fatal(1, "bad route at %08x", address);
            @(posedge clk);
            #1;
            if (!mem_ready || mem_rdata !== expectedData)
                $fatal(1, "bad response at %08x", address);
            case (expected)
                8'b1000_0000: if (flash_addr !== localAddress) $fatal;
                8'b0100_0000: if (sram_addr !== localAddress) $fatal;
                8'b0010_0000: if (mmio_addr !== localAddress) $fatal;
                8'b0001_0000: if (psramcfg_addr !== localAddress) $fatal;
                8'b0000_1000: if (swapcfg_addr !== localAddress) $fatal;
                8'b0000_0100: if (psramtx_addr !== localAddress) $fatal;
                8'b0000_0010: if (font_addr !== localAddress) $fatal;
                8'b0000_0001: if (gpucfg_addr !== localAddress) $fatal;
                default: begin end
            endcase
            @(negedge clk);
            mem_valid = 1'b0;
            clear_ready;
            @(posedge clk);
            #1;
            if (mem_ready)
                $fatal(1, "response pulse did not retire");
        end
    endtask

    initial begin
        mem_instr = 1'b1;
        repeat (3) @(posedge clk);
        reset_n = 1'b1;
        check_route(32'h0000_0000, 8'b1000_0000, 32'h0, flash_rdata);
        check_route(32'h0000_3ffc, 8'b1000_0000, 32'h3ffc, flash_rdata);
        check_route(32'h0000_4000, 8'b0100_0000, 32'h0, sram_rdata);
        check_route(32'h0000_7ffc, 8'b0100_0000, 32'h3ffc, sram_rdata);
        check_route(32'h0100_0000, 8'b0010_0000, 32'h0, mmio_rdata);
        check_route(32'h0100_fffc, 8'b0010_0000, 32'hfffc, mmio_rdata);
        check_route(32'h0300_0000, 8'b0001_0000, 32'h0, psramcfg_rdata);
        check_route(32'h0300_1000, 8'b0000_1000, 32'h0, swapcfg_rdata);
        check_route(32'h0300_2000, 8'b0000_0100, 32'h0, psramtx_rdata);
        check_route(32'h0300_2ffc, 8'b0000_0100, 32'hffc, psramtx_rdata);
        check_route(32'h0300_3000, 8'b0000_0010, 32'h0, font_rdata);
        check_route(32'h0300_3ffc, 8'b0000_0010, 32'hffc, font_rdata);
        check_route(32'h0300_4000, 8'b0000_0010, 32'h1000, font_rdata);
        check_route(32'h0300_5800, 8'b0000_0010, 32'h2800, font_rdata);
        check_route(32'h0300_5ffc, 8'b0000_0010, 32'h2ffc, font_rdata);
        check_route(32'h0300_f000, 8'b0000_0001, 32'h0, gpucfg_rdata);

        // 旧的4 MiB直映射必须已经消失。
        @(negedge clk);
        mem_valid = 1'b1;
        mem_addr = 32'h0200_0000;
        #1;
        if (!unmapped_valid)
            $fatal(1, "legacy direct PSRAM window still decodes");
        if ({flash_valid, sram_valid, mmio_valid, psramcfg_valid,
             swapcfg_valid, psramtx_valid, font_valid, gpucfg_valid} != 8'd0)
            $fatal(1, "unmapped address selected a target");

        @(posedge clk);
        #1;
        if (!mem_ready || mem_rdata !== 32'd0)
            $fatal(1, "unmapped response was not registered");
        @(negedge clk);
        mem_valid = 1'b0;
        @(posedge clk);
        #1;
        if (mem_ready || unmapped_valid)
            $fatal(1, "idle bus produced a response");
        if (psramtx_wdata !== mem_wdata || psramtx_wstrb !== mem_wstrb ||
            font_wdata !== mem_wdata || font_wstrb !== mem_wstrb)
            $fatal(1, "write data/strobes were not forwarded");

        $display("PASS: new PSRAM transaction/font pages and no direct window");
        $finish;
    end
endmodule
