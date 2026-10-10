`timescale 1ns / 1ps
`default_nettype none

`include "rv32/PSRAM/psramFrameFormat.vh"

// 请求环到物理 BACK 端口的事务执行器。一个逻辑帧最多描述 128 个有效
// 字节；地址可以是奇数，因此内部最多读取 65 个对齐 16 位载荷字。物理 PHY
// 每笔最多 64 字，并且不得跨 128 字节回绕边界，执行器会自动拆分。
module psramTransactionEngine #(
    parameter [15:0] WATCHDOG_CYCLES = 16'hffff
) (
    input  wire        clk,
    input  wire        reset_n,

    input  wire        tx_frame_valid,
    output wire        tx_read_valid,
    output wire [ 6:0] tx_read_offset,
    input  wire [17:0] tx_read_word,
    input  wire        tx_read_word_valid,
    output reg         tx_pop,

    output wire        rx_reserve_valid,
    input  wire        rx_reserve_ready,
    output reg         rx_write_valid,
    output reg  [ 6:0] rx_write_offset,
    output reg  [17:0] rx_write_word,
    output reg         rx_commit,
    output reg         rx_abort,

    output wire        back_cmd_valid,
    input  wire        back_cmd_ready,
    output wire        back_cmd_write,
    output wire [21:0] back_cmd_addr,
    output wire [ 6:0] back_cmd_words,
    output wire [15:0] back_w_data,
    output wire [ 1:0] back_w_mask,
    input  wire        back_w_take,
    input  wire [15:0] back_r_data,
    input  wire        back_r_valid,
    input  wire        back_r_last,
    input  wire        back_done,
    output reg         back_abort,

    output wire        busy,
    output wire        idle,
    output reg         timeout_sticky,
    input  wire        clear_errors
);
    localparam [3:0] E_IDLE       = 4'd0,
                     E_HDR_REQ    = 4'd1,
                     E_HDR_WAIT   = 4'd2,
                     E_VALIDATE   = 4'd3,
                     E_PREP       = 4'd4,
                     E_WRITE_FILL = 4'd5,
                     E_CMD        = 4'd6,
                     E_ACTIVE     = 4'd7,
                     E_RSP_HEADER = 4'd8,
                     E_RETIRE     = 4'd9;

    reg [3:0] state;
    reg [6:0] headerIndex;

    reg [15:0] reqType;
    reg [15:0] reqTag;
    reg [21:0] reqAddr;
    reg [ 7:0] reqLength;
    reg [15:0] reqFlags;
    reg        reqWrite;
    reg        reqSource;
    reg [ 7:0] responseStatus;
    reg [15:0] responseDetail;

    reg [21:0] currentAddr;
    reg [ 6:0] wordsRemaining;
    reg [ 6:0] frameWordIndex;
    reg [ 6:0] burstWords;
    reg [ 6:0] readBeatIndex;

    // 两项预取队列只吸收 BSRAM 的同步读取延迟；有效载荷始终留在 BSRAM。
    reg [17:0] prefetch0;
    reg [17:0] prefetch1;
    reg [17:0] prefetch2;
    reg [ 1:0] prefetchCount;
    reg [ 6:0] fetchIssued;
    reg        fetchPending;

    reg [15:0] watchdog;
    reg        watchdogTimedOut;
    reg [ 6:0] responseHeaderIndex;
    reg        burstIsLast;

    assign busy = state != E_IDLE;
    assign idle = state == E_IDLE;
    assign rx_reserve_valid = state == E_IDLE && tx_frame_valid;

    wire writeStreamState = reqWrite &&
                            (state == E_WRITE_FILL || state == E_CMD ||
                             state == E_ACTIVE);
    wire [2:0] occupiedPrefetch = {1'b0, prefetchCount} +
                                  {2'b00, fetchPending};
    wire fifoPop = state == E_ACTIVE && reqWrite && back_w_take &&
                   prefetchCount != 2'd0;
    wire payloadReadIssue = writeStreamState &&
                            fetchIssued < burstWords &&
                            occupiedPrefetch < 3'd3;

    assign tx_read_valid = state == E_HDR_REQ || payloadReadIssue;
    assign tx_read_offset = state == E_HDR_REQ ? headerIndex :
                            (`PSRAM_FRAME_DATA_OFFSET + frameWordIndex +
                             fetchIssued);

    assign back_cmd_valid = state == E_CMD;
    assign back_cmd_write = reqWrite;
    assign back_cmd_addr = currentAddr;
    assign back_cmd_words = burstWords;
    assign back_w_data = prefetch0[15:0];
    assign back_w_mask = prefetch0[17:16];

    wire fifoPush = writeStreamState && tx_read_word_valid;

    wire [6:0] wordsToBoundary =
        7'd64 - {1'b0, currentAddr[6:1]};
    wire [6:0] nextBurstWords =
        wordsRemaining > wordsToBoundary ?
        wordsToBoundary : wordsRemaining;

    wire descriptorValid = reqType[15:8] == 8'h51 &&
                           reqType[7:4] == 4'h1 &&
                           reqLength != 8'd0 &&
                           reqLength <= `PSRAM_FRAME_MAX_BYTES;
    wire [8:0] logicalSpanBytes = {1'b0, reqLength} + reqAddr[0];
    wire [8:0] logicalWordsWide = (logicalSpanBytes + 9'd1) >> 1;

    reg [15:0] responseHeaderWord;
    always @* begin
        case (responseHeaderIndex)
            `PSRAM_RSP_WORD_TYPE:
                responseHeaderWord = 16'h5210 |
                                     {14'd0, reqSource, reqWrite};
            `PSRAM_RSP_WORD_TAG:
                responseHeaderWord = reqTag;
            `PSRAM_RSP_WORD_ADDR_LO:
                responseHeaderWord = reqAddr[15:0];
            `PSRAM_RSP_WORD_ADDR_HI:
                responseHeaderWord = {10'd0, reqAddr[21:16]};
            `PSRAM_RSP_WORD_REQ_LENGTH:
                responseHeaderWord = {8'd0, reqLength};
            `PSRAM_RSP_WORD_ACT_LENGTH:
                responseHeaderWord = responseStatus == `PSRAM_STATUS_OK ?
                                     {8'd0, reqLength} : 16'd0;
            `PSRAM_RSP_WORD_STATUS:
                responseHeaderWord = {8'd0, responseStatus};
            default:
                responseHeaderWord = responseDetail;
        endcase
    end

    always @(posedge clk) begin
        tx_pop <= 1'b0;
        rx_write_valid <= 1'b0;
        rx_commit <= 1'b0;
        rx_abort <= 1'b0;
        back_abort <= 1'b0;

        if (!reset_n) begin
            state <= E_IDLE;
            headerIndex <= 7'd0;
            reqType <= 16'd0;
            reqTag <= 16'd0;
            reqAddr <= 22'd0;
            reqLength <= 8'd0;
            reqFlags <= 16'd0;
            reqWrite <= 1'b0;
            reqSource <= 1'b0;
            responseStatus <= `PSRAM_STATUS_OK;
            responseDetail <= 16'd0;
            currentAddr <= 22'd0;
            wordsRemaining <= 7'd0;
            frameWordIndex <= 7'd0;
            burstWords <= 7'd0;
            readBeatIndex <= 7'd0;
            prefetch0 <= 18'd0;
            prefetch1 <= 18'd0;
            prefetch2 <= 18'd0;
            prefetchCount <= 2'd0;
            fetchIssued <= 7'd0;
            fetchPending <= 1'b0;
            watchdog <= 16'd0;
            watchdogTimedOut <= 1'b0;
            responseHeaderIndex <= 7'd0;
            burstIsLast <= 1'b0;
            timeout_sticky <= 1'b0;
            rx_write_offset <= 7'd0;
            rx_write_word <= 18'd0;
        end else begin
            if (clear_errors)
                timeout_sticky <= 1'b0;

            // 写突发的 BSRAM 预取流水。每拍最多发一个同步读、接收一个字并
            // 由 PHY 取走一个字；同时 push/pop 时保持队列深度不变。
            if (state == E_PREP) begin
                prefetchCount <= 2'd0;
                fetchIssued <= 7'd0;
                fetchPending <= 1'b0;
            end else if (writeStreamState) begin
                case ({fifoPush, fifoPop})
                    2'b10: begin
                        if (prefetchCount == 2'd0)
                            prefetch0 <= tx_read_word;
                        else if (prefetchCount == 2'd1)
                            prefetch1 <= tx_read_word;
                        else
                            prefetch2 <= tx_read_word;
                        prefetchCount <= prefetchCount + 2'd1;
                    end
                    2'b01: begin
                        if (prefetchCount >= 2'd2)
                            prefetch0 <= prefetch1;
                        if (prefetchCount == 2'd3)
                            prefetch1 <= prefetch2;
                        prefetchCount <= prefetchCount - 2'd1;
                    end
                    2'b11: begin
                        if (prefetchCount == 2'd1) begin
                            prefetch0 <= tx_read_word;
                        end else if (prefetchCount == 2'd2) begin
                            prefetch0 <= prefetch1;
                            prefetch1 <= tx_read_word;
                        end else begin
                            prefetch0 <= prefetch1;
                            prefetch1 <= prefetch2;
                            prefetch2 <= tx_read_word;
                        end
                    end
                    default: begin end
                endcase

                case ({payloadReadIssue, fifoPush})
                    2'b10: fetchPending <= 1'b1;
                    2'b01: fetchPending <= 1'b0;
                    default: fetchPending <= fetchPending;
                endcase
                if (payloadReadIssue)
                    fetchIssued <= fetchIssued + 7'd1;
            end

            // 活动事务 watchdog 只在真正取得进展时清零。超时会生成带原 tag
            // 的错误完成帧，并请求下层清除卡住的 BACK 所有权。
            if (state != E_CMD && state != E_ACTIVE) begin
                watchdog <= 16'd0;
                watchdogTimedOut <= 1'b0;
            end else if ((back_cmd_valid && back_cmd_ready) ||
                         back_r_valid || back_done) begin
                watchdog <= 16'd0;
                watchdogTimedOut <= 1'b0;
            end else if (watchdog == WATCHDOG_CYCLES) begin
                watchdog <= 16'd0;
                timeout_sticky <= 1'b1;
                watchdogTimedOut <= 1'b1;
            end else begin
                watchdog <= watchdog + 16'd1;
            end

            case (state)
                E_IDLE: begin
                    responseStatus <= `PSRAM_STATUS_OK;
                    responseDetail <= 16'd0;
                    if (tx_frame_valid && rx_reserve_ready) begin
                        headerIndex <= 7'd0;
                        state <= E_HDR_REQ;
                    end
                end

                E_HDR_REQ: begin
                    state <= E_HDR_WAIT;
                end

                E_HDR_WAIT: begin
                    if (tx_read_word_valid) begin
                        case (headerIndex)
                            `PSRAM_REQ_WORD_TYPE:    reqType <= tx_read_word[15:0];
                            `PSRAM_REQ_WORD_TAG:     reqTag <= tx_read_word[15:0];
                            `PSRAM_REQ_WORD_ADDR_LO: reqAddr[15:0] <= tx_read_word[15:0];
                            `PSRAM_REQ_WORD_ADDR_HI: reqAddr[21:16] <= tx_read_word[5:0];
                            `PSRAM_REQ_WORD_LENGTH:  reqLength <= tx_read_word[7:0];
                            `PSRAM_REQ_WORD_FLAGS:   reqFlags <= tx_read_word[15:0];
                            default: begin end
                        endcase

                        if (headerIndex == 7'd7) begin
                            state <= E_VALIDATE;
                        end else begin
                            headerIndex <= headerIndex + 7'd1;
                            state <= E_HDR_REQ;
                        end
                    end
                end

                E_VALIDATE: begin
                    reqWrite <= reqType[0];
                    reqSource <= reqType[1];
                    frameWordIndex <= 7'd0;
                    currentAddr <= {reqAddr[21:1], 1'b0};
                    wordsRemaining <= logicalWordsWide[6:0];
                    if (!descriptorValid || logicalWordsWide > 9'd65) begin
                        responseStatus <= `PSRAM_STATUS_BAD_DESC;
                        responseDetail <= 16'h0001;
                        responseHeaderIndex <= 7'd0;
                        state <= E_RSP_HEADER;
                    end else begin
                        state <= E_PREP;
                    end
                end

                E_PREP: begin
                    burstWords <= nextBurstWords;
                    burstIsLast <= wordsRemaining <= wordsToBoundary;
                    readBeatIndex <= 7'd0;
                    if (reqWrite)
                        state <= E_WRITE_FILL;
                    else
                        state <= E_CMD;
                end

                E_WRITE_FILL: begin
                    // 两项已到手，或者这是只有一字的短突发，才允许物理命令
                    // 启动。命令发出后 BSRAM 仍继续流水预取剩余载荷。
                    if (prefetchCount >= 2'd2 ||
                        (fetchIssued == burstWords && !fetchPending &&
                         prefetchCount != 2'd0))
                        state <= E_CMD;
                end

                E_CMD: begin
                    if (watchdogTimedOut) begin
                        watchdogTimedOut <= 1'b0;
                        responseStatus <= `PSRAM_STATUS_PHY_TIMEOUT;
                        responseDetail <= 16'h0001;
                        responseHeaderIndex <= 7'd0;
                        back_abort <= 1'b1;
                        state <= E_RSP_HEADER;
                    end else if (back_cmd_valid && back_cmd_ready)
                        state <= E_ACTIVE;
                end

                E_ACTIVE: begin
                    if (!reqWrite && back_r_valid) begin
                        rx_write_valid <= 1'b1;
                        rx_write_offset <= `PSRAM_FRAME_DATA_OFFSET +
                                           frameWordIndex + readBeatIndex;
                        rx_write_word <= {2'b00, back_r_data};
                        readBeatIndex <= readBeatIndex + 7'd1;
                    end

                    if (watchdogTimedOut) begin
                        watchdogTimedOut <= 1'b0;
                        responseStatus <= `PSRAM_STATUS_PHY_TIMEOUT;
                        responseDetail <= 16'h0001;
                        responseHeaderIndex <= 7'd0;
                        back_abort <= 1'b1;
                        state <= E_RSP_HEADER;
                    end else if (back_done) begin
                        if (!burstIsLast) begin
                            wordsRemaining <= wordsRemaining - burstWords;
                            frameWordIndex <= frameWordIndex + burstWords;
                            currentAddr <= currentAddr +
                                           {14'd0, burstWords, 1'b0};
                            state <= E_PREP;
                        end else begin
                            responseStatus <= `PSRAM_STATUS_OK;
                            responseHeaderIndex <= 7'd0;
                            state <= E_RSP_HEADER;
                        end
                    end
                end

                E_RSP_HEADER: begin
                    rx_write_valid <= 1'b1;
                    rx_write_offset <= responseHeaderIndex;
                    rx_write_word <= {2'b00, responseHeaderWord};
                    if (responseHeaderIndex == 7'd7) begin
                        rx_commit <= 1'b1;
                        tx_pop <= 1'b1;
                        // commit/pop 是寄存脉冲；留一拍让两个环真正更新指针，
                        // 避免 E_IDLE 误把刚退休的队首再次当成新事务。
                        state <= E_RETIRE;
                    end else begin
                        responseHeaderIndex <= responseHeaderIndex + 7'd1;
                    end
                end

                E_RETIRE: state <= E_IDLE;

                default: begin
                    rx_abort <= 1'b1;
                    state <= E_IDLE;
                end
            endcase
        end
    end

    wire unused = reqFlags[0] ^ back_r_last;
endmodule

`default_nettype wire
