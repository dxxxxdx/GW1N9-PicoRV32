`timescale 1ns / 1ps
`default_nettype none

// Asset BSRAM -> GPU -> real TX/RX fabric -> two pin-level PSRAM models.
module tb_gpuAssets;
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

    wire gpu_req_valid;
    wire gpu_req_ready;
    wire gpu_req_write;
    wire [15:0] gpu_req_tag;
    wire [21:0] gpu_req_addr;
    wire [7:0] gpu_req_length;
    wire gpu_w_valid;
    wire gpu_w_ready;
    wire [15:0] gpu_w_data;
    wire gpu_w_last;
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
        .gpu_job_busy(gpu_job_busy),
        .gpu_req_valid(gpu_req_valid), .gpu_req_ready(gpu_req_ready),
        .gpu_req_write(gpu_req_write), .gpu_req_tag(gpu_req_tag),
        .gpu_req_addr(gpu_req_addr), .gpu_req_length(gpu_req_length),
        .gpu_req_flags(gpu_req_flags),
        .gpu_w_valid(gpu_w_valid), .gpu_w_ready(gpu_w_ready),
        .gpu_w_data(gpu_w_data), .gpu_w_mask(gpu_w_mask),
        .gpu_w_last(gpu_w_last),
        .gpu_submit_done(gpu_submit_done),
        .gpu_submit_error(gpu_submit_error),
        .gpu_rsp_valid(gpu_rsp_valid), .gpu_rsp_ready(gpu_rsp_ready),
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

    psramPinModel #(.DIE(0), .WORDS(307200)) die0 (
        .ck(psram_ck[0]), .cs_n(psram_cs_n[0]),
        .reset_n(psram_reset_n[0]), .dq(psram_dq[7:0]),
        .rwds(psram_rwds[0]), .cr0(cr0_die0),
        .command_count(commands_die0), .read_count(reads_die0),
        .write_count(writes_die0)
    );
    psramPinModel #(.DIE(1), .WORDS(307200)) die1 (
        .ck(psram_ck[1]), .cs_n(psram_cs_n[1]),
        .reset_n(psram_reset_n[1]), .dq(psram_dq[15:8]),
        .rwds(psram_rwds[1]), .cr0(cr0_die1),
        .command_count(commands_die1), .read_count(reads_die1),
        .write_count(writes_die1)
    );


    defparam dut.backFabric.ingress.FILL_TIMEOUT_CYCLES = 16'd512;
    wire gpu_job_busy, gpu_rsp_ready;
    wire [15:0] gpu_req_flags;
    wire [1:0] gpu_w_mask;
    wire font_read_valid, font_read_ready, font_read_data_valid;
    wire [11:0] font_read_word_addr;
    wire [15:0] font_read_data;
    reg gpu_mmio_valid = 0;
    reg [11:0] gpu_mmio_addr = 0;
    reg [31:0] gpu_mmio_wdata = 0;
    reg [3:0] gpu_mmio_wstrb = 0;
    wire gpu_mmio_ready;
    wire [31:0] gpu_mmio_rdata;
    reg font_mmio_valid = 0;
    reg [13:0] font_mmio_addr = 0;
    reg [31:0] font_mmio_wdata = 0;
    reg [3:0] font_mmio_wstrb = 0;
    wire font_mmio_ready;
    wire [31:0] font_mmio_rdata;
    gpuFontMemory assets (
        .clk(clk), .phy_clk(phy_clk), .reset_n(reset_n),
        .mmio_valid(font_mmio_valid), .mmio_ready(font_mmio_ready),
        .mmio_addr(font_mmio_addr), .mmio_wdata(font_mmio_wdata),
        .mmio_wstrb(font_mmio_wstrb), .mmio_rdata(font_mmio_rdata),
        .gpu_read_valid(font_read_valid), .gpu_read_ready(font_read_ready),
        .gpu_read_word_addr(font_read_word_addr), .gpu_read_data(font_read_data),
        .gpu_read_data_valid(font_read_data_valid), .cpu_write_busy()
    );
    rectangleGpu gpu (
        .clk(clk), .phy_clk(phy_clk), .reset_n(reset_n),
        .mmio_valid(gpu_mmio_valid), .mmio_ready(gpu_mmio_ready),
        .mmio_addr(gpu_mmio_addr), .mmio_wdata(gpu_mmio_wdata),
        .mmio_wstrb(gpu_mmio_wstrb), .mmio_rdata(gpu_mmio_rdata),
        .font_read_valid(font_read_valid), .font_read_ready(font_read_ready),
        .font_read_word_addr(font_read_word_addr), .font_read_data(font_read_data),
        .font_read_data_valid(font_read_data_valid),
        .gpu_job_busy(gpu_job_busy),
        .gpu_req_valid(gpu_req_valid), .gpu_req_ready(gpu_req_ready),
        .gpu_req_write(gpu_req_write), .gpu_req_tag(gpu_req_tag),
        .gpu_req_addr(gpu_req_addr), .gpu_req_length(gpu_req_length),
        .gpu_req_flags(gpu_req_flags), .gpu_w_valid(gpu_w_valid),
        .gpu_w_ready(gpu_w_ready), .gpu_w_data(gpu_w_data),
        .gpu_w_mask(gpu_w_mask), .gpu_w_last(gpu_w_last),
        .gpu_submit_done(gpu_submit_done), .gpu_submit_error(gpu_submit_error),
        .gpu_rsp_valid(gpu_rsp_valid), .gpu_rsp_ready(gpu_rsp_ready),
        .gpu_rsp_write(gpu_rsp_write), .gpu_rsp_tag(gpu_rsp_tag),
        .gpu_rsp_status(gpu_rsp_status)
    );

    task write_gpu;
        input [11:0] address;
        input [31:0] value;
        begin
            @(negedge clk);
            gpu_mmio_valid = 1; gpu_mmio_addr = address;
            gpu_mmio_wdata = value; gpu_mmio_wstrb = 15;
            while (!gpu_mmio_ready) @(negedge clk);
            gpu_mmio_valid = 0; gpu_mmio_wstrb = 0;
            @(negedge clk);
        end
    endtask
    task read_gpu;
        input [11:0] address;
        output [31:0] value;
        begin
            @(negedge clk);
            gpu_mmio_valid = 1; gpu_mmio_addr = address; gpu_mmio_wstrb = 0;
            while (!gpu_mmio_ready) @(negedge clk);
            value = gpu_mmio_rdata; gpu_mmio_valid = 0;
            @(negedge clk);
        end
    endtask
    task write_font;
        input [13:0] address;
        input [31:0] value;
        begin
            @(negedge clk);
            font_mmio_valid = 1; font_mmio_addr = address;
            font_mmio_wdata = value; font_mmio_wstrb = 15;
            while (!font_mmio_ready) @(negedge clk);
            font_mmio_valid = 0; font_mmio_wstrb = 0;
            @(negedge clk);
        end
    endtask
    task wait_job;
        input [7:0] expected_error;
        reg [31:0] value;
        begin
            value = 1;
            while (value[0]) read_gpu(12'h004, value);
            read_gpu(12'h034, value);
            if (value !== expected_error)
                $fatal(1, "GPU error got=%h expected=%h", value, expected_error);
            if (gpu_job_busy) $fatal(1, "CPU done while GPU still busy");
        end
    endtask
    task start;
        input [31:0] mode, source;
        input [15:0] x, y;
        begin
            write_gpu(12'h024, mode); write_gpu(12'h028, source);
            write_gpu(12'h008, x); write_gpu(12'h00c, y);
            write_gpu(12'h01c, 1);
        end
    endtask
    function [15:0] tile_color;
        input integer seed, index;
        begin
            tile_color = seed == 1 && index == 1 ? 16'h0000 : seed*4096 + index;
        end
    endfunction
    task load_tile;
        input [13:0] address;
        input integer seed;
        integer i, j, index;
        reg [31:0] value;
        begin
            for (i=0; i<16; i=i+2)
                write_font(address+i*2, {tile_color(seed,i+1), tile_color(seed,i)});
            for (i=0; i<32; i=i+1) begin
                value=0;
                for (j=0; j<8; j=j+1) begin
                    index = ((i/2)*3 + (i%2)*8 + j)%16;
                    value = value | (index << ((j/2)*8 + (j%2 == 0 ? 4 : 0)));
                end
                write_font(address+32+i*4, value);
            end
        end
    endtask
    task check_tile;
        input integer x, y, width, height, seed;
        input [15:0] background;
        integer r,c,index;
        reg [15:0] expected;
        begin
            for (r=0; r<height; r=r+1) for(c=0;c<width;c=c+1) begin
                index=(r*3+c)%16;
                expected=index==0 ? background : tile_color(seed,index);
                if (die0.memory[(y+r)*640+x+c] !== expected)
                    $fatal(1,"tile pixel (%0d,%0d) got=%h expected=%h",c,r,
                           die0.memory[(y+r)*640+x+c],expected);
            end
        end
    endtask
    reg stalled = 0;
    reg [18:0] heldPixel;
    always @(posedge phy_clk) begin
        if (stalled && (!gpu_w_valid || {gpu_w_data,gpu_w_mask,gpu_w_last} !== heldPixel))
            $fatal(1,"pixel changed under backpressure");
        stalled <= gpu_w_valid && !gpu_w_ready;
        heldPixel <= {gpu_w_data,gpu_w_mask,gpu_w_last};
        if (gpu_req_valid && gpu_req_ready &&
            (gpu_req_length > 128 || gpu_req_addr[6:0] + {1'b0,gpu_req_length} > 128))
            $fatal(1,"GPU request crossed 128-byte boundary");
    end
    integer i,r,c,beforeCommands;
    reg [31:0] value;
    reg [7:0] glyphByte;
    initial begin
        repeat(5) @(negedge clk); reset_n=1;
        wait(dut.phyInitDone0 && dut.phyInitDone1);
        repeat(5) @(negedge clk);
        load_tile(14'h1000,1);
        load_tile(14'h17f0,2); // Palette itself crosses a BSRAM boundary.
        for(i=0;i<4;i=i+1) write_font(14'h2ff0+i*4,32'h3cc35aa5);
        // Underlying rectangle proves zero indices keep old pixels, including at x=64 split.
        write_gpu(12'h010,16); write_gpu(12'h014,16); write_gpu(12'h018,16'h1234);
        start(0,0,60,1); wait_job(0);
        start(1,32'h03004000,60,1);
        fork
            wait_job(0);
            write_font(14'h2800,32'hffffffff); // CPU owns asset port during drawing.
        join
        check_tile(60,1,16,16,1,16'h1234);
        start(1,32'h030047f0,80,1); wait_job(0);
        check_tile(80,1,16,16,2,16'hffff);
        start(1,32'h030047f0,638,478); wait_job(0);
        check_tile(638,478,2,2,2,16'hffff);
        // ASCII red opaque foreground, transparent background, last glyph in bank 3.
        write_gpu(12'h02c,16'hf820); write_gpu(12'h030,16'h0000);
        start(2,32'h03005ff0,61,20); wait_job(0);
        for(r=0;r<16;r=r+1) for(c=0;c<8;c=c+1) begin
            case(r%4) 0:glyphByte=8'ha5;1:glyphByte=8'h5a;2:glyphByte=8'hc3;3:glyphByte=8'h3c;endcase
            if(die0.memory[(20+r)*640+61+c] !== (glyphByte[7-c]?16'hf800:16'hffff))
                $fatal(1,"ASCII foreground/transparent background mismatch %0d,%0d",c,r);
        end
        // Swap transparency: foreground transparent white, background opaque black.
        write_gpu(12'h02c,16'hffdf); write_gpu(12'h030,16'h0020);
        start(2,32'h03005ff0,100,20); wait_job(0);
        for(r=0;r<16;r=r+1) for(c=0;c<8;c=c+1) begin
            case(r%4) 0:glyphByte=8'ha5;1:glyphByte=8'h5a;2:glyphByte=8'hc3;3:glyphByte=8'h3c;endcase
            if(die0.memory[(20+r)*640+100+c] !== (glyphByte[7-c]?16'hffff:16'h0000))
                $fatal(1,"ASCII transparent foreground/opaque black background mismatch");
        end
        write_gpu(12'h02c,16'h0420); write_gpu(12'h030,16'h03e0);
        start(2,32'h03005ff0,120,20); wait_job(0);
        for(r=0;r<16;r=r+1) for(c=0;c<8;c=c+1) begin
            case(r%4) 0:glyphByte=8'ha5;1:glyphByte=8'h5a;2:glyphByte=8'hc3;3:glyphByte=8'h3c;endcase
            if(die0.memory[(20+r)*640+120+c] !== (glyphByte[7-c]?16'h0420:16'h03c0))
                $fatal(1,"ASCII green bit replication mismatch");
        end
        // Reject full-address aliases, misalignment, cross-region records, and invalid MODE.
        beforeCommands=commands_die0;
        start(1,32'h83004000,0,0); wait_job(1);
        start(1,32'h03004002,0,0); wait_job(1);
        start(1,32'h03005764,0,0); wait_job(1);
        start(1,32'hfffffff0,0,0); wait_job(1);
        start(2,32'h03005804,0,0); wait_job(1);
        start(2,32'h030057f0,0,0); wait_job(1);
        start(32'h100,32'h03004000,0,0); wait_job(1);
        if(commands_die0 != beforeCommands) $fatal(1,"invalid source emitted a PSRAM command");
        start(1,32'h03004000,640,0); wait_job(0);
        if(commands_die0 != beforeCommands) $fatal(1,"offscreen job emitted a command");
        // Ingress watchdog while GPU waits for a new source word; then recover normally.
        start(1,32'h03004000,0,0);
        wait(gpu.sourceColumn==4);
        force assets.gpu_read_ready=1'b0;
        wait_job(2);
        release assets.gpu_read_ready;
        write_gpu(12'h010,2); write_gpu(12'h014,1); write_gpu(12'h018,16'h07e0);
        start(0,0,0,0); wait_job(0);
        if(die0.memory[0] !== 16'h07e0 || die0.memory[1] !== 16'h07e0)
            $fatal(1,"GPU did not recover after submit timeout");
        // Execution failure is visible through ERROR, never mistaken for success.
        start(0,0,0,0);
        wait(gpu_rsp_valid);
        force gpu_rsp_status=8'h03;
        wait_job(3);
        release gpu_rsp_status;
        $display("PASS: GPU assets to PSRAM pins, per-tile palettes, RGXB5515 ASCII, clipping, source validation and timeout recovery");
        $finish;
    end
    initial begin #10000000; $fatal(1,"GPU asset integration watchdog"); end
endmodule
`default_nettype wire
