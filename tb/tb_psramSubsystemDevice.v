`timescale 1ns / 1ps
`default_nettype none

// Full CPU/GPU transaction path with two pin-level PSRAM responders. Unlike
// tb_psramSubsystemUplink, no internal IDDR signal is forced for a good read.
module tb_psramSubsystemDevice;
    GSR GSR (.GSRI(1'b1));
    reg clk = 1'b0;
    reg phy_clk = 1'b0;
    reg clk_p = 1'b0;
    reg reset_n = 1'b0;
    always #12.5 clk = ~clk;
    always #6.25 phy_clk = ~phy_clk;
    initial begin
        #3.906;
        forever #6.25 clk_p = ~clk_p;
    end

    reg transaction_valid = 1'b0;
    wire transaction_ready;
    reg [11:0] transaction_addr = 12'd0;
    reg [31:0] transaction_wdata = 32'd0;
    reg [3:0] transaction_wstrb = 4'd0;
    wire [31:0] transaction_rdata;
    reg cfg_valid = 1'b0;
    wire cfg_ready;
    reg [11:0] cfg_addr = 12'd0;
    reg [31:0] cfg_wdata = 32'd0;
    reg [3:0] cfg_wstrb = 4'd0;
    wire [31:0] cfg_rdata;

    reg gpu_req_valid = 1'b0;
    wire gpu_req_ready;
    reg gpu_req_write = 1'b0;
    reg [15:0] gpu_req_tag = 16'd0;
    reg [21:0] gpu_req_addr = 22'd0;
    reg [7:0] gpu_req_length = 8'd0;
    reg gpu_w_valid = 1'b0;
    wire gpu_w_ready;
    reg [15:0] gpu_w_data = 16'd0;
    reg gpu_w_last = 1'b0;
    wire gpu_submit_done, gpu_submit_error;
    wire gpu_rsp_valid, gpu_rsp_write;
    wire [15:0] gpu_rsp_tag;
    wire [7:0] gpu_rsp_status, gpu_rsp_length;
    wire gpu_r_valid, gpu_r_last;
    wire [15:0] gpu_r_data;
    wire [3:0] ck_phase;
    wire [1:0] psram_ck, psram_ck_n, psram_cs_n, psram_reset_n;
    wire [1:0] psram_rwds;
    wire [15:0] psram_dq;
    wire [15:0] cr0_die0, cr0_die1;
    wire [31:0] commands_die0, commands_die1;
    wire [31:0] reads_die0, reads_die1;
    wire [31:0] writes_die0, writes_die1;

    pullup (psram_rwds[0]);
    pullup (psram_rwds[1]);

    psramSubsystem #(.PHY_FREQ_HZ(80_000_000), .LATENCY(3)) dut (
        .clk(clk), .phy_clk(phy_clk), .clk_p(clk_p), .reset_n(reset_n),
        .ck_phase(ck_phase),
        .transaction_valid(transaction_valid),
        .transaction_ready(transaction_ready),
        .transaction_addr(transaction_addr),
        .transaction_wdata(transaction_wdata),
        .transaction_wstrb(transaction_wstrb),
        .transaction_rdata(transaction_rdata),
        .cfg_valid(cfg_valid), .cfg_ready(cfg_ready),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
        .cfg_wstrb(cfg_wstrb), .cfg_rdata(cfg_rdata),
        .swapcfg_valid(1'b0), .swapcfg_addr(12'd0),
        .swapcfg_wdata(32'd0), .swapcfg_wstrb(4'd0),
        .gpu_job_busy(1'b0),
        .gpu_req_valid(gpu_req_valid), .gpu_req_ready(gpu_req_ready),
        .gpu_req_write(gpu_req_write), .gpu_req_tag(gpu_req_tag),
        .gpu_req_addr(gpu_req_addr), .gpu_req_length(gpu_req_length),
        .gpu_req_flags(16'd0),
        .gpu_w_valid(gpu_w_valid), .gpu_w_ready(gpu_w_ready),
        .gpu_w_data(gpu_w_data), .gpu_w_mask(2'b00),
        .gpu_w_last(gpu_w_last),
        .gpu_submit_done(gpu_submit_done),
        .gpu_submit_error(gpu_submit_error),
        .gpu_rsp_valid(gpu_rsp_valid), .gpu_rsp_ready(1'b1),
        .gpu_rsp_write(gpu_rsp_write), .gpu_rsp_tag(gpu_rsp_tag),
        .gpu_rsp_status(gpu_rsp_status), .gpu_rsp_length(gpu_rsp_length),
        .gpu_r_valid(gpu_r_valid), .gpu_r_ready(1'b1),
        .gpu_r_data(gpu_r_data), .gpu_r_last(gpu_r_last),
        .hdmi_cmd_valid(1'b0), .hdmi_cmd_addr(22'd0),
        .hdmi_cmd_words(7'd0), .hdmi_frame_done(1'b0),
        .O_psram_ck(psram_ck), .O_psram_ck_n(psram_ck_n),
        .O_psram_cs_n(psram_cs_n),
        .O_psram_reset_n(psram_reset_n),
        .IO_psram_rwds(psram_rwds), .IO_psram_dq(psram_dq)
    );

    psramPinModel #(.DIE(0)) die0 (
        .ck(psram_ck[0]), .cs_n(psram_cs_n[0]),
        .reset_n(psram_reset_n[0]), .dq(psram_dq[7:0]),
        .rwds(psram_rwds[0]), .cr0(cr0_die0),
        .command_count(commands_die0), .read_count(reads_die0),
        .write_count(writes_die0)
    );
    psramPinModel #(.DIE(1)) die1 (
        .ck(psram_ck[1]), .cs_n(psram_cs_n[1]),
        .reset_n(psram_reset_n[1]), .dq(psram_dq[15:8]),
        .rwds(psram_rwds[1]), .cr0(cr0_die1),
        .command_count(commands_die1), .read_count(reads_die1),
        .write_count(writes_die1)
    );

    task mmio_write;
        input [11:0] address;
        input [31:0] value;
        begin
            @(negedge clk);
            transaction_addr = address;
            transaction_wdata = value;
            transaction_wstrb = 4'hf;
            transaction_valid = 1'b1;
            while (!transaction_ready) @(negedge clk);
            transaction_valid = 1'b0;
            transaction_wstrb = 4'd0;
            @(negedge clk);
        end
    endtask

    task mmio_read;
        input [11:0] address;
        output [31:0] value;
        begin
            @(negedge clk);
            transaction_addr = address;
            transaction_wstrb = 4'd0;
            transaction_valid = 1'b1;
            while (!transaction_ready) @(negedge clk);
            value = transaction_rdata;
            transaction_valid = 1'b0;
            @(negedge clk);
        end
    endtask

    task cfg_write;
        input [11:0] address;
        input [31:0] value;
        begin
            @(negedge clk);
            cfg_addr = address;
            cfg_wdata = value;
            cfg_wstrb = 4'hf;
            cfg_valid = 1'b1;
            while (!cfg_ready) @(negedge clk);
            cfg_valid = 1'b0;
            cfg_wstrb = 4'd0;
        end
    endtask

    integer gpu_write_responses = 0;
    integer gpu_read_responses = 0;
    integer gpu_read_beats = 0;
    always @(posedge phy_clk) begin
        if ($test$plusargs("TRACE_PS") && dut.phyRvalid0)
            $display("PHY READ t=%0t data=%h last=%b",
                     $time, dut.phyDout0, dut.phyRlast0);
        if (reset_n && gpu_submit_error)
            $fatal(1, "GPU request rejected");
        if (reset_n && gpu_rsp_valid) begin
            if (gpu_rsp_status !== 8'd0 || gpu_rsp_length !== 8'd8)
                $fatal(1, "GPU response status=%h length=%d",
                       gpu_rsp_status, gpu_rsp_length);
            if (gpu_rsp_write) begin
                if (gpu_rsp_tag !== 16'h1234)
                    $fatal(1, "GPU write tag=%h", gpu_rsp_tag);
                gpu_write_responses = gpu_write_responses + 1;
            end else begin
                if (gpu_rsp_tag !== 16'h5678)
                    $fatal(1, "GPU read tag=%h", gpu_rsp_tag);
                gpu_read_responses = gpu_read_responses + 1;
            end
        end
        if (reset_n && gpu_r_valid) begin
            if (gpu_r_data !== 16'h4000 + gpu_read_beats ||
                gpu_r_last !== (gpu_read_beats == 3))
                $fatal(1, "GPU read beat%0d data=%h last=%b",
                       gpu_read_beats, gpu_r_data, gpu_r_last);
            gpu_read_beats = gpu_read_beats + 1;
        end
    end

    task gpu_request;
        input write_request;
        input [15:0] tag;
        begin
            @(negedge phy_clk);
            gpu_req_write = write_request;
            gpu_req_addr = 22'h000080;
            gpu_req_length = 8'd8;
            gpu_req_tag = tag;
            gpu_req_valid = 1'b1;
            @(posedge phy_clk);
            while (!gpu_req_ready) @(posedge phy_clk);
            @(negedge phy_clk);
            gpu_req_valid = 1'b0;
        end
    endtask

    integer i;
    reg [31:0] value;
    initial begin
        repeat (5) @(posedge phy_clk);
        @(negedge phy_clk);
        reset_n = 1'b1;
        wait (dut.phyInitDone0 && dut.phyInitDone1);
        repeat (5) @(negedge phy_clk);
        if (cr0_die0 !== 16'h9fec || cr0_die1 !== 16'h9fec)
            $fatal(1, "startup CR0 not on pins: %h %h", cr0_die0, cr0_die1);

        cfg_write(12'h008, 32'd1); // direct CR0 read, die0
        wait (dut.diagBusyCpu);
        wait (!dut.diagBusyCpu);
        cfg_addr = 12'h010;
        #1;
        if (cfg_rdata !== 32'h0000_9fec)
            $fatal(1, "die0 CR0 response=%h", cfg_rdata);
        cfg_write(12'h008, 32'd3); // direct CR0 read, die1
        wait (dut.diagBusyCpu);
        wait (!dut.diagBusyCpu);
        cfg_addr = 12'h010;
        #1;
        if (cfg_rdata !== 32'h0000_9fec)
            $fatal(1, "die1 CR0 response=%h", cfg_rdata);

        mmio_write(12'h008, 32'h00001000);
        mmio_write(12'h00c, 32'h89ab_cdef);
        mmio_write(12'h010, 32'h0000000f);
        mmio_write(12'h014, 32'h00000003);
        wait (dut.backFabric.cpuMmio.responseValidCpu);
        mmio_read(12'h01c, value);
        if (value[23:16] !== 8'd0 || value[24] !== 1'b1)
            $fatal(1, "CPU write response=%h", value);
        if (die0.memory[2048] !== 16'hcdef ||
            die0.memory[2049] !== 16'h89ab)
            $fatal(1, "CPU write not stored: %h %h",
                   die0.memory[2048], die0.memory[2049]);
        mmio_write(12'h014, 32'h00000004);
        mmio_write(12'h014, 32'h00000001);
        wait (dut.backFabric.cpuMmio.responseValidCpu);
        mmio_read(12'h018, value);
        if (value !== 32'h89ab_cdef)
            $fatal(1, "CPU readback=%h want=89abcdef", value);
        mmio_write(12'h014, 32'h00000004);

        gpu_request(1'b1, 16'h1234);
        for (i = 0; i < 4; i = i + 1) begin
            @(negedge phy_clk);
            gpu_w_valid = 1'b1;
            gpu_w_data = 16'h4000 + i;
            gpu_w_last = i == 3;
            @(posedge phy_clk);
            while (!gpu_w_ready) @(posedge phy_clk);
        end
        @(negedge phy_clk);
        gpu_w_valid = 1'b0;
        gpu_w_last = 1'b0;
        wait (gpu_write_responses == 1);
        for (i = 0; i < 4; i = i + 1)
            if (die0.memory[64+i] !== 16'h4000+i)
                $fatal(1, "GPU write word%0d=%h", i, die0.memory[64+i]);
        gpu_request(1'b0, 16'h5678);
        wait (gpu_read_responses == 1 && gpu_read_beats == 4);

        repeat (10) @(negedge phy_clk);
        if (commands_die0 !== 32'd6 || commands_die1 !== 32'd2 ||
            dut.backFabric.tx_level !== 4'd0 ||
            dut.backFabric.rx_level !== 4'd0)
            $fatal(1, "wrong command/queue counts: cmd=%0d/%0d tx=%0d rx=%0d",
                   commands_die0, commands_die1,
                   dut.backFabric.tx_level, dut.backFabric.rx_level);
        $display("PASS: pin-level PSRAM CR0, CPU queue and GPU write/read");
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1, "pin-level PSRAM test timeout (cmd=%0d/%0d)",
               commands_die0, commands_die1);
    end
endmodule

`default_nettype wire
