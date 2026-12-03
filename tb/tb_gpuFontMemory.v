`timescale 1ns / 1ps

module tb_gpuFontMemory;
    reg clk = 0;
    reg phy_clk = 0;
    reg reset_n = 0;
    always #10 clk = ~clk;
    always #5 phy_clk = ~phy_clk;

    reg mmio_valid = 0;
    wire mmio_ready;
    reg [13:0] mmio_addr = 0;
    reg [31:0] mmio_wdata = 0;
    reg [3:0] mmio_wstrb = 0;
    wire [31:0] mmio_rdata;
    reg gpu_read_valid = 0;
    wire gpu_read_ready;
    reg [11:0] gpu_read_word_addr = 0;
    wire [15:0] gpu_read_data;
    wire gpu_read_data_valid;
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
        .cpu_write_busy(cpu_write_busy)
    );

    task mmio_write;
        input [13:0] address;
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
        input [11:0] wordAddress;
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
        input [13:0] address;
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

    integer bank;
    initial begin
        repeat (4) @(negedge clk);
        reset_n = 1;
        repeat (4) @(negedge clk);
        mmio_read_check(14'h0000, 32'h464e5432);
        mmio_read_check(14'h0008, 8192);
        mmio_read_check(14'h000c, 6144);
        mmio_read_check(14'h0010, 2048);
        mmio_read_check(14'h0014, 160);
        for (bank = 0; bank < 4; bank = bank + 1) begin
            mmio_write(14'h1000 + bank*2048, 32'h11223344 + bank, 4'hf);
            mmio_read_check(14'h1000 + bank*2048, 32'h11223344 + bank);
            gpu_read_check(bank*1024, 16'h3344 + bank);
            gpu_read_check(bank*1024 + 1, 16'h1122);
        end
        // 每块末尾与下一块开头均独立，最后一个 CPU 字可访问。
        mmio_write(14'h17fc, 32'habcd1234, 4'hf);
        mmio_write(14'h1800, 32'h98765432, 4'hf);
        mmio_write(14'h2ffc, 32'h55667788, 4'hf);
        mmio_write(14'h2ffc, 32'haabbccdd, 4'b0101);
        gpu_read_check(12'd1022, 16'h1234);
        gpu_read_check(12'd1023, 16'habcd);
        gpu_read_check(12'd1024, 16'h5432);
        gpu_read_check(12'd4094, 16'h77dd);
        gpu_read_check(12'd4095, 16'h55bb);
        mmio_read_check(14'h2ffc, 32'h55bb77dd);
        // 旧 FNT1 数据窗口已取消，不能别名到新素材区。
        mmio_write(14'h0100, 32'hffffffff, 4'hf);
        gpu_read_check(12'd0, 16'h3344);
        // CPU 写入期间 GPU 请求等待，解除阻塞后应读到新值。
        fork
            mmio_write(14'h1000, 32'ha1b2c3d4, 4'hf);
            begin
                wait (!gpu_read_ready);
                gpu_read_check(12'd0, 16'hc3d4);
            end
        join
        mmio_read_check(14'h1000, 32'ha1b2c3d4);
        $display("PASS: 8 KiB four-bank assets, CPU priority, boundaries and byte strobes");
        $finish;
    end
    always @(posedge phy_clk)
        if (reset_n && dut.operationBusyPhy && gpu_read_ready)
            $fatal(1, "GPU accepted while CPU owns memory");
    initial begin #100000; $fatal(1, "font memory watchdog"); end
endmodule
