`timescale 1ns / 1ps
`default_nettype none

`include "rv32/PSRAM/psramFrameFormat.vh"

// 固定帧长的 PSRAM 请求环。写侧只能填写 txWrSlot，完整 commit 后写指针才
// 前进；读侧只能观察 txRdSlot，事务执行完成后 pop。半帧永远不会出现在队头。
module psramTxRing (
    input  wire        clk,
    input  wire        reset_n,

    input  wire        reserve_valid,
    output wire        reserve_ready,
    input  wire        write_valid,
    input  wire [ 6:0] write_offset,
    input  wire [17:0] write_word,
    input  wire        commit,
    input  wire        abort,
    output reg         fill_active,

    output wire        frame_valid,
    input  wire        read_valid,
    input  wire [ 6:0] read_offset,
    output wire [17:0] read_word,
    output reg         read_word_valid,
    input  wire        pop,

    output reg  [ 3:0] level,
    output wire        full,
    output wire        empty,
    output wire        quiescent
);
    reg [2:0] txWrSlot;
    reg [2:0] txRdSlot;

    wire reserveFire = reserve_valid && reserve_ready;
    wire commitFire = commit && fill_active;
    wire abortFire = abort && fill_active;
    wire popFire = pop && frame_valid;

    assign full = level == 4'd8;
    assign empty = level == 4'd0;
    assign frame_valid = !empty;
    assign reserve_ready = !fill_active && !full;
    assign quiescent = empty && !fill_active;

    wire [9:0] ramWriteIndex = {txWrSlot, write_offset};
    wire [9:0] ramReadIndex = {txRdSlot, read_offset};
    wire [35:0] ramReadData;
    wire [13:0] ramWriteAddress = {ramWriteIndex, 2'b00, 2'b11};
    wire [13:0] ramReadAddress = {ramReadIndex, 4'b0000};

    // 高云专用 SDPX9B：18K BSRAM 的 1024 x 18 半双口模式。低 16 位保存
    // 数据，高 2 位保存每个 16 位 beat 的动态字节掩码。ADA[13:4] 和
    // ADB[13:4] 是 10 位字地址，ADA[1:0]=2'b11 使能两个 9 位分片写入。
    // 移植时换成目标器件的一写一读 1024 x 18 同步块 RAM；读口保持一拍延迟。
    SDPX9B txFrameRam (
        .DO(ramReadData), .DI({18'd0, write_word}),
        .BLKSELA(3'b000), .BLKSELB(3'b000),
        .ADA(ramWriteAddress), .ADB(ramReadAddress),
        .CLKA(clk), .CLKB(clk),
        .CEA(write_valid && fill_active),
        .CEB(read_valid && frame_valid), .OCE(1'b1),
        .RESETA(1'b0), .RESETB(!reset_n)
    );
    defparam txFrameRam.READ_MODE = 1'b0;
    defparam txFrameRam.BIT_WIDTH_0 = 18;
    defparam txFrameRam.BIT_WIDTH_1 = 18;
    defparam txFrameRam.BLK_SEL_0 = 3'b000;
    defparam txFrameRam.BLK_SEL_1 = 3'b000;
    defparam txFrameRam.RESET_MODE = "SYNC";

    assign read_word = ramReadData[17:0];

    always @(posedge clk) begin
        if (!reset_n) begin
            txWrSlot <= 3'd0;
            txRdSlot <= 3'd0;
            level <= 4'd0;
            fill_active <= 1'b0;
            read_word_valid <= 1'b0;
        end else begin
            read_word_valid <= read_valid && frame_valid;

            if (reserveFire)
                fill_active <= 1'b1;

            if (commitFire) begin
                fill_active <= 1'b0;
                txWrSlot <= txWrSlot + 3'd1;
            end else if (abortFire) begin
                // 未提交槽位直接留在原地，下一帧会覆盖它。
                fill_active <= 1'b0;
            end

            if (popFire)
                txRdSlot <= txRdSlot + 3'd1;

            case ({commitFire, popFire})
                2'b10: level <= level + 4'd1;
                2'b01: level <= level - 4'd1;
                default: level <= level;
            endcase
        end
    end
endmodule

`default_nettype wire
