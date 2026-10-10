`timescale 1ns / 1ps

module tb_psramBackFabric;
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

    reg gpu_req_valid = 1'b0;
    wire gpu_req_ready;
    reg gpu_req_write = 1'b0;
    reg [15:0] gpu_req_tag = 16'd0;
    reg [21:0] gpu_req_addr = 22'd0;
    reg [7:0] gpu_req_length = 8'd0;
    reg [15:0] gpu_req_flags = 16'd0;
    reg gpu_w_valid = 1'b0;
    wire gpu_w_ready;
    reg [15:0] gpu_w_data = 16'd0;
    reg [1:0] gpu_w_mask = 2'b00;
    reg gpu_w_last = 1'b0;
    wire gpu_submit_done, gpu_submit_error;
    wire gpu_rsp_valid;
    reg gpu_rsp_ready = 1'b1;
    wire gpu_rsp_write;
    wire [15:0] gpu_rsp_tag;
    wire [7:0] gpu_rsp_status, gpu_rsp_length;
    wire gpu_r_valid;
    reg gpu_r_ready = 1'b1;
    wire [15:0] gpu_r_data;
    wire gpu_r_last;

    wire back_cmd_valid;
    reg back_cmd_ready = 1'b1;
    wire back_cmd_write;
    wire [21:0] back_cmd_addr;
    wire [6:0] back_cmd_words;
    wire [15:0] back_w_data;
    wire [1:0] back_w_mask;
    wire back_w_take;
    reg [15:0] back_r_data = 16'd0;
    reg back_r_valid = 1'b0;
    reg back_r_last = 1'b0;
    reg back_done = 1'b0;
    wire back_abort;
    wire quiescent, busy;
    wire [3:0] tx_level, rx_level;
    wire overflow_sticky, timeout_sticky;

    psramBackFabric dut (
        .clk(clk), .phy_clk(phy_clk), .reset_n(reset_n),
        .phy_reset_n(reset_n),
        .accept_enable(1'b1), .init_done_phy(1'b1),
        .mmio_valid(mmio_valid), .mmio_ready(mmio_ready),
        .mmio_addr(mmio_addr), .mmio_wdata(mmio_wdata),
        .mmio_wstrb(mmio_wstrb), .mmio_rdata(mmio_rdata),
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
        .gpu_rsp_status(gpu_rsp_status),
        .gpu_rsp_length(gpu_rsp_length), .gpu_r_valid(gpu_r_valid),
        .gpu_r_ready(gpu_r_ready), .gpu_r_data(gpu_r_data),
        .gpu_r_last(gpu_r_last),
        .back_cmd_valid(back_cmd_valid), .back_cmd_ready(back_cmd_ready),
        .back_cmd_write(back_cmd_write), .back_cmd_addr(back_cmd_addr),
        .back_cmd_words(back_cmd_words), .back_w_data(back_w_data),
        .back_w_mask(back_w_mask), .back_w_take(back_w_take),
        .back_r_data(back_r_data), .back_r_valid(back_r_valid),
        .back_r_last(back_r_last), .back_done(back_done),
        .back_abort(back_abort), .quiescent(quiescent), .busy(busy),
        .tx_level(tx_level), .rx_level(rx_level),
        .overflow_sticky(overflow_sticky),
        .timeout_sticky(timeout_sticky)
    );

    reg [15:0] memory [0:4095];
    reg phyBusy = 1'b0;
    reg phyWrite = 1'b0;
    reg [21:0] phyAddr = 22'd0;
    reg [6:0] phyWords = 7'd0;
    reg [6:0] phyBeat = 7'd0;
    integer commandCount = 0;
    assign back_w_take = phyBusy && phyWrite;

    always @(posedge phy_clk) begin
        back_r_valid <= 1'b0;
        back_r_last <= 1'b0;
        back_done <= 1'b0;
        if (!reset_n) begin
            phyBusy <= 1'b0;
            phyBeat <= 7'd0;
            commandCount <= 0;
        end else if (!phyBusy && back_cmd_valid && back_cmd_ready) begin
            phyBusy <= 1'b1;
            phyWrite <= back_cmd_write;
            phyAddr <= back_cmd_addr;
            phyWords <= back_cmd_words;
            phyBeat <= 7'd0;
            commandCount <= commandCount + 1;
        end else if (phyBusy) begin
            if (phyWrite) begin
                if (!back_w_mask[0])
                    memory[(phyAddr >> 1) + phyBeat][7:0] <= back_w_data[7:0];
                if (!back_w_mask[1])
                    memory[(phyAddr >> 1) + phyBeat][15:8] <= back_w_data[15:8];
            end else begin
                back_r_valid <= 1'b1;
                back_r_data <= memory[(phyAddr >> 1) + phyBeat];
                back_r_last <= phyBeat == phyWords - 7'd1;
            end
            if (phyBeat == phyWords - 7'd1) begin
                phyBusy <= 1'b0;
                back_done <= 1'b1;
            end else begin
                phyBeat <= phyBeat + 7'd1;
            end
        end
    end

    task send_gpu_write;
        input [21:0] addr;
        input [7:0] length;
        input [15:0] tag;
        integer words;
        integer i;
        begin
            words = (addr[0] + length + 1) / 2;
            @(negedge phy_clk);
            gpu_req_write = 1'b1;
            gpu_req_addr = addr;
            gpu_req_length = length;
            gpu_req_tag = tag;
            gpu_req_valid = 1'b1;
            @(posedge phy_clk);
            while (!gpu_req_ready)
                @(posedge phy_clk);
            @(negedge phy_clk);
            gpu_req_valid = 1'b0;
            for (i = 0; i < words; i = i + 1) begin
                gpu_w_data = 16'h4000 + i;
                gpu_w_mask = 2'b00;
                gpu_w_last = i == words - 1;
                gpu_w_valid = 1'b1;
                @(posedge phy_clk);
                while (!gpu_w_ready)
                    @(posedge phy_clk);
                @(negedge phy_clk);
            end
            gpu_w_valid = 1'b0;
            gpu_w_last = 1'b0;
            while (!gpu_submit_done && !gpu_submit_error)
                @(negedge phy_clk);
            if (gpu_submit_error)
                $fatal(1, "GPU write was aborted during ring fill");
            while (!(gpu_rsp_valid && gpu_rsp_ready))
                @(negedge phy_clk);
            if (!gpu_rsp_write || gpu_rsp_tag != tag || gpu_rsp_status != 0)
                $fatal(1, "bad write completion tag=%x status=%x",
                       gpu_rsp_tag, gpu_rsp_status);
            @(negedge phy_clk);
        end
    endtask

    task send_gpu_read_and_check;
        input [21:0] addr;
        input [7:0] length;
        input [15:0] tag;
        integer words;
        integer i;
        begin
            words = (addr[0] + length + 1) / 2;
            @(negedge phy_clk);
            gpu_req_write = 1'b0;
            gpu_req_addr = addr;
            gpu_req_length = length;
            gpu_req_tag = tag;
            gpu_req_valid = 1'b1;
            @(posedge phy_clk);
            while (!gpu_req_ready)
                @(posedge phy_clk);
            @(negedge phy_clk);
            gpu_req_valid = 1'b0;
            while (!gpu_submit_done && !gpu_submit_error)
                @(negedge phy_clk);
            if (gpu_submit_error)
                $fatal(1, "GPU read was aborted during ring fill");
            while (!(gpu_rsp_valid && gpu_rsp_ready))
                @(negedge phy_clk);
            if (gpu_rsp_write || gpu_rsp_tag != tag || gpu_rsp_status != 0 ||
                gpu_rsp_length != length)
                $fatal(1, "bad read completion");
            @(negedge phy_clk);
            i = 0;
            while (i < words) begin
                if (gpu_r_valid) begin
                    if (gpu_r_data !== 16'h4000 + i)
                        $fatal(1, "read word %0d got=%x want=%x",
                               i, gpu_r_data, 16'h4000 + i);
                    if (gpu_r_last !== (i == words - 1))
                        $fatal(1, "bad read last at word %0d", i);
                    i = i + 1;
                end
                @(negedge phy_clk);
            end
        end
    endtask

    task mmio_write_reg;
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

    task mmio_read_reg;
        input [11:0] address;
        output [31:0] value;
        begin
            @(negedge clk);
            mmio_addr = address;
            mmio_wstrb = 4'd0;
            mmio_valid = 1'b1;
            while (!mmio_ready) @(negedge clk);
            value = mmio_rdata;
            mmio_valid = 1'b0;
            @(negedge clk);
        end
    endtask

    integer k;
    reg [31:0] cpuValue;
    initial begin
        for (k = 0; k < 4096; k = k + 1)
            memory[k] = 16'hffff;
        repeat (5) @(posedge phy_clk);
        reset_n = 1'b1;
        repeat (5) @(posedge phy_clk);

        // 地址127、长度128会形成65个对齐字，并拆成1字+64字两个物理burst。
        send_gpu_write(22'd127, 8'd128, 16'h1234);
        if (commandCount != 2)
            $fatal(1, "write split count=%0d want=2", commandCount);
        send_gpu_read_and_check(22'd127, 8'd128, 16'h5678);
        if (commandCount != 4)
            $fatal(1, "read split count=%0d want=4", commandCount);

        // 固件读回矩形时使用的是4字节对齐访问。单独覆盖这条最短路径，避免
        // 只有奇地址三beat用例通过、对齐的两beat装包/拆包却没有被检查。
        mmio_write_reg(12'h008, 32'd256);
        mmio_write_reg(12'h00c, 32'h89ab_cdef);
        mmio_write_reg(12'h010, 32'b1111);
        mmio_write_reg(12'h014, 32'b0011); // submit + write
        wait (dut.cpuMmio.responseValidCpu);
        mmio_read_reg(12'h01c, cpuValue);
        if (cpuValue[24] !== 1'b1 || cpuValue[23:16] !== 8'd0)
            $fatal(1, "bad aligned CPU write completion %08x", cpuValue);
        if (memory[128] !== 16'hcdef || memory[129] !== 16'h89ab)
            $fatal(1, "aligned CPU write got %04x %04x",
                   memory[128], memory[129]);
        mmio_write_reg(12'h014, 32'b0100);

        mmio_write_reg(12'h008, 32'd256);
        mmio_write_reg(12'h014, 32'b0001); // submit read
        wait (dut.cpuMmio.responseValidCpu);
        mmio_read_reg(12'h018, cpuValue);
        if (cpuValue !== 32'h89ab_cdef)
            $fatal(1, "aligned CPU readback got %08x", cpuValue);
        mmio_read_reg(12'h01c, cpuValue);
        if (cpuValue[24] !== 1'b0 || cpuValue[23:16] !== 8'd0)
            $fatal(1, "bad aligned CPU read completion %08x", cpuValue);
        mmio_write_reg(12'h014, 32'b0100);

        // CPU邮箱从奇地址写4字节会形成3个16位beat；未选字节
        // 必须保持原值，之后的读完成帧再拼回同一个32位数。
        mmio_write_reg(12'h008, 32'd17);
        mmio_write_reg(12'h00c, 32'h1122_3344);
        mmio_write_reg(12'h010, 32'b1101);
        mmio_write_reg(12'h014, 32'b0011); // submit + write
        wait (dut.cpuMmio.responseValidCpu);
        mmio_read_reg(12'h01c, cpuValue);
        if (cpuValue[24] !== 1'b1 || cpuValue[23:16] !== 8'd0)
            $fatal(1, "bad CPU write completion %08x", cpuValue);
        if (memory[8] !== 16'h44ff || memory[9] !== 16'h22ff ||
            memory[10] !== 16'hff11)
            $fatal(1, "odd masked write got %04x %04x %04x",
                   memory[8], memory[9], memory[10]);
        mmio_write_reg(12'h014, 32'b0100); // clear response

        mmio_write_reg(12'h008, 32'd17);
        mmio_write_reg(12'h014, 32'b0001); // submit read
        wait (dut.cpuMmio.responseValidCpu);
        mmio_read_reg(12'h018, cpuValue);
        if (cpuValue !== 32'h1122_ff44)
            $fatal(1, "odd CPU readback got %08x", cpuValue);
        mmio_read_reg(12'h01c, cpuValue);
        if (cpuValue[24] !== 1'b0 || cpuValue[23:16] !== 8'd0)
            $fatal(1, "bad CPU read completion %08x", cpuValue);
        mmio_write_reg(12'h014, 32'b0100);

        repeat (20) @(posedge phy_clk);
        if (!quiescent || tx_level != 0 || rx_level != 0 ||
            overflow_sticky || timeout_sticky || back_abort)
            $fatal(1, "fabric did not return cleanly to idle");

        $display("PASS: framed rings, split GPU DMA and aligned/odd CPU MMIO");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "timeout");
    end
endmodule
