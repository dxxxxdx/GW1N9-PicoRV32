`ifndef GW1NR9_PSRAM_FRAME_FORMAT_VH
`define GW1NR9_PSRAM_FRAME_FORMAT_VH

// 一个环形槽位固定占 128 个 18 位存储字：低 16 位是数据，高 2 位在
// 写请求载荷中直接保存两个 PSRAM 字节掩码。一个 1024 x 18 BSRAM 正好
// 容纳 8 个槽位，不需要乘法器，地址就是 {slot[2:0], offset[6:0]}。
`define PSRAM_FRAME_WORDS          128
`define PSRAM_FRAME_OFFSET_BITS    7
`define PSRAM_FRAME_SLOTS          8
`define PSRAM_FRAME_SLOT_BITS      3
`define PSRAM_FRAME_DATA_OFFSET    7'd8
`define PSRAM_FRAME_MAX_BYTES      8'd128

// 请求描述符固定占 word 0..7。
// word 0: [15:8] 0x51, [7:4] version=1, [1] source, [0] write
// word 1: tag
// word 2: byte address[15:0]
// word 3: byte address[21:16]
// word 4: exact byte length，合法范围 1..128
// word 5..7: flags / reserved
`define PSRAM_REQ_WORD_TYPE        7'd0
`define PSRAM_REQ_WORD_TAG         7'd1
`define PSRAM_REQ_WORD_ADDR_LO     7'd2
`define PSRAM_REQ_WORD_ADDR_HI     7'd3
`define PSRAM_REQ_WORD_LENGTH      7'd4
`define PSRAM_REQ_WORD_FLAGS       7'd5

// 完成描述符同样固定占 word 0..7。
// word 0: [15:8] 0x52, [7:4] version=1, [1] source, [0] write
// word 1: tag
// word 2..3: 原请求地址
// word 4: 原请求长度
// word 5: 实际返回长度
// word 6: status
// word 7: error detail / reserved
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
