`ifndef GW1NR9_PSRAM_FRAME_FORMAT_VH
`define GW1NR9_PSRAM_FRAME_FORMAT_VH

// TX/RX 环内的“帧”是 FPGA BSRAM 中的内部格式，不会原样送到 PSRAM 引脚。
// 两个环各有 8 个固定槽位；只有写端 commit 后，读端才可以看到完整帧。
// 地址是目标 die 内的字节偏移（22 位，4 MiB），不是 CPU 的 MMIO 地址。
// 一个环形槽位固定占 128 个 18 bit 存储单元：低 16 bit 是数据，高 2 bit 在
// 写请求载荷中直接保存两个 PSRAM 字节掩码。一个 1024 x 18 bit BSRAM 正好
// 容纳 8 个槽位，不需要乘法器，地址就是 {slot[2:0], offset[6:0]}。
`define PSRAM_FRAME_WORDS          128
`define PSRAM_FRAME_OFFSET_BITS    7
`define PSRAM_FRAME_SLOTS          8
`define PSRAM_FRAME_SLOT_BITS      3
`define PSRAM_FRAME_DATA_OFFSET    7'd8
`define PSRAM_FRAME_MAX_BYTES      8'd128

// 请求描述符固定占槽内偏移 0..7 的八个 18 bit 存储单元，高 2 bit 置零：
// 偏移 0 的低 16 bit：[15:8]=0x51，[7:4]=版本 1，[1]=来源，[0]=写方向。
// 偏移 1 的低 16 bit：tag。
// 偏移 2 的低 16 bit：字节地址 [15:0]。
// 偏移 3 的低 16 bit：字节地址 [21:16]，其余 bit 为零。
// 偏移 4 的低 8 bit：有效字节数，合法范围 1..128。
// 偏移 5：flags；偏移 6..7：保留。
// 写载荷从偏移 8 开始，每个 18 bit 单元包含对齐的 16 bit 数据及掩码。
// 奇数字节地址还会触及前一个偶地址的 16 bit 数据位置，因此 128 个有效
// 字节最多占 65 个载荷单元。[17:16] 对应高/低字节掩码，1 表示不写。
// 读请求没有载荷，读数据只在 RX 完成帧中出现。
`define PSRAM_REQ_WORD_TYPE        7'd0
`define PSRAM_REQ_WORD_TAG         7'd1
`define PSRAM_REQ_WORD_ADDR_LO     7'd2
`define PSRAM_REQ_WORD_ADDR_HI     7'd3
`define PSRAM_REQ_WORD_LENGTH      7'd4
`define PSRAM_REQ_WORD_FLAGS       7'd5

// 完成描述符同样占槽内偏移 0..7 的八个 18 bit 存储单元：
// 偏移 0 的低 16 bit：[15:8]=0x52，[7:4]=版本 1，[1]=来源，[0]=写方向。
// 偏移 1：tag；偏移 2..3：原请求字节地址。
// 偏移 4：原请求的有效字节数；偏移 5：实际返回的有效字节数。
// 偏移 6：状态码；偏移 7：错误详情或保留。
// tag/source/write 原样随请求返回，分发器据此把回包交给 CPU 或 GPU。
// 写成功及错误完成只需头部；读成功时从偏移 8 起保存对齐的原始 16 bit 数据。
`define PSRAM_RSP_WORD_TYPE        7'd0
`define PSRAM_RSP_WORD_TAG         7'd1
`define PSRAM_RSP_WORD_ADDR_LO     7'd2
`define PSRAM_RSP_WORD_ADDR_HI     7'd3
`define PSRAM_RSP_WORD_REQ_LENGTH  7'd4
`define PSRAM_RSP_WORD_ACT_LENGTH  7'd5
`define PSRAM_RSP_WORD_STATUS      7'd6
`define PSRAM_RSP_WORD_DETAIL      7'd7

`define PSRAM_SOURCE_CPU           1'b0
`define PSRAM_SOURCE_GPU           1'b1

`define PSRAM_STATUS_OK            8'h00
`define PSRAM_STATUS_BAD_DESC      8'h01
`define PSRAM_STATUS_PHY_TIMEOUT   8'h02
`define PSRAM_STATUS_PHY_ERROR     8'h03
`define PSRAM_STATUS_ABORTED       8'h04

`endif
