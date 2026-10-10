`timescale 1ns / 1ps

module tb_psramSwitcher;
    reg clk = 1'b0;
    reg reset_n = 1'b0;
    always #5 clk = ~clk;

    reg back_cmd_valid = 0;
    wire back_cmd_ready;
    reg back_cmd_write = 0;
    reg [21:0] back_cmd_addr = 0;
    reg [6:0] back_cmd_words = 1;
    reg [15:0] back_w_data = 0;
    reg [1:0] back_w_mask = 2'b11;
    wire back_w_take;
    wire [15:0] back_r_data;
    wire back_r_valid, back_r_last, back_done;
    reg back_abort = 0;
    reg back_quiescent = 1;
    reg back_producer_busy = 0;
    wire back_accept_enable;

    reg hdmi_cmd_valid = 0;
    wire hdmi_cmd_ready;
    reg [21:0] hdmi_cmd_addr = 0;
    reg [6:0] hdmi_cmd_words = 1;
    wire [15:0] hdmi_r_data;
    wire hdmi_r_valid, hdmi_r_last, hdmi_done;

    reg swap_request_pulse = 0;
    reg frame_done_pulse = 0;
    wire swap_request_hdmi, swap_pending, swap_done_toggle;
    wire [15:0] swap_count;
    wire front_die, back_die, any_busy, back_active, hdmi_active;

    wire phy0_cmd_valid;
    reg phy0_cmd_ready = 1;
    wire phy0_cmd_wr;
    wire [21:0] phy0_cmd_addr;
    wire [6:0] phy0_cmd_words;
    wire [15:0] phy0_w_data;
    wire [1:0] phy0_w_mask;
    reg phy0_w_take = 0;
    reg [15:0] phy0_r_data = 16'h0a0a;
    reg phy0_r_valid = 0, phy0_r_last = 0, phy0_busy = 0, phy0_done = 0;
    wire phy1_cmd_valid;
    reg phy1_cmd_ready = 1;
    wire phy1_cmd_wr;
    wire [21:0] phy1_cmd_addr;
    wire [6:0] phy1_cmd_words;
    wire [15:0] phy1_w_data;
    wire [1:0] phy1_w_mask;
    reg phy1_w_take = 0;
    reg [15:0] phy1_r_data = 16'h1b1b;
    reg phy1_r_valid = 0, phy1_r_last = 0, phy1_busy = 0, phy1_done = 0;

    psramSwitcher dut (
        .clk(clk), .reset_n(reset_n),
        .back_cmd_valid(back_cmd_valid), .back_cmd_ready(back_cmd_ready),
        .back_cmd_write(back_cmd_write), .back_cmd_addr(back_cmd_addr),
        .back_cmd_words(back_cmd_words), .back_w_data(back_w_data),
        .back_w_mask(back_w_mask), .back_w_take(back_w_take),
        .back_r_data(back_r_data), .back_r_valid(back_r_valid),
        .back_r_last(back_r_last), .back_done(back_done),
        .back_abort(back_abort), .back_quiescent(back_quiescent),
        .back_producer_busy(back_producer_busy),
        .back_accept_enable(back_accept_enable),
        .hdmi_cmd_valid(hdmi_cmd_valid), .hdmi_cmd_ready(hdmi_cmd_ready),
        .hdmi_cmd_addr(hdmi_cmd_addr), .hdmi_cmd_words(hdmi_cmd_words),
        .hdmi_r_data(hdmi_r_data), .hdmi_r_valid(hdmi_r_valid),
        .hdmi_r_last(hdmi_r_last), .hdmi_done(hdmi_done),
        .swap_request_pulse(swap_request_pulse),
        .frame_done_pulse(frame_done_pulse),
        .swap_request_hdmi(swap_request_hdmi), .swap_pending(swap_pending),
        .swap_done_toggle(swap_done_toggle), .swap_count(swap_count),
        .front_die(front_die), .back_die(back_die), .any_busy(any_busy),
        .back_active(back_active), .hdmi_active(hdmi_active),
        .phy0_cmd_valid(phy0_cmd_valid), .phy0_cmd_ready(phy0_cmd_ready),
        .phy0_cmd_wr(phy0_cmd_wr), .phy0_cmd_addr(phy0_cmd_addr),
        .phy0_cmd_words(phy0_cmd_words), .phy0_w_data(phy0_w_data),
        .phy0_w_mask(phy0_w_mask), .phy0_w_take(phy0_w_take),
        .phy0_r_data(phy0_r_data), .phy0_r_valid(phy0_r_valid),
        .phy0_r_last(phy0_r_last), .phy0_busy(phy0_busy),
        .phy0_done(phy0_done), .phy0_init_done(1'b1),
        .phy1_cmd_valid(phy1_cmd_valid), .phy1_cmd_ready(phy1_cmd_ready),
        .phy1_cmd_wr(phy1_cmd_wr), .phy1_cmd_addr(phy1_cmd_addr),
        .phy1_cmd_words(phy1_cmd_words), .phy1_w_data(phy1_w_data),
        .phy1_w_mask(phy1_w_mask), .phy1_w_take(phy1_w_take),
        .phy1_r_data(phy1_r_data), .phy1_r_valid(phy1_r_valid),
        .phy1_r_last(phy1_r_last), .phy1_busy(phy1_busy),
        .phy1_done(phy1_done), .phy1_init_done(1'b1)
    );

    always @(posedge clk) begin
        if (!reset_n) begin
            phy0_busy <= 0;
            phy1_busy <= 0;
        end else begin
            if (phy0_cmd_valid && phy0_cmd_ready) phy0_busy <= 1;
            if (phy1_cmd_valid && phy1_cmd_ready) phy1_busy <= 1;
            if (phy0_done) phy0_busy <= 0;
            if (phy1_done) phy1_busy <= 0;
        end
    end

    task finish0;
        begin
            @(negedge clk); phy0_done = 1;
            @(negedge clk); phy0_done = 0;
        end
    endtask
    task finish1;
        begin
            @(negedge clk); phy1_done = 1;
            @(negedge clk); phy1_done = 0;
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        reset_n = 1;
        repeat (2) @(negedge clk);
        if (front_die !== 1 || back_die !== 0 || !back_accept_enable)
            $fatal(1, "bad reset mapping");

        // FRONT/BACK是两条独立物理die通路，可以同拍发起。
        back_cmd_valid = 1;
        back_cmd_addr = 22'h00120;
        back_cmd_words = 7'd4;
        hdmi_cmd_valid = 1;
        hdmi_cmd_addr = 22'h00240;
        hdmi_cmd_words = 7'd64;
        #1;
        if (!back_cmd_ready || !hdmi_cmd_ready || !phy0_cmd_valid ||
            !phy1_cmd_valid || phy0_cmd_addr != 22'h00120 ||
            phy1_cmd_addr != 22'h00240)
            $fatal(1, "front/back concurrent routing failed");
        @(negedge clk);
        back_cmd_valid = 0;
        hdmi_cmd_valid = 0;
        phy0_r_valid = 1;
        phy1_r_valid = 1;
        @(posedge clk);
        @(negedge clk);
        #1;
        if (!back_r_valid || back_r_data != 16'h0a0a ||
            !hdmi_r_valid || hdmi_r_data != 16'h1b1b)
            $fatal(1, "read data returned to wrong owner");
        phy0_r_valid = 0;
        phy1_r_valid = 0;
        fork finish0(); finish1(); join

        // GPU作业还在生成后续burst时，swap只记为pending：BACK入口继续开放，
        // HDMI也继续刷新旧FRONT，不能在这次帧边界停住。
        back_producer_busy = 1;
        back_quiescent = 0;
        @(negedge clk);
        swap_request_pulse = 1;
        frame_done_pulse = 1;
        #1;
        if (!back_accept_enable || swap_request_hdmi)
            $fatal(1, "busy producer was blocked or HDMI armed too early");
        @(negedge clk);
        swap_request_pulse = 0;
        frame_done_pulse = 0;
        if (!swap_pending || !back_accept_enable || !hdmi_cmd_ready)
            $fatal(1, "swap barrier was not latched");

        back_cmd_valid = 1;
        back_cmd_write = 1;
        back_cmd_addr = 22'h00300;
        back_cmd_words = 7'd2;
        back_w_data = 16'h55aa;
        back_w_mask = 2'b01;
        #1;
        if (!back_cmd_ready || !phy0_cmd_valid || phy1_cmd_valid)
            $fatal(1, "committed BACK frame could not drain during swap");
        @(negedge clk);
        back_cmd_valid = 0;
        #1;
        if (!back_w_take)
            $fatal(1, "BACK write buffer did not accept first beat");
        @(posedge clk);
        @(negedge clk);
        back_w_data = 16'ha55a;
        back_w_mask = 2'b10;
        phy0_w_take = 1;
        #1;
        if (phy0_w_data != 16'h55aa || phy0_w_mask != 2'b01)
            $fatal(1, "first masked BACK beat was reordered");
        @(posedge clk);
        @(negedge clk);
        #1;
        if (phy0_w_data != 16'ha55a || phy0_w_mask != 2'b10)
            $fatal(1, "second masked BACK beat was reordered");
        @(posedge clk);
        @(negedge clk);
        phy0_w_take = 0;
        finish0();
        repeat (2) @(negedge clk);
        if (!swap_pending || front_die != 1)
            $fatal(1, "swap ignored busy producer or non-quiescent fabric");

        // 作业结束后封入口；队列排空才武装HDMI，真正的下一帧边界才允许翻转。
        back_producer_busy = 0;
        @(negedge clk);
        if (back_accept_enable || swap_request_hdmi)
            $fatal(1, "ingress/drain barrier did not engage after producer idle");
        back_quiescent = 1;
        @(negedge clk);
        if (!swap_request_hdmi || !hdmi_cmd_ready)
            $fatal(1, "HDMI swap was not armed after BACK drained");
        frame_done_pulse = 1;
        @(negedge clk);
        frame_done_pulse = 0;
        repeat (3) @(negedge clk);
        if (swap_pending || front_die != 0 || back_die != 1 ||
            swap_count != 16'd1 || !back_accept_enable)
            $fatal(1, "atomic die flip did not occur after both sides drained");

        // 翻转后BACK必须指向die1。
        back_cmd_write = 0;
        back_cmd_valid = 1;
        back_cmd_addr = 22'h00400;
        #1;
        if (!phy1_cmd_valid || phy0_cmd_valid)
            $fatal(1, "BACK did not follow the new mapping");

        $display("PASS: one BACK bus drains committed frames before atomic swap");
        $finish;
    end
endmodule
