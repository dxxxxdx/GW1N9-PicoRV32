`timescale 1ns / 1ps

module tb_gpuFontMemory;
    reg clk = 0;
    reg phy_clk = 0;
    reg reset_n = 0;
    always #10 clk = ~clk;
    always #5 phy_clk = ~phy_clk;

    reg mmio_valid = 0;
    wire mmio_ready;
    reg [11:0] mmio_addr = 0;
    reg [31:0] mmio_wdata = 0;
    reg [3:0] mmio_wstrb = 0;
    wire [31:0] mmio_rdata;
    reg gpu_read_valid = 0;
    wire gpu_read_ready;
    reg [9:0] gpu_read_word_addr = 0;
    wire [15:0] gpu_read_data;
    wire gpu_read_data_valid;
    reg gpu_write_valid = 0;
    wire gpu_write_ready;
    reg [9:0] gpu_write_word_addr = 0;
    reg [15:0] gpu_write_data = 0;
    reg [1:0] gpu_write_strobe = 0;
    wire cpu_write_busy;

    gpuFontMemory dut (
        .clk(clk), .phy_clk(phy_clk), .reset_n(reset_n),
        .mmio_valid(mmio_valid), .mmio_ready(mmio_ready),
        .mmio_addr(mmio_addr), .mmio_wdata(mmio_wdata),
        .mmio_wstrb(mmio_wstrb), .mmio_rdata(mmio_rdata),
        .gpu_read_valid(gpu_read_valid), .gpu_read_ready(gpu_read_ready),
        .gpu_read_word_addr(gpu_read_word_addr),
        .gpu_read_data(gpu_read_data),
        .gpu_read_data_valid(gpu_read_data_valid),
        .gpu_write_valid(gpu_write_valid),
        .gpu_write_ready(gpu_write_ready),
        .gpu_write_word_addr(gpu_write_word_addr),
        .gpu_write_data(gpu_write_data),
        .gpu_write_strobe(gpu_write_strobe),
        .cpu_write_busy(cpu_write_busy)
    );

    task mmio_write;
        input [11:0] address;
        input [31:0] data;
        input [3:0] strobe;
        begin
            @(negedge clk);
            mmio_addr = address;
            mmio_wdata = data;
            mmio_wstrb = strobe;
            mmio_valid = 1;
            while (!mmio_ready) @(negedge clk);
            mmio_valid = 0;
            mmio_wstrb = 0;
            @(negedge clk);
        end
    endtask

    task gpu_read_check;
        input [9:0] wordAddress;
        input [15:0] expected;
        begin
            @(negedge phy_clk);
            while (!gpu_read_ready) @(negedge phy_clk);
            gpu_read_word_addr = wordAddress;
            gpu_read_valid = 1;
            @(negedge phy_clk);
            gpu_read_valid = 0;
            while (!gpu_read_data_valid) @(negedge phy_clk);
            if (gpu_read_data !== expected)
                $fatal(1, "font word %0d got=%04x want=%04x",
                       wordAddress, gpu_read_data, expected);
        end
    endtask

    task mmio_read_check;
        input [11:0] address;
        input [31:0] expected;
        reg [31:0] value;
        begin
            @(negedge clk);
            mmio_addr = address;
            mmio_wstrb = 0;
            mmio_valid = 1;
            while (!mmio_ready) @(negedge clk);
            value = mmio_rdata;
            mmio_valid = 0;
            @(negedge clk);
            if (value !== expected)
                $fatal(1, "font MMIO read %03x got=%08x want=%08x",
                       address, value, expected);
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        reset_n = 1;
        repeat (4) @(negedge clk);
        mmio_addr = 0;
        #1;
        if (mmio_rdata !== 32'h464e_5431)
            $fatal(1, "font magic mismatch");

        mmio_write(12'h100, 32'ha1b2_c3d4, 4'hf);
        mmio_read_check(12'h100, 32'ha1b2_c3d4);
        gpu_read_check(10'd0, 16'hc3d4);
        gpu_read_check(10'd1, 16'ha1b2);

        mmio_write(12'h104, 32'h5566_7788, 4'hf);
        mmio_write(12'h104, 32'haabb_ccdd, 4'b0101);
        mmio_read_check(12'h104, 32'h55bb_77dd);
        gpu_read_check(10'd2, 16'h77dd);
        gpu_read_check(10'd3, 16'h55bb);

        // GPU可以使用CPU不可见的最后256字节scratch，并支持逐字节写使能。
        @(negedge phy_clk);
        while (!gpu_write_ready) @(negedge phy_clk);
        gpu_write_word_addr = 10'd900;
        gpu_write_data = 16'h1234;
        gpu_write_strobe = 2'b11;
        gpu_write_valid = 1;
        @(negedge phy_clk);
        gpu_write_valid = 0;
        gpu_read_check(10'd900, 16'h1234);
        @(negedge phy_clk);
        gpu_write_data = 16'habcd;
        gpu_write_strobe = 2'b01;
        gpu_write_valid = 1;
        @(negedge phy_clk);
        gpu_write_valid = 0;
        gpu_read_check(10'd900, 16'h12cd);

        // 保留的256字节scratch不在CPU写窗口内。
        mmio_write(12'h800, 32'hffff_ffff, 4'hf);
        if (cpu_write_busy)
            $fatal(1, "out-of-window write unexpectedly entered RAM pipeline");

        $display("PASS: font BSRAM CPU priority and GPU read/write scratch ports");
        $finish;
    end
endmodule
