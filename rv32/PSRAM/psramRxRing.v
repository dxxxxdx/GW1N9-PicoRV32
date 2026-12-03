`timescale 1ns / 1ps
`default_nettype none

`include "rv32/PSRAM/psramFrameFormat.vh"

// PSRAM 完成环。事务引擎是唯一生产者，响应分发器是唯一消费者。事务开始前
// 必须先 reserve；状态、读数据全部写完后 commit，消费者才会看到这一帧。
// 先预留回包槽是必要的：PHY 的读数据一旦开始返回，不能被 RX 环反压。
module psramRxRing (
    input  wire        clk,
    input  wire        reset_n,

    input  wire        reserve_valid,
    output wire        reserve_ready,
    input  wire        write_valid,
    input  wire [ 6:0] write_offset,
    input  wire [17:0] write_word,
    input  wire        commit,
    input  wire        abort,
    output reg         reserve_active,

    output wire        frame_valid,
    input  wire        read_valid,
    input  wire [ 6:0] read_offset,
    output wire [17:0] read_word,
    output reg         read_word_valid,
    input  wire        pop,

    output reg  [ 3:0] level,
    output wire        full,
    output wire        empty
);
    reg [2:0] rxWrSlot;
    reg [2:0] rxRdSlot;

    wire reserveFire = reserve_valid && reserve_ready;
    wire commitFire = commit && reserve_active;
    wire abortFire = abort && reserve_active;
    wire popFire = pop && frame_valid;

    // 与 TX 环相同，level 不包含正在填写的槽位；满环时执行器必须等待。
    assign full = level == 4'd8;
    assign empty = level == 4'd0;
    assign frame_valid = !empty;
    assign reserve_ready = !reserve_active && !full;

    wire [9:0] ramWriteIndex = {rxWrSlot, write_offset};
    wire [9:0] ramReadIndex = {rxRdSlot, read_offset};
    wire [35:0] ramReadData;
    wire [13:0] ramWriteAddress = {ramWriteIndex, 2'b00, 2'b11};
    wire [13:0] ramReadAddress = {ramReadIndex, 4'b0000};

    // 高云专用 SDPX9B，配置为 1024 x 18 一写一读块 RAM。RX 目前只使用
    // 低 16 位，高两位保留；仍采用相同帧宽，便于以后给读数据附加字节有效位。
    // 移植时换成同步读、读延迟一拍的同容量双口块 RAM。
    SDPX9B rxFrameRam (
        .DO(ramReadData), .DI({18'd0, write_word}),
        .BLKSELA(3'b000), .BLKSELB(3'b000),
        .ADA(ramWriteAddress), .ADB(ramReadAddress),
        .CLKA(clk), .CLKB(clk),
        .CEA(write_valid && reserve_active),
        .CEB(read_valid && frame_valid), .OCE(1'b1),
        .RESETA(1'b0), .RESETB(!reset_n)
    );
    defparam rxFrameRam.READ_MODE = 1'b0;
    defparam rxFrameRam.BIT_WIDTH_0 = 18;
    defparam rxFrameRam.BIT_WIDTH_1 = 18;
    defparam rxFrameRam.BLK_SEL_0 = 3'b000;
    defparam rxFrameRam.BLK_SEL_1 = 3'b000;
    defparam rxFrameRam.RESET_MODE = "SYNC";

    assign read_word = ramReadData[17:0];

    // 同步读延迟一拍，读数据有效脉冲对应上一拍的读请求和槽内偏移。
    // 写完成或错误帧也必须由消费者 pop，否则 RX 槽位不会回收。
    always @(posedge clk) begin
        if (!reset_n) begin
            rxWrSlot <= 3'd0;
            rxRdSlot <= 3'd0;
            level <= 4'd0;
            reserve_active <= 1'b0;
            read_word_valid <= 1'b0;
        end else begin
            read_word_valid <= read_valid && frame_valid;

            if (reserveFire)
                reserve_active <= 1'b1;

            if (commitFire) begin
                reserve_active <= 1'b0;
                rxWrSlot <= rxWrSlot + 3'd1;
            end else if (abortFire) begin
                reserve_active <= 1'b0;
            end

            if (popFire)
                rxRdSlot <= rxRdSlot + 3'd1;

            case ({commitFire, popFire})
                2'b10: level <= level + 4'd1;
                2'b01: level <= level - 4'd1;
                default: level <= level;
            endcase
        end
    end
endmodule

`default_nettype wire
