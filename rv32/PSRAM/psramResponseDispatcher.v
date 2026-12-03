`timescale 1ns / 1ps
`default_nettype none

`include "rv32/PSRAM/psramFrameFormat.vh"

// RX 完成环的唯一消费者。CPU 的最多 4 字节读取自动收进 32 bit 邮箱；GPU
// 的读载荷保持流式输出。写完成和错误完成只有头部，不会长期占住 RX 槽位。
// 先读 8 字头取得 source/tag/write/status，再决定目的地；直到目的端以
// ready 接收完头部及读载荷，才 pop 当前 RX 槽，不能提前复用存储。
module psramResponseDispatcher (
    input  wire        clk,
    input  wire        reset_n,

    input  wire        rx_frame_valid,
    output wire        rx_read_valid,
    output wire [ 6:0] rx_read_offset,
    input  wire [17:0] rx_read_word,
    input  wire        rx_read_word_valid,
    output reg         rx_pop,

    output reg         cpu_rsp_valid,
    input  wire        cpu_rsp_ready,
    output reg         cpu_rsp_write,
    output reg  [15:0] cpu_rsp_tag,
    output reg  [ 7:0] cpu_rsp_status,
    output reg  [31:0] cpu_rsp_data,

    output reg         gpu_rsp_valid,
    input  wire        gpu_rsp_ready,
    output reg         gpu_rsp_write,
    output reg  [15:0] gpu_rsp_tag,
    output reg  [ 7:0] gpu_rsp_status,
    output reg  [ 7:0] gpu_rsp_length,
    output reg         gpu_r_valid,
    input  wire        gpu_r_ready,
    output reg  [15:0] gpu_r_data,
    output reg         gpu_r_last,

    output wire        busy
);
    localparam [3:0] D_IDLE          = 4'd0,
                     D_HDR_REQ       = 4'd1,
                     D_HDR_WAIT      = 4'd2,
                     D_ROUTE         = 4'd3,
                     D_CPU_DATA_REQ  = 4'd4,
                     D_CPU_DATA_WAIT = 4'd5,
                     D_CPU_OFFER     = 4'd6,
                     D_GPU_OFFER     = 4'd7,
                     D_GPU_DATA_REQ  = 4'd8,
                     D_GPU_DATA_WAIT = 4'd9,
                     D_GPU_DATA_SEND = 4'd10,
                     D_POP           = 4'd11;

    reg [3:0] state;
    reg [6:0] headerIndex;
    reg [15:0] rspType;
    reg [15:0] rspTag;
    reg [21:0] rspAddr;
    reg [ 7:0] rspReqLength;
    reg [ 7:0] rspActualLength;
    reg [ 7:0] rspStatus;
    reg        rspWrite;
    reg        rspSource;
    reg [ 6:0] payloadWords;
    reg [ 6:0] payloadIndex;
    reg [47:0] cpuRawData;

    assign busy = state != D_IDLE;
    assign rx_read_valid = state == D_HDR_REQ ||
                           state == D_CPU_DATA_REQ ||
                           state == D_GPU_DATA_REQ;
    assign rx_read_offset = state == D_HDR_REQ ? headerIndex :
                            (`PSRAM_FRAME_DATA_OFFSET + payloadIndex);

    // RX 载荷保留偶地址对齐的原始 16 bit 数据；奇地址请求的第一个有效
    // 字节位于第一组数据的高 8 bit，CPU 拼 32 bit 时丢掉前导低字节。
    wire [8:0] payloadSpan = {1'b0, rspActualLength} + rspAddr[0];
    wire [8:0] payloadWordCalc = (payloadSpan + 9'd1) >> 1;
    wire responseTypeValid = rspType[15:8] == 8'h52 &&
                             rspType[7:4] == 4'h1;

    always @(posedge clk) begin
        rx_pop <= 1'b0;

        if (!reset_n) begin
            state <= D_IDLE;
            headerIndex <= 7'd0;
            rspType <= 16'd0;
            rspTag <= 16'd0;
            rspAddr <= 22'd0;
            rspReqLength <= 8'd0;
            rspActualLength <= 8'd0;
            rspStatus <= `PSRAM_STATUS_OK;
            rspWrite <= 1'b0;
            rspSource <= 1'b0;
            payloadWords <= 7'd0;
            payloadIndex <= 7'd0;
            cpuRawData <= 48'd0;
            cpu_rsp_valid <= 1'b0;
            cpu_rsp_write <= 1'b0;
            cpu_rsp_tag <= 16'd0;
            cpu_rsp_status <= `PSRAM_STATUS_OK;
            cpu_rsp_data <= 32'd0;
            gpu_rsp_valid <= 1'b0;
            gpu_rsp_write <= 1'b0;
            gpu_rsp_tag <= 16'd0;
            gpu_rsp_status <= `PSRAM_STATUS_OK;
            gpu_rsp_length <= 8'd0;
            gpu_r_valid <= 1'b0;
            gpu_r_data <= 16'd0;
            gpu_r_last <= 1'b0;
        end else begin
            case (state)
                D_IDLE: begin
                    cpu_rsp_valid <= 1'b0;
                    gpu_rsp_valid <= 1'b0;
                    gpu_r_valid <= 1'b0;
                    if (rx_frame_valid) begin
                        headerIndex <= 7'd0;
                        state <= D_HDR_REQ;
                    end
                end

                // RX 环的块 RAM 同步读：REQ 发地址，WAIT 等下一拍 valid。
                D_HDR_REQ: state <= D_HDR_WAIT;

                D_HDR_WAIT: begin
                    if (rx_read_word_valid) begin
                        case (headerIndex)
                            `PSRAM_RSP_WORD_TYPE:       rspType <= rx_read_word[15:0];
                            `PSRAM_RSP_WORD_TAG:        rspTag <= rx_read_word[15:0];
                            `PSRAM_RSP_WORD_ADDR_LO:    rspAddr[15:0] <= rx_read_word[15:0];
                            `PSRAM_RSP_WORD_ADDR_HI:    rspAddr[21:16] <= rx_read_word[5:0];
                            `PSRAM_RSP_WORD_REQ_LENGTH: rspReqLength <= rx_read_word[7:0];
                            `PSRAM_RSP_WORD_ACT_LENGTH: rspActualLength <= rx_read_word[7:0];
                            `PSRAM_RSP_WORD_STATUS:     rspStatus <= rx_read_word[7:0];
                            default: begin end
                        endcase
                        if (headerIndex == 7'd7) begin
                            state <= D_ROUTE;
                        end else begin
                            headerIndex <= headerIndex + 7'd1;
                            state <= D_HDR_REQ;
                        end
                    end
                end

                D_ROUTE: begin
                    // CPU 先收齐最多三组对齐的 16 bit 数据，再一次性提供 32 bit
                    // response；GPU 则先接收完成头，再按 ready 流式取数据。
                    rspWrite <= rspType[0];
                    rspSource <= rspType[1];
                    payloadWords <= payloadWordCalc[6:0];
                    payloadIndex <= 7'd0;
                    cpuRawData <= 48'd0;
                    if (rspType[1] == `PSRAM_SOURCE_CPU) begin
                        cpu_rsp_write <= rspType[0];
                        cpu_rsp_tag <= rspTag;
                        cpu_rsp_status <= responseTypeValid ? rspStatus :
                                                          `PSRAM_STATUS_BAD_DESC;
                        if (!rspType[0] && rspStatus == `PSRAM_STATUS_OK &&
                            rspActualLength != 8'd0)
                            state <= D_CPU_DATA_REQ;
                        else begin
                            cpu_rsp_data <= 32'd0;
                            cpu_rsp_valid <= 1'b1;
                            state <= D_CPU_OFFER;
                        end
                    end else begin
                        gpu_rsp_write <= rspType[0];
                        gpu_rsp_tag <= rspTag;
                        gpu_rsp_status <= responseTypeValid ? rspStatus :
                                                          `PSRAM_STATUS_BAD_DESC;
                        gpu_rsp_length <= rspActualLength;
                        gpu_rsp_valid <= 1'b1;
                        state <= D_GPU_OFFER;
                    end
                end

                D_CPU_DATA_REQ: state <= D_CPU_DATA_WAIT;

                D_CPU_DATA_WAIT: begin
                    if (rx_read_word_valid) begin
                        case (payloadIndex)
                            7'd0: cpuRawData[15:0] <= rx_read_word[15:0];
                            7'd1: cpuRawData[31:16] <= rx_read_word[15:0];
                            7'd2: cpuRawData[47:32] <= rx_read_word[15:0];
                            default: begin end
                        endcase
                        if (payloadIndex == payloadWords - 7'd1 ||
                            payloadIndex == 7'd2) begin
                            // 最后一组 16 bit 数据本拍进入 cpuRawData，直接组合进结果，
                            // 避免再增加一个专门的收尾状态。
                            if (!rspAddr[0]) begin
                                cpu_rsp_data <= payloadIndex == 7'd0 ?
                                    {16'd0, rx_read_word[15:0]} :
                                    {rx_read_word[15:0], cpuRawData[15:0]};
                            end else begin
                                cpu_rsp_data <= payloadIndex == 7'd2 ?
                                    {rx_read_word[7:0], cpuRawData[31:16],
                                     cpuRawData[15:8]} :
                                    {8'd0, rx_read_word[15:0],
                                     cpuRawData[15:8]};
                            end
                            cpu_rsp_valid <= 1'b1;
                            state <= D_CPU_OFFER;
                        end else begin
                            payloadIndex <= payloadIndex + 7'd1;
                            state <= D_CPU_DATA_REQ;
                        end
                    end
                end

                D_CPU_OFFER: begin
                    // 进入 OFFER 状态前 valid 已经锁存为 1，这里只等待接收方。
                    if (cpu_rsp_ready) begin
                        cpu_rsp_valid <= 1'b0;
                        rx_pop <= 1'b1;
                        state <= D_POP;
                    end
                end

                D_GPU_OFFER: begin
                    // GPU 必须先确认这张完成帧的 tag/status/length，
                    // 随后的读载荷才开始输出。写完成和错误完成直接 pop。
                    if (gpu_rsp_ready) begin
                        gpu_rsp_valid <= 1'b0;
                        if (!gpu_rsp_write &&
                            gpu_rsp_status == `PSRAM_STATUS_OK &&
                            gpu_rsp_length != 8'd0) begin
                            payloadIndex <= 7'd0;
                            state <= D_GPU_DATA_REQ;
                        end else begin
                            rx_pop <= 1'b1;
                            state <= D_POP;
                        end
                    end
                end

                D_GPU_DATA_REQ: state <= D_GPU_DATA_WAIT;

                D_GPU_DATA_WAIT: begin
                    if (rx_read_word_valid) begin
                        gpu_r_data <= rx_read_word[15:0];
                        gpu_r_last <= payloadIndex == payloadWords - 7'd1;
                        gpu_r_valid <= 1'b1;
                        state <= D_GPU_DATA_SEND;
                    end
                end

                D_GPU_DATA_SEND: begin
                    // 下游不 ready 时保持同一个 gpu_r_data/last 和 valid，
                    // 不推进 RX 读地址；最后一组 16 bit 数据被接收后才能 pop。
                    if (gpu_r_ready) begin
                        gpu_r_valid <= 1'b0;
                        if (gpu_r_last) begin
                            gpu_r_last <= 1'b0;
                            rx_pop <= 1'b1;
                            state <= D_POP;
                        end else begin
                            payloadIndex <= payloadIndex + 7'd1;
                            state <= D_GPU_DATA_REQ;
                        end
                    end
                end

                // rx_pop 是寄存脉冲，等待 RX 环在下一拍推进队首以后再回 IDLE。
                D_POP: state <= D_IDLE;

                default: begin
                    rx_pop <= 1'b1;
                    state <= D_POP;
                end
            endcase
        end
    end

    wire unused = rspReqLength[0] ^ rspSource;
endmodule

`default_nettype wire
