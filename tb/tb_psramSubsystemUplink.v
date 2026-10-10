`timescale 1ns / 1ps

// CPU MMIO -> mailbox -> TX BSRAM -> engine -> switcher -> physical PHY.
// No PSRAM behavioral model is needed: this test checks that commands and
// write beats actually reach the PHY, and that their CA equals the old direct
// lw/sw controller's memory-command encoding. A read then intentionally times
// out because no memory is driving RWDS.
module tb_psramSubsystemUplink;
    // Gowin DDR primitives reference the root-level global-reset instance.
    GSR GSR (.GSRI(1'b1));
    reg clk = 1'b0;
    reg phy_clk = 1'b0;
    reg clk_p = 1'b0;
    reg reset_n = 1'b0;
    always #12.5 clk = ~clk;       // 40 MHz CPU
    always #6.25 phy_clk = ~phy_clk; // 80 MHz PHY
    initial begin
        #3.906;
        forever #6.25 clk_p = ~clk_p; // old trained phase: 5/16 cycle
    end

    reg transaction_valid = 1'b0;
    wire transaction_ready;
    reg [11:0] transaction_addr = 12'd0;
    reg [31:0] transaction_wdata = 32'd0;
    reg [3:0] transaction_wstrb = 4'd0;
    wire [31:0] transaction_rdata;
    reg cfg_valid = 1'b0;
    reg [11:0] cfg_addr = 12'd0;
    reg [31:0] cfg_wdata = 32'd0;
    reg [3:0] cfg_wstrb = 4'd0;
    wire [31:0] cfg_rdata;
    wire cfg_ready;
    reg gpu_req_valid = 1'b0;
    wire gpu_req_ready;
    reg [15:0] gpu_req_tag = 16'h1234;
    reg [21:0] gpu_req_addr = 22'd0;
    reg [7:0] gpu_req_length = 8'd0;
    reg gpu_w_valid = 1'b0;
    wire gpu_w_ready;
    reg [15:0] gpu_w_data = 16'd0;
    reg gpu_w_last = 1'b0;
    wire gpu_submit_done, gpu_submit_error;
    wire gpu_rsp_valid, gpu_rsp_write;
    wire [15:0] gpu_rsp_tag;
    wire [7:0] gpu_rsp_status;
    wire [3:0] ck_phase;
    wire [1:0] psram_ck, psram_ck_n, psram_cs_n, psram_reset_n;
    wire [1:0] psram_rwds;
    wire [15:0] psram_dq;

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
        .gpu_job_busy(1'b0), .gpu_req_valid(gpu_req_valid),
        .gpu_req_ready(gpu_req_ready), .gpu_req_write(1'b1),
        .gpu_req_tag(gpu_req_tag), .gpu_req_addr(gpu_req_addr),
        .gpu_req_length(gpu_req_length), .gpu_req_flags(16'd0),
        .gpu_w_valid(gpu_w_valid), .gpu_w_ready(gpu_w_ready),
        .gpu_w_data(gpu_w_data), .gpu_w_mask(2'b00),
        .gpu_w_last(gpu_w_last),
        .gpu_submit_done(gpu_submit_done),
        .gpu_submit_error(gpu_submit_error),
        .gpu_rsp_valid(gpu_rsp_valid), .gpu_rsp_ready(1'b1),
        .gpu_rsp_write(gpu_rsp_write), .gpu_rsp_tag(gpu_rsp_tag),
        .gpu_rsp_status(gpu_rsp_status), .gpu_r_ready(1'b1),
        .hdmi_cmd_valid(1'b0), .hdmi_cmd_addr(22'd0),
        .hdmi_cmd_words(7'd0), .hdmi_frame_done(1'b0),
        .O_psram_ck(psram_ck), .O_psram_ck_n(psram_ck_n),
        .O_psram_cs_n(psram_cs_n),
        .O_psram_reset_n(psram_reset_n),
        .IO_psram_rwds(psram_rwds), .IO_psram_dq(psram_dq)
    );

    localparam [21:0] TEST_ADDR = 22'h3f0000;
    localparam [21:0] GPU_ADDR = 22'h000080;
    integer writeCommands = 0;
    integer readCommands = 0;
    integer gpuCommands = 0;
    integer writeBeats = 0;
    integer gpuBeats = 0;
    integer pinWriteEdges = 0;
    integer pinReadEdges = 0;
    integer pinGpuEdges = 0;
    reg pinWriteArmed = 1'b0;
    reg pinReadArmed = 1'b0;
    reg pinGpuArmed = 1'b0;
    reg [47:0] expectedCa;
    reg [47:0] gpuCa;
    always @(posedge psram_ck[0] or negedge psram_ck[0]) begin
        #0.1;
        if (!psram_cs_n[0] && pinWriteArmed) begin
            case (pinWriteEdges)
                0: if (psram_dq[7:0] !== 8'h20) $fatal(1, "write CA byte0");
                1: if (psram_dq[7:0] !== 8'h03) $fatal(1, "write CA byte1");
                2: if (psram_dq[7:0] !== 8'hf0) $fatal(1, "write CA byte2");
                3, 4, 5: if (psram_dq[7:0] !== 8'h00)
                    $fatal(1, "write CA byte%0d=%h", pinWriteEdges,
                           psram_dq[7:0]);
                16: if (psram_dq[7:0] !== 8'hcd) $fatal(1, "write data byte0");
                17: if (psram_dq[7:0] !== 8'hef) $fatal(1, "write data byte1");
                18: if (psram_dq[7:0] !== 8'h89) $fatal(1, "write data byte2");
                19: if (psram_dq[7:0] !== 8'hab) $fatal(1, "write data byte3");
                default: begin end
            endcase
            if (pinWriteEdges >= 16 && pinWriteEdges < 20 &&
                psram_rwds[0] !== 1'b0)
                $fatal(1, "CPU write RWDS mask edge%0d=%b",
                       pinWriteEdges, psram_rwds[0]);
            pinWriteEdges = pinWriteEdges + 1;
        end else if (!psram_cs_n[0] && pinReadArmed) begin
            case (pinReadEdges)
                0: if (psram_dq[7:0] !== 8'ha0)
                    $fatal(1, "read CA byte0=%h", psram_dq[7:0]);
                1: if (psram_dq[7:0] !== 8'h03) $fatal(1, "read CA byte1");
                2: if (psram_dq[7:0] !== 8'hf0) $fatal(1, "read CA byte2");
                3, 4, 5: if (psram_dq[7:0] !== 8'h00)
                    $fatal(1, "read CA byte%0d=%h", pinReadEdges,
                           psram_dq[7:0]);
                default: begin end
            endcase
            pinReadEdges = pinReadEdges + 1;
        end else if (!psram_cs_n[0] && pinGpuArmed) begin
            if (pinGpuEdges < 6 &&
                psram_dq[7:0] !== gpuCa[47 - 8*pinGpuEdges -: 8])
                $fatal(1, "GPU CA byte%0d=%h want=%h", pinGpuEdges,
                       psram_dq[7:0], gpuCa[47 - 8*pinGpuEdges -: 8]);
            if (pinGpuEdges >= 16 && pinGpuEdges < 24 &&
                psram_dq[7:0] !==
                    ((pinGpuEdges & 1) != 0 ?
                     (8'h00 + (pinGpuEdges - 16)/2) : 8'h40))
                $fatal(1, "GPU data byte%0d=%h", pinGpuEdges,
                       psram_dq[7:0]);
            if (pinGpuEdges >= 16 && pinGpuEdges < 24 &&
                psram_rwds[0] !== 1'b0)
                $fatal(1, "GPU write RWDS mask edge%0d=%b",
                       pinGpuEdges, psram_rwds[0]);
            pinGpuEdges = pinGpuEdges + 1;
        end
    end
    always @(posedge phy_clk) begin
        if (reset_n && dut.phyCmdValid0 && dut.phyCmdReady0) begin
            expectedCa = {~dut.phyWr0, 13'b010_0000_0000_00,
                          dut.phyAddr0[21:4], 13'b0, dut.phyAddr0[3:1]};
            if (dut.phyAddr0 == TEST_ADDR && dut.phyWords0 == 7'd2 &&
                dut.phyWr0) begin
                writeCommands = writeCommands + 1;
                pinWriteArmed = 1'b1;
            end else if (dut.phyAddr0 == TEST_ADDR &&
                         dut.phyWords0 == 7'd2 && !dut.phyWr0) begin
                readCommands = readCommands + 1;
                pinReadArmed = 1'b1;
            end else if (dut.phyAddr0 == GPU_ADDR &&
                         dut.phyWords0 == 7'd4 && dut.phyWr0) begin
                gpuCommands = gpuCommands + 1;
                gpuCa = expectedCa;
                pinGpuArmed = 1'b1;
            end else begin
                $fatal(1, "unexpected PHY command addr=%h words=%d wr=%b",
                       dut.phyAddr0, dut.phyWords0, dut.phyWr0);
            end
            #1; // observe the CA shifter after its nonblocking assignment
            if (dut.phy0.dqSr[63:16] !== expectedCa)
                $fatal(1, "PHY CA=%h want=%h", dut.phy0.dqSr[63:16],
                       expectedCa);
        end
        if (reset_n && dut.phyWTake0) begin
            if (gpuCommands != 0) begin
                if (gpuBeats >= 4 ||
                    dut.phyDin0 !== 16'h4000 + gpuBeats ||
                    dut.phyMask0 !== 2'b00)
                    $fatal(1, "GPU beat%0d=%h mask=%b", gpuBeats,
                           dut.phyDin0, dut.phyMask0);
                gpuBeats = gpuBeats + 1;
            end else case (writeBeats)
                0: if (dut.phyDin0 !== 16'hcdef ||
                       dut.phyMask0 !== 2'b00)
                       $fatal(1, "write beat0=%h mask=%b",
                              dut.phyDin0, dut.phyMask0);
                1: if (dut.phyDin0 !== 16'h89ab ||
                       dut.phyMask0 !== 2'b00)
                       $fatal(1, "write beat1=%h mask=%b",
                              dut.phyDin0, dut.phyMask0);
                default: $fatal(1, "unexpected extra write beat");
            endcase
            if (gpuCommands == 0)
                writeBeats = writeBeats + 1;
        end
    end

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

    initial begin
        integer i;
        repeat (5) @(posedge phy_clk);
        @(negedge phy_clk);
        reset_n = 1'b1;
        wait (dut.phyInitDone0 && dut.phyInitDone1);
        if (ck_phase !== 4'd5)
            $fatal(1, "phase reset %d, expected trained phase 5", ck_phase);

        mmio_write(12'h008, {10'd0, TEST_ADDR});
        mmio_write(12'h00c, 32'h89ab_cdef);
        mmio_write(12'h010, 32'h0000_000f);
        mmio_write(12'h014, 32'h0000_0003);
        wait (dut.backFabric.cpuMmio.responseValidCpu);
        if (writeCommands != 1 || writeBeats != 2 || pinWriteEdges != 20)
            $fatal(1, "write PHY commands=%0d beats=%0d pin edges=%0d",
                   writeCommands, writeBeats, pinWriteEdges);
        pinWriteArmed = 1'b0;
        mmio_write(12'h014, 32'h0000_0004); // release CPU mailbox
        mmio_write(12'h014, 32'h0000_0001); // read same address
        wait (pinReadEdges >= 6);
        if (dut.phyWr0 !== 1'b0)
            $fatal(1, "read command became a write");
        pinReadArmed = 1'b0;
        wait (dut.backFabric.cpuMmio.responseValidCpu);
        mmio_write(12'h014, 32'h0000_0004);

        @(negedge phy_clk);
        gpu_req_addr = GPU_ADDR;
        gpu_req_length = 8'd8;
        gpu_req_valid = 1'b1;
        while (!gpu_req_ready) @(negedge phy_clk);
        gpu_req_valid = 1'b0;
        for (i = 0; i < 4; i = i + 1) begin
            @(negedge phy_clk);
            gpu_w_data = 16'h4000 + i;
            gpu_w_last = i == 3;
            gpu_w_valid = 1'b1;
            while (!gpu_w_ready) @(negedge phy_clk);
        end
        @(negedge phy_clk);
        gpu_w_valid = 1'b0;
        gpu_w_last = 1'b0;
        wait (gpu_rsp_valid || gpu_submit_error);
        if (gpu_submit_error || !gpu_rsp_write ||
            gpu_rsp_tag !== 16'h1234 || gpu_rsp_status !== 8'd0 ||
            gpuCommands != 1 || gpuBeats != 4 || pinGpuEdges != 24)
            $fatal(1, "GPU uplink failed cmds=%0d beats=%0d pinEdges=%0d",
                   gpuCommands, gpuBeats, pinGpuEdges);

        // The direct diagnostic uses neither the TX/RX rings nor the GPU.
        // Verify that its raw-IDDR trace survives the PHY-to-CPU CDC.
        cfg_addr = 12'h028;
        #1;
        if (cfg_rdata !== 32'h5257_4431)
            $fatal(1, "diagnostic bitstream ID mismatch %h", cfg_rdata);
        wait (dut.phy0.diag_cr0_ready);
        force dut.phy0.rwdsInRis = 1'b1;
        force dut.phy0.rwdsInFal = 1'b0;
        force dut.phy0.dqInRis = 8'h9f;
        force dut.phy0.dqInFal = 8'hec;
        cfg_write(12'h008, 32'd1);
        wait (dut.diagBusyCpu);
        wait (!dut.diagBusyCpu);
        cfg_addr = 12'h010;
        #1;
        if (cfg_rdata !== 32'h0000_9fec)
            $fatal(1, "diagnostic data through CDC %h", cfg_rdata);
        cfg_addr = 12'h020;
        #1;
        if (cfg_rdata === 32'd0 || cfg_rdata[1:0] !== 2'b10)
            $fatal(1, "diagnostic trace through CDC %h", cfg_rdata);
        release dut.phy0.rwdsInRis;
        release dut.phy0.rwdsInFal;
        release dut.phy0.dqInRis;
        release dut.phy0.dqInFal;
        $display("PASS: CPU queue read/write and GPU write reach die0 PSRAM pins; old CA/write timing match");
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1, "uplink timeout");
    end
endmodule
