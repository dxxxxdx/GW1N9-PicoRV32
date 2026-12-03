`timescale 1ns / 1ps

module tb_rectangleGpu;
    reg clk = 1'b0;
    reg phy_clk = 1'b0;
    reg reset_n = 1'b0;
    always #10 clk = ~clk;
    always #5 phy_clk = ~phy_clk;

    reg mmio_valid = 1'b0;
    wire mmio_ready;
    reg [11:0] mmio_addr = 12'd0;
    reg [31:0] mmio_wdata = 32'd0;
    reg [3:0] mmio_wstrb = 4'd0;
    wire [31:0] mmio_rdata;

    wire gpu_job_busy;
    wire gpu_req_valid;
    reg gpu_req_ready = 1'b1;
    wire gpu_req_write;
    wire [15:0] gpu_req_tag;
    wire [21:0] gpu_req_addr;
    wire [7:0] gpu_req_length;
    wire [15:0] gpu_req_flags;
    wire gpu_w_valid;
    reg gpu_w_ready = 1'b0;
    wire [15:0] gpu_w_data;
    wire [1:0] gpu_w_mask;
    wire gpu_w_last;
    reg gpu_submit_done = 1'b0;
    reg gpu_submit_error = 1'b0;
    reg gpu_rsp_valid = 1'b0;
    wire gpu_rsp_ready;
    reg gpu_rsp_write = 1'b1;
    reg [15:0] gpu_rsp_tag = 16'd0;
    reg [7:0] gpu_rsp_status = 8'd0;

    integer requestCount = 0;
    integer beatCount = 0;
    reg [21:0] loggedAddr [0:15];
    reg [7:0] loggedLength [0:15];
    reg [15:0] activeTag;
    reg [7:0] activeWords;
    reg activePayload = 1'b0;

    rectangleGpu dut (
        .clk(clk), .phy_clk(phy_clk), .reset_n(reset_n),
        .mmio_valid(mmio_valid), .mmio_ready(mmio_ready),
        .mmio_addr(mmio_addr), .mmio_wdata(mmio_wdata),
        .mmio_wstrb(mmio_wstrb), .mmio_rdata(mmio_rdata),
        .font_read_ready(1'b0), .font_read_data(16'd0),
        .font_read_data_valid(1'b0),
        .gpu_job_busy(gpu_job_busy),
        .gpu_req_valid(gpu_req_valid), .gpu_req_ready(gpu_req_ready),
        .gpu_req_write(gpu_req_write), .gpu_req_tag(gpu_req_tag),
        .gpu_req_addr(gpu_req_addr), .gpu_req_length(gpu_req_length),
        .gpu_req_flags(gpu_req_flags), .gpu_w_valid(gpu_w_valid),
        .gpu_w_ready(gpu_w_ready), .gpu_w_data(gpu_w_data),
        .gpu_w_mask(gpu_w_mask), .gpu_w_last(gpu_w_last),
        .gpu_submit_done(gpu_submit_done),
        .gpu_submit_error(gpu_submit_error),
        .gpu_rsp_valid(gpu_rsp_valid), .gpu_rsp_ready(gpu_rsp_ready),
        .gpu_rsp_write(gpu_rsp_write), .gpu_rsp_tag(gpu_rsp_tag),
        .gpu_rsp_status(gpu_rsp_status)
    );

    // 模拟帧入口和RX完成帧：收完整个载荷后才回submit_done，
    // 随后保持带tag的写完成，直到GPU真正取走。
    always @(posedge phy_clk) begin
        gpu_submit_done <= 1'b0;
        if (!reset_n) begin
            requestCount <= 0;
            beatCount <= 0;
            activePayload <= 1'b0;
            gpu_w_ready <= 1'b0;
            gpu_rsp_valid <= 1'b0;
        end else begin
            if (gpu_req_valid && gpu_req_ready) begin
                if (!gpu_req_write || gpu_req_length == 0 || gpu_req_length[0] ||
                    gpu_req_length > 8'd128 || gpu_req_flags != 0)
                    $fatal(1, "bad framed GPU request");
                loggedAddr[requestCount] <= gpu_req_addr;
                loggedLength[requestCount] <= gpu_req_length;
                requestCount <= requestCount + 1;
                activeTag <= gpu_req_tag;
                activeWords <= gpu_req_length >> 1;
                beatCount <= 0;
                activePayload <= 1'b1;
                gpu_w_ready <= 1'b1;
            end

            if (gpu_w_valid && gpu_w_ready) begin
                if (!activePayload || gpu_w_mask !== 2'b00)
                    $fatal(1, "payload without owner or unexpected mask");
                if (gpu_w_last !== (beatCount == activeWords - 1))
                    $fatal(1, "wrong last marker beat=%0d words=%0d",
                           beatCount, activeWords);
                if (requestCount <= 6 && gpu_w_data !== 16'hf81f)
                    $fatal(1, "rectangle color changed inside a frame");
                if (requestCount == 7 && gpu_w_data !== 16'h07e0)
                    $fatal(1, "clipped rectangle color mismatch");
                if (gpu_w_last) begin
                    activePayload <= 1'b0;
                    gpu_w_ready <= 1'b0;
                    gpu_submit_done <= 1'b1;
                    gpu_rsp_valid <= 1'b1;
                    gpu_rsp_write <= 1'b1;
                    gpu_rsp_tag <= activeTag;
                    gpu_rsp_status <= 8'd0;
                end else begin
                    beatCount <= beatCount + 1;
                end
            end

            if (gpu_rsp_valid && gpu_rsp_ready)
                gpu_rsp_valid <= 1'b0;
        end
    end

    task write_reg;
        input [11:0] address;
        input [31:0] value;
        begin
            @(negedge clk);
            mmio_addr = address;
            mmio_wdata = value;
            mmio_wstrb = 4'hf;
            mmio_valid = 1'b1;
            while (!mmio_ready) @(negedge clk);
            mmio_valid = 1'b0;
            mmio_wstrb = 4'd0;
            @(negedge clk);
        end
    endtask

    task start_rect;
        input [15:0] x, y, width, height, color;
        begin
            write_reg(12'h008, x);
            write_reg(12'h00c, y);
            write_reg(12'h010, width);
            write_reg(12'h014, height);
            write_reg(12'h018, color);
            write_reg(12'h01c, 32'd1);
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        reset_n = 1'b1;
        repeat (6) @(negedge clk);
        mmio_addr = 12'h000;
        #1;
        if (mmio_rdata !== 32'h4750_5531)
            $fatal(1, "GPU magic mismatch");

        start_rect(16'd10, 16'd3, 16'd130, 16'd2, 16'hf81f);
        if (!dut.cpuBusy)
            $fatal(1, "busy was not visible after START");

        // busy期间参数和第二个START都必须丢弃。
        write_reg(12'h008, 16'd222);
        write_reg(12'h00c, 16'd111);
        write_reg(12'h018, 16'h07e0);
        write_reg(12'h01c, 32'd1);
        if (dut.xReg !== 16'd10 || dut.yReg !== 16'd3 ||
            dut.colorReg !== 16'hf81f)
            $fatal(1, "busy write changed staged parameters");

        wait (dut.completionCount == 16'd1);
        if (requestCount != 6)
            $fatal(1, "130x2 rectangle used %0d frames, expected 6",
                   requestCount);
        if (loggedAddr[0] !== 22'd3860 || loggedLength[0] !== 8'd108 ||
            loggedAddr[1] !== 22'd3968 || loggedLength[1] !== 8'd128 ||
            loggedAddr[2] !== 22'd4096 || loggedLength[2] !== 8'd24 ||
            loggedAddr[3] !== 22'd5140 || loggedLength[3] !== 8'd108 ||
            loggedAddr[4] !== 22'd5248 || loggedLength[4] !== 8'd128 ||
            loggedAddr[5] !== 22'd5376 || loggedLength[5] !== 8'd24)
            $fatal(1, "128-byte frame splitting/address generation failed");

        start_rect(16'd638, 16'd479, 16'd10, 16'd3, 16'h07e0);
        wait (dut.completionCount == 16'd2);
        if (requestCount != 7 || loggedAddr[6] !== 22'd614396 ||
            loggedLength[6] !== 8'd4)
            $fatal(1, "rectangle clipping failed");

        start_rect(16'd0, 16'd0, 16'd0, 16'd10, 16'hffff);
        wait (dut.completionCount == 16'd3);
        if (requestCount != 7 || gpu_job_busy)
            $fatal(1, "empty rectangle emitted a frame or stayed busy");

        $display("PASS: rectangle GPU emits tagged 256-byte-slot transactions");
        $finish;
    end
endmodule
