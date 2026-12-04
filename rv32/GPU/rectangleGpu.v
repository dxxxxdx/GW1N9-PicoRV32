`timescale 1ns / 1ps
`default_nettype none

// MMIO 控制的矩形、16x16 独立调色板图块及 8x16 ASCII GPU。
// CPU 时钟域锁存一条命令，80 MHz PHY 时钟域完成裁剪、地址生成和突发拆分。
// 素材经一个源字和一个输出像素寄存器直接填入事务环，无展开图像中转 RAM。
module rectangleGpu #(
    parameter integer FRAME_WIDTH = 640,
    parameter integer FRAME_HEIGHT = 480,
    parameter integer MAX_BURST_WORDS = 64
) (
    input  wire        clk,
    input  wire        phy_clk,
    input  wire        reset_n,

    input  wire        mmio_valid,
    output reg         mmio_ready,
    input  wire [11:0] mmio_addr,
    input  wire [31:0] mmio_wdata,
    input  wire [ 3:0] mmio_wstrb,
    output reg  [31:0] mmio_rdata,

    output reg         font_read_valid,
    input  wire        font_read_ready,
    output reg  [11:0] font_read_word_addr,
    input  wire [15:0] font_read_data,
    input  wire        font_read_data_valid,

    output reg         gpu_job_busy,
    output reg         gpu_req_valid,
    input  wire        gpu_req_ready,
    output wire        gpu_req_write,
    output reg  [15:0] gpu_req_tag,
    output reg  [21:0] gpu_req_addr,
    output reg  [ 7:0] gpu_req_length,
    output wire [15:0] gpu_req_flags,
    output reg         gpu_w_valid,
    input  wire        gpu_w_ready,
    output wire [15:0] gpu_w_data,
    output wire [ 1:0] gpu_w_mask,
    output wire        gpu_w_last,
    input  wire        gpu_submit_done,
    input  wire        gpu_submit_error,
    input  wire        gpu_rsp_valid,
    output wire        gpu_rsp_ready,
    input  wire        gpu_rsp_write,
    input  wire [15:0] gpu_rsp_tag,
    input  wire [ 7:0] gpu_rsp_status
);
    localparam [4:0] G_IDLE        = 5'd0,
                     G_CAPTURE     = 5'd1,
                     G_COMPARE     = 5'd2,
                     G_CLIP        = 5'd3,
                     G_VALIDATE    = 5'd4,
                     G_PREP        = 5'd5,
                     G_REQUEST     = 5'd6,
                     G_DATA        = 5'd7,
                     G_WAIT_SUBMIT = 5'd8,
                     G_WAIT_RSP    = 5'd9,
                     G_CHECK_RSP   = 5'd10,
                     G_ADVANCE     = 5'd11,
                     G_SPLIT       = 5'd12,
                     G_FORM_REQ    = 5'd13,
                     G_PAL_REQ     = 5'd14,
                     G_PAL_WAIT    = 5'd15,
                     G_SRC_PREP    = 5'd16,
                     G_SRC_REQ     = 5'd17,
                     G_SRC_WAIT    = 5'd18,
                     G_PIXEL       = 5'd19,
                     G_FINISH      = 5'd20,
                     G_PAL_START   = 5'd21,
                     G_SRC_CHECK   = 5'd22,
                     G_NEXT_ROW    = 5'd23;
    localparam integer STRIDE_BYTES = FRAME_WIDTH * 2;
    localparam [15:0] FRAME_WIDTH_U16 = FRAME_WIDTH[15:0];
    localparam [15:0] FRAME_HEIGHT_U16 = FRAME_HEIGHT[15:0];
    localparam [9:0] MAX_BURST_WORDS_U10 = MAX_BURST_WORDS[9:0];
    localparam [21:0] STRIDE_BYTES_U22 = STRIDE_BYTES[21:0];

    reg [15:0] xReg, yReg, widthReg, heightReg, colorReg;
    reg [15:0] jobX, jobY, jobWidth, jobHeight, jobColor;
    reg [31:0] modeReg, sourceReg;
    reg [15:0] foregroundReg, backgroundReg;
    reg [1:0] jobMode;
    reg jobValid;
    reg [11:0] jobSourceWord;
    reg [15:0] jobForeground, jobBackground;
    reg [7:0] lastError;
    wire stagedValid = modeReg == 32'd0 ||
        (modeReg == 32'd1 && sourceReg >= 32'h03004000 &&
         sourceReg <= 32'h03005760 && sourceReg[1:0] == 2'b00) ||
        (modeReg == 32'd2 && sourceReg >= 32'h03005800 &&
         sourceReg <= 32'h03005ff0 && sourceReg[3:0] == 4'b0000);

    function [31:0] mergeBytes;
        input [31:0] oldValue, newValue;
        input [3:0] strobe;
        integer lane;
        begin
            mergeBytes = oldValue;
            for (lane = 0; lane < 4; lane = lane + 1)
                if (strobe[lane]) mergeBytes[lane*8 +: 8] = newValue[lane*8 +: 8];
        end
    endfunction
    function [15:0] mergeLowBytes;
        input [15:0] oldValue;
        input [31:0] newValue;
        input [3:0] strobe;
        begin
            mergeLowBytes = oldValue;
            if (strobe[0]) mergeLowBytes[7:0] = newValue[7:0];
            if (strobe[1]) mergeLowBytes[15:8] = newValue[15:8];
        end
    endfunction
    reg        requestToggle;
    reg        cpuBusy;
    reg [15:0] completionCount;
    reg        doneMeta, doneSync, doneSeen;

    // START 时把参数复制到 job*，作业结束前保持不变。requestToggle 经过两级
    // 同步进入 PHY 域；job* 保持到完成应答返回，GPU 看到同步请求后一次捕获
    // 稳定数据包。多位参数不逐位独立同步，避免增加大量无用寄存器。
    always @(posedge clk) begin
        mmio_ready <= mmio_valid;
        doneMeta <= doneTogglePhy;
        doneSync <= doneMeta;

        if (!reset_n) begin
            mmio_ready     <= 1'b0;
            xReg           <= 16'd0;
            yReg           <= 16'd0;
            widthReg       <= 16'd0;
            heightReg      <= 16'd0;
            colorReg       <= 16'd0;
            jobX           <= 16'd0;
            jobY           <= 16'd0;
            jobWidth       <= 16'd0;
            jobHeight      <= 16'd0;
            jobColor       <= 16'd0;
            modeReg <= 32'd0;
            sourceReg <= 32'd0;
            foregroundReg <= 16'hffff;
            backgroundReg <= 16'h0000;
            jobMode <= 2'd0;
            jobValid <= 1'b1;
            jobSourceWord <= 12'd0;
            jobForeground <= 16'd0;
            jobBackground <= 16'd0;
            lastError <= 8'd0;
            requestToggle  <= 1'b0;
            cpuBusy        <= 1'b0;
            completionCount <= 16'd0;
            doneMeta       <= 1'b0;
            doneSync       <= 1'b0;
            doneSeen       <= 1'b0;
        end else begin
            if (doneSync != doneSeen) begin
                doneSeen <= doneSync;
                cpuBusy <= 1'b0;
                lastError <= errorPhy;
                completionCount <= completionCount + 16'd1;
            end

            // GPU 没有命令队列。busy 时总线仍正常应答，但参数和 START 写入被丢弃；
            // 软件必须等 idle 后再完整写下一组参数。
            if (mmio_valid && !mmio_ready && |mmio_wstrb && !cpuBusy) begin
                case (mmio_addr[11:2])
                    10'd2: xReg <= mergeLowBytes(xReg, mmio_wdata, mmio_wstrb);
                    10'd3: yReg <= mergeLowBytes(yReg, mmio_wdata, mmio_wstrb);
                    10'd4: widthReg <= mergeLowBytes(widthReg, mmio_wdata, mmio_wstrb);
                    10'd5: heightReg <= mergeLowBytes(heightReg, mmio_wdata, mmio_wstrb);
                    10'd6: colorReg <= mergeLowBytes(colorReg, mmio_wdata, mmio_wstrb);
                    10'd7: if (mmio_wstrb[0] && mmio_wdata[0]) begin
                        jobX <= xReg;
                        jobY <= yReg;
                        jobWidth <= widthReg;
                        jobHeight <= heightReg;
                        jobColor <= colorReg;
                        jobMode <= modeReg[1:0];
                        jobValid <= stagedValid;
                        // 已检查完整地址；窗口基址 0x03004000 按 8 KiB 对齐。
                        jobSourceWord <= sourceReg[12:1];
                        jobForeground <= foregroundReg;
                        jobBackground <= backgroundReg;
                        lastError <= 8'd0;
                        requestToggle <= ~requestToggle;
                        cpuBusy <= 1'b1;
                    end
                    10'd9: modeReg <= mergeBytes(modeReg, mmio_wdata, mmio_wstrb);
                    10'd10: sourceReg <= mergeBytes(sourceReg, mmio_wdata, mmio_wstrb);
                    10'd11: foregroundReg <= mergeLowBytes(foregroundReg, mmio_wdata, mmio_wstrb);
                    10'd12: backgroundReg <= mergeLowBytes(backgroundReg, mmio_wdata, mmio_wstrb);
                    default: begin end
                endcase
            end
        end
    end

    always @* begin
        case (mmio_addr[11:2])
            10'd0: mmio_rdata = 32'h4750_5531; // "GPU1"
            10'd1: mmio_rdata = {completionCount, 15'd0, cpuBusy};
            10'd2: mmio_rdata = {16'd0, xReg};
            10'd3: mmio_rdata = {16'd0, yReg};
            10'd4: mmio_rdata = {16'd0, widthReg};
            10'd5: mmio_rdata = {16'd0, heightReg};
            10'd6: mmio_rdata = {16'd0, colorReg};
            10'd8: mmio_rdata = {FRAME_HEIGHT[15:0], FRAME_WIDTH[15:0]};
            10'd9: mmio_rdata = modeReg;
            10'd10: mmio_rdata = sourceReg;
            10'd11: mmio_rdata = {16'd0, foregroundReg};
            10'd12: mmio_rdata = {16'd0, backgroundReg};
            10'd13: mmio_rdata = {24'd0, lastError};
            default: mmio_rdata = 32'd0;
        endcase
    end

    reg [4:0] gpuState;
    reg [2:0] phyResetPipe = 3'b000;
    reg reqMetaPhy, reqSyncPhy, reqSeenPhy;
    reg doneTogglePhy;
    reg [21:0] rowStart;
    reg [21:0] currentAddr;
    reg [9:0] rowWords;
    reg [9:0] wordsLeft;
    reg [8:0] rowsLeft;
    reg [15:0] colorPhy;
    reg [1:0] modePhy;
    reg validPhy;
    reg [11:0] sourceBase;
    reg [15:0] foregroundPhy, backgroundPhy;
    reg [7:0] errorPhy;
    reg [15:0] palette [0:15];
    reg [3:0] paletteIndex;
    reg [3:0] sourceRow;
    reg [4:0] sourceColumn;
    reg [15:0] sourceWord;
    reg [11:0] cachedAddress;
    reg cacheValid;
    reg sourceReturnData;
    reg [15:0] pixelData;
    reg [1:0] pixelMask;
    reg palettePhase;
    reg [11:0] paletteAddress, pixelAddress, sourceRowBase;
    wire cacheHit = cacheValid && cachedAddress == pixelAddress;
    reg [3:0] paletteSelect;
    always @* begin
        case (sourceColumn[1:0])
            2'd0: paletteSelect = sourceWord[7:4];
            2'd1: paletteSelect = sourceWord[3:0];
            2'd2: paletteSelect = sourceWord[15:12];
            default: paletteSelect = sourceWord[11:8];
        endcase
    end
    wire [7:0] asciiByte = sourceRow[0] ? sourceWord[15:8] : sourceWord[7:0];
    wire asciiBit = asciiByte[3'd7 - sourceColumn[2:0]];
    wire [15:0] asciiColor = asciiBit ? foregroundPhy : backgroundPhy;
    reg [15:0] xPhy, yPhy, widthPhy, heightPhy;
    reg [9:0] xAvailable;
    reg [8:0] yAvailable;
    reg widthNeedsClip, heightNeedsClip;
    reg [9:0] remainingWords;
    reg [21:0] nextAddr;
    reg [6:0] burstWords;
    reg [6:0] beatsRemaining;
    reg [15:0] nextTagPhy;
    reg        rspWritePhy;
    reg [15:0] rspTagPhy;
    reg [ 7:0] rspStatusPhy;
    reg        rspErrorPhy;
    reg [ 6:0] lengthLimitPhy;
    reg [ 6:0] boundaryLimitPhy;
    reg        gpuRspReadyReg;
    reg        rspAcceptedPhy;
    wire [21:0] jobXExt = {6'd0, xPhy};
    wire [21:0] jobYExt = {6'd0, yPhy};
    // 一行 640 个 RGB565 像素 = 1280 字节 = 1024 + 256，用移位加法算行地址。
    wire [21:0] jobStartAddr = (jobYExt << 10) + (jobYExt << 8) +
                                (jobXExt << 1);
    // PSRAM 已配置为 128 字节回绕。矩形可以从任意 X 开始，因此第一笔突发可能
    // 不满 64 像素；先截到下一个 128 字节边界，后续再发完整 64 像素突发。
    wire [6:0] wordsTo128Boundary =
        7'd64 - {1'b0, currentAddr[6:1]};
    wire [6:0] wordsLimitedByLength =
        wordsLeft > MAX_BURST_WORDS_U10 ?
        MAX_BURST_WORDS_U10[6:0] : wordsLeft[6:0];
    assign gpu_req_write = 1'b1;
    assign gpu_req_flags = 16'd0;
    assign gpu_w_data = modePhy == 2'd0 ? colorPhy : pixelData;
    assign gpu_w_mask = modePhy == 2'd0 ? 2'b00 : pixelMask;
    assign gpu_w_last = beatsRemaining == 7'd1;
    // ready 经本地寄存再送 Dispatcher，切断 GPU 状态位的高扇出反向路径。
    assign gpu_rsp_ready = gpuRspReadyReg && !rspAcceptedPhy;

    always @(posedge phy_clk) begin
        phyResetPipe <= {phyResetPipe[1:0], reset_n};
        reqMetaPhy <= requestToggle;
        reqSyncPhy <= reqMetaPhy;
        gpuRspReadyReg <= gpuState == G_WAIT_RSP && !rspAcceptedPhy;
        // Capture the external handshake before it controls the FSM transition.
        rspAcceptedPhy <= gpu_rsp_valid && gpu_rsp_ready;
        if (gpu_rsp_valid && gpu_rsp_ready) begin
            rspWritePhy <= gpu_rsp_write;
            rspTagPhy <= gpu_rsp_tag;
            rspStatusPhy <= gpu_rsp_status;
        end
        // 地址输出每拍寄存，避免复杂状态转移形成 RAM 地址寄存器的长 CE 路径。
        font_read_word_addr <= palettePhase ? paletteAddress : pixelAddress;

        if (!phyResetPipe[2]) begin
            reqMetaPhy     <= 1'b0;
            reqSyncPhy     <= 1'b0;
            reqSeenPhy     <= 1'b0;
            doneTogglePhy  <= 1'b0;
            gpuState       <= G_IDLE;
            gpu_job_busy   <= 1'b0;
            gpu_req_valid  <= 1'b0;
            gpu_req_tag    <= 16'd0;
            gpu_req_addr   <= 22'd0;
            gpu_req_length <= 8'd2;
            rowStart       <= 22'd0;
            currentAddr    <= 22'd0;
            rowWords       <= 10'd0;
            wordsLeft      <= 10'd0;
            rowsLeft       <= 9'd0;
            colorPhy       <= 16'd0;
            modePhy <= 2'd0;
            validPhy <= 1'b0;
            sourceBase <= 12'd0;
            foregroundPhy <= 16'd0;
            backgroundPhy <= 16'd0;
            errorPhy <= 8'd0;
            paletteIndex <= 4'd0;
            sourceRow <= 4'd0;
            sourceColumn <= 5'd0;
            sourceWord <= 16'd0;
            cachedAddress <= 12'd0;
            cacheValid <= 1'b0;
            sourceReturnData <= 1'b0;
            font_read_word_addr <= 12'd0;
            font_read_valid <= 1'b0;
            gpu_w_valid <= 1'b0;
            palettePhase <= 1'b0;
            paletteAddress <= 12'd0;
            pixelAddress <= 12'd0;
            sourceRowBase <= 12'd0;
            pixelData <= 16'd0;
            pixelMask <= 2'b00;
            xPhy           <= 16'd0;
            yPhy           <= 16'd0;
            widthPhy       <= 16'd0;
            heightPhy      <= 16'd0;
            xAvailable     <= 10'd0;
            yAvailable     <= 9'd0;
            widthNeedsClip <= 1'b0;
            heightNeedsClip <= 1'b0;
            remainingWords <= 10'd0;
            nextAddr       <= 22'd0;
            burstWords     <= 7'd1;
            beatsRemaining <= 7'd0;
            nextTagPhy     <= 16'd0;
            rspWritePhy    <= 1'b0;
            rspTagPhy      <= 16'd0;
            rspStatusPhy   <= 8'd0;
            rspErrorPhy    <= 1'b0;
            lengthLimitPhy <= 7'd1;
            boundaryLimitPhy <= 7'd1;
            gpuRspReadyReg   <= 1'b0;
            rspAcceptedPhy <= 1'b0;
        end else if (gpu_submit_error && gpu_job_busy) begin
            font_read_valid <= 1'b0;
            gpu_w_valid <= 1'b0;
            errorPhy <= 8'd2;
            gpu_req_valid <= 1'b0;
            gpuState <= G_FINISH;
        end else begin
            case (gpuState)
                G_IDLE: begin
                    gpu_req_valid <= 1'b0;
                    // requestToggle 翻转表示 CPU 提交了一条新命令。
                    if (reqSyncPhy != reqSeenPhy) begin
                        reqSeenPhy <= reqSyncPhy;
                        xPhy <= jobX;
                        yPhy <= jobY;
                        widthPhy <= jobMode == 2'd0 ? jobWidth :
                                    (jobMode == 2'd1 ? 16'd16 : 16'd8);
                        heightPhy <= jobMode == 2'd0 ? jobHeight : 16'd16;
                        colorPhy <= jobColor;
                        modePhy <= jobMode;
                        validPhy <= jobValid;
                        sourceBase <= jobSourceWord;
                        paletteAddress <= jobSourceWord;
                        palettePhase <= 1'b0;
                        foregroundPhy <= jobForeground;
                        backgroundPhy <= jobBackground;
                        errorPhy <= 8'd0;
                        sourceRow <= 4'd0;
                        sourceColumn <= 5'd0;
                        cacheValid <= 1'b0;
                        gpu_job_busy <= 1'b1;
                        gpuState <= G_CAPTURE;
                    end
                end

                G_CAPTURE: begin
                    sourceRowBase <= sourceBase + (modePhy == 2'd1 ? 12'd16 : 12'd0);
                    // 计算首像素字节地址，以及 X/Y 方向还能容纳多少像素。
                    rowStart    <= jobStartAddr;
                    currentAddr <= jobStartAddr;
                    xAvailable <= xPhy >= FRAME_WIDTH_U16 ? 10'd0 :
                                  FRAME_WIDTH_U16[9:0] - xPhy[9:0];
                    yAvailable <= yPhy >= FRAME_HEIGHT_U16 ? 9'd0 :
                                  FRAME_HEIGHT_U16[8:0] - yPhy[8:0];
                    gpuState <= G_COMPARE;
                end

                G_COMPARE: begin
                    // 比较结果先寄存一拍，缩短 80 MHz 组合路径。
                    widthNeedsClip <= widthPhy > {6'd0, xAvailable};
                    heightNeedsClip <= heightPhy > {7'd0, yAvailable};
                    gpuState <= G_CLIP;
                end

                G_CLIP: begin
                    // 得到实际绘制的每行像素数和总行数。
                    rowWords <= widthNeedsClip ? xAvailable : widthPhy[9:0];
                    rowsLeft <= heightNeedsClip ? yAvailable : heightPhy[8:0];
                    gpuState    <= G_VALIDATE;
                end

                G_VALIDATE: begin
                    if (!validPhy) begin
                        errorPhy <= 8'd1;
                        gpuState <= G_FINISH;
                    end else if (rowWords == 10'd0 || rowsLeft == 9'd0) begin
                        gpuState <= G_FINISH;
                    end else begin
                        wordsLeft <= rowWords;
                        if (modePhy == 2'd1) begin
                            paletteIndex <= 4'd0;
                            palettePhase <= 1'b1;
                            gpuState <= G_PAL_START;
                        end else gpuState <= G_PREP;
                    end
                end

                G_PAL_START: begin
                    font_read_valid <= 1'b1;
                    gpuState <= G_PAL_REQ;
                end
                G_PAL_REQ: if (font_read_ready) begin
                    font_read_valid <= 1'b0;
                    gpuState <= G_PAL_WAIT;
                end
                G_PAL_WAIT: if (font_read_data_valid) begin
                    palette[paletteIndex] <= font_read_data;
                    if (paletteIndex == 4'd15) begin
                        palettePhase <= 1'b0;
                        gpuState <= G_PREP;
                    end
                    else begin
                        paletteIndex <= paletteIndex + 4'd1;
                        paletteAddress <= paletteAddress + 12'd1;
                        gpuState <= G_PAL_START;
                    end
                end

                G_SRC_PREP: begin
                    pixelAddress <= sourceRowBase +
                        (modePhy == 2'd1 ? {9'd0, sourceColumn[4:2]} : 12'd0);
                    gpuState <= G_SRC_CHECK;
                end
                G_SRC_CHECK: begin
                    if (cacheHit) gpuState <= sourceReturnData ? G_PIXEL : G_FORM_REQ;
                    else begin
                        font_read_valid <= 1'b1;
                        gpuState <= G_SRC_REQ;
                    end
                end
                G_SRC_REQ: if (font_read_ready) begin
                    font_read_valid <= 1'b0;
                    gpuState <= G_SRC_WAIT;
                end
                G_SRC_WAIT: if (font_read_data_valid) begin
                    sourceWord <= font_read_data;
                    cachedAddress <= font_read_word_addr;
                    cacheValid <= 1'b1;
                    gpuState <= sourceReturnData ? G_PIXEL : G_FORM_REQ;
                end
                G_PIXEL: begin
                    gpu_w_valid <= 1'b1;
                    if (modePhy == 2'd1) begin
                        pixelData <= palette[paletteSelect];
                        pixelMask <= paletteSelect == 4'd0 ? 2'b11 : 2'b00;
                    end else begin
                        pixelData <= {asciiColor[15:6], asciiColor[10], asciiColor[4:0]};
                        pixelMask <= asciiColor[5] ? 2'b00 : 2'b11;
                    end
                    gpuState <= G_DATA;
                end

                G_PREP: begin
                    // 先分别寄存“剩余长度”和“到128字节边界”两个上限；下一
                    // 拍才做二选一，避免10位比较、减法和请求寄存器串成一拍。
                    lengthLimitPhy <= wordsLimitedByLength;
                    boundaryLimitPhy <= wordsTo128Boundary;
                    gpuState <= G_SPLIT;
                end

                G_SPLIT: begin
                    burstWords <= lengthLimitPhy > boundaryLimitPhy ?
                                  boundaryLimitPhy : lengthLimitPhy;
                    sourceReturnData <= 1'b0;
                    gpuState <= modePhy == 2'd0 ? G_FORM_REQ : G_SRC_PREP;
                end

                G_FORM_REQ: begin
                    gpu_req_addr <= currentAddr;
                    gpu_req_length <= {burstWords, 1'b0};
                    gpu_req_tag <= nextTagPhy;
                    gpu_req_valid <= 1'b1;
                    gpuState <= G_REQUEST;
                end

                G_REQUEST: begin
                    if (gpu_req_valid && gpu_req_ready) begin
                        remainingWords <= wordsLeft -
                                          {3'd0, burstWords};
                        nextAddr <= currentAddr +
                                    {14'd0, burstWords, 1'b0};
                        gpu_req_valid <= 1'b0;
                        beatsRemaining <= burstWords;
                        gpu_w_valid <= modePhy == 2'd0;
                        gpuState <= modePhy == 2'd0 ? G_DATA : G_PIXEL;
                    end
                end

                G_DATA: begin
                    if (gpu_w_ready) begin
                        if (modePhy != 2'd0) sourceColumn <= sourceColumn + 5'd1;
                        if (beatsRemaining == 7'd1) begin
                            gpu_w_valid <= 1'b0;
                            gpuState <= G_WAIT_SUBMIT;
                        end
                        else begin
                            beatsRemaining <= beatsRemaining - 7'd1;
                            if (modePhy != 2'd0) begin
                                gpu_w_valid <= 1'b0;
                                sourceReturnData <= 1'b1;
                                gpuState <= G_SRC_PREP;
                            end
                        end
                    end
                end

                G_WAIT_SUBMIT: begin
                    if (gpu_submit_done) gpuState <= G_WAIT_RSP;
                end

                G_WAIT_RSP: begin
                    // 先把跨模块响应收进本地寄存器；下一拍再更新地址/行计数，
                    // 避免 Dispatcher 输出直接控制 GPU 大量寄存器的 CE/D 输入。
                    if (rspAcceptedPhy) gpuState <= G_CHECK_RSP;
                end

                G_CHECK_RSP: begin
                    // 宽 tag 比较的结果再寄存一拍，不能直接扇出到地址、行计数
                    // 等一大片寄存器的时钟使能。
                    rspErrorPhy <= !rspWritePhy ||
                                   rspTagPhy != gpu_req_tag ||
                                   rspStatusPhy != 8'd0;
                    gpuState <= G_ADVANCE;
                end

                G_ADVANCE: begin
                        if (rspErrorPhy) begin
                            errorPhy <= 8'd3;
                            gpuState <= G_FINISH;
                        end else begin
                            nextTagPhy <= nextTagPhy + 16'd1;
                            if (remainingWords != 10'd0) begin
                                currentAddr <= nextAddr;
                                wordsLeft <= remainingWords;
                                gpuState <= G_PREP;
                            end else if (rowsLeft > 9'd1) begin
                                gpuState <= G_NEXT_ROW;
                            end else begin
                                gpuState <= G_FINISH;
                            end
                        end
                end

                // 宽剩余计数只决定进入该状态，不再同拍控制源行地址的 CE。
                G_NEXT_ROW: begin
                    rowStart <= rowStart + STRIDE_BYTES_U22;
                    currentAddr <= rowStart + STRIDE_BYTES_U22;
                    wordsLeft <= rowWords;
                    rowsLeft <= rowsLeft - 9'd1;
                    if (modePhy == 2'd1) sourceRowBase <= sourceRowBase + 12'd4;
                    else if (sourceRow[0]) sourceRowBase <= sourceRowBase + 12'd1;
                    sourceRow <= sourceRow + 4'd1;
                    sourceColumn <= 5'd0;
                    gpuState <= G_PREP;
                end

                G_FINISH: begin
                    gpu_w_valid <= 1'b0;
                    font_read_valid <= 1'b0;
                    doneTogglePhy <= ~doneTogglePhy;
                    gpu_job_busy <= 1'b0;
                    gpu_req_valid <= 1'b0;
                    gpuState <= G_IDLE;
                end

                default: begin
                    gpu_job_busy <= 1'b0;
                    gpuState <= G_IDLE;
                end
            endcase
        end
    end

endmodule

`default_nettype wire
