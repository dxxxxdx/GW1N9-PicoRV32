`timescale 1ns / 1ps
`default_nettype none

// PicoRV32 native-memory bus address router.
//
// CPU address map (byte addresses):
//   0x0000_0000 - 0x0000_3fff : 16 KiB program memory window
//   0x0000_4000 - 0x0000_7fff : 16 KiB SRAM window
//   0x0100_0000 - 0x0100_ffff : 64 KiB MMIO window
//   0x0300_0000 - 0x0300_0fff : 4 KiB HDMI/PSRAM config window
//   0x0300_1000 - 0x0300_1fff : 4 KiB frame-swap controller window
//   0x0300_2000 - 0x0300_2fff : 4 KiB CPU PSRAM transaction window
//   0x0300_3000 - 0x0300_3fff : GPU asset control page
//   0x0300_4000 - 0x0300_5fff : 8 KiB GPU tile/ASCII data window
//   0x0300_f000 - 0x0300_ffff : 4 KiB rectangle-GPU window
//
// Downstream addresses are local byte offsets within the selected window.
// Every downstream port uses the same valid/ready transaction rule as the
// PicoRV32 native memory interface. A transaction completes on a rising edge
// where valid and ready are both high.
module busManager #(
    parameter [31:0] FLASH_BASE    = 32'h0000_0000,
    parameter [31:0] FLASH_MASK    = 32'hffff_c000,
    parameter [31:0] SRAM_BASE     = 32'h0000_4000,
    parameter [31:0] SRAM_MASK     = 32'hffff_c000,
    parameter [31:0] MMIO_BASE     = 32'h0100_0000,
    parameter [31:0] MMIO_MASK     = 32'hffff_0000,
    parameter [31:0] PSRAMCFG_BASE = 32'h0300_0000,
    parameter [31:0] PSRAMCFG_MASK = 32'hffff_f000,
    parameter [31:0] SWAPCFG_BASE  = 32'h0300_1000,
    parameter [31:0] SWAPCFG_MASK  = 32'hffff_f000,
    parameter [31:0] PSRAMTX_BASE  = 32'h0300_2000,
    parameter [31:0] PSRAMTX_MASK  = 32'hffff_f000,
    parameter [31:0] FONT_BASE     = 32'h0300_3000,
    parameter [31:0] FONT_MASK     = 32'hffff_f000,
    parameter [31:0] FONTDATA_BASE = 32'h0300_4000,
    parameter [31:0] FONTDATA_MASK = 32'hffff_e000,
    parameter [31:0] GPUCFG_BASE   = 32'h0300_f000,
    parameter [31:0] GPUCFG_MASK   = 32'hffff_f000,

    parameter [31:0] SPIFLASH_BASE = 32'h1000_0000,
    parameter [31:0] SPIFLASH_END = 32'h1880_0000,
    parameter [31:0] SPIFLASHCFG_BASE = 32'h0300_6000,

    // Unmapped reads return this value. With the default value, an unmapped
    // instruction fetch decodes as an illegal instruction and reaches trap
    // when CATCH_ILLINSN is enabled in PicoRV32.
    parameter [31:0] UNMAPPED_RDATA = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        reset_n,

    // PicoRV32 master side
    input  wire        mem_valid,
    input  wire        mem_instr,
    output reg         mem_ready,
    input  wire [31:0] mem_addr,
    input  wire [31:0] mem_wdata,
    input  wire [ 3:0] mem_wstrb,
    output reg  [31:0] mem_rdata,

    // Program-memory target. flash_addr is 0x0000 through 0x3fff.
    output wire        flash_valid,
    output wire        flash_instr,
    input  wire        flash_ready,
    output wire [31:0] flash_addr,
    output wire [31:0] flash_wdata,
    output wire [ 3:0] flash_wstrb,
    input  wire [31:0] flash_rdata,

    // SRAM target. sram_addr is 0x0000 through 0x3fff.
    output wire        sram_valid,
    output wire        sram_instr,
    input  wire        sram_ready,
    output wire [31:0] sram_addr,
    output wire [31:0] sram_wdata,
    output wire [ 3:0] sram_wstrb,
    input  wire [31:0] sram_rdata,

    // MMIO target. mmio_addr is 0x0000 through 0xffff.
    output wire        mmio_valid,
    output wire        mmio_instr,
    input  wire        mmio_ready,
    output wire [31:0] mmio_addr,
    output wire [31:0] mmio_wdata,
    output wire [ 3:0] mmio_wstrb,
    input  wire [31:0] mmio_rdata,

    // PSRAM config target. psramcfg_addr is 0x000 through 0xfff.
    output wire        psramcfg_valid,
    output wire        psramcfg_instr,
    input  wire        psramcfg_ready,
    output wire [31:0] psramcfg_addr,
    output wire [31:0] psramcfg_wdata,
    output wire [ 3:0] psramcfg_wstrb,
    input  wire [31:0] psramcfg_rdata,

    // Frame-swap controller target. Address is local to its 4 KiB page.
    output wire        swapcfg_valid,
    output wire        swapcfg_instr,
    input  wire        swapcfg_ready,
    output wire [31:0] swapcfg_addr,
    output wire [31:0] swapcfg_wdata,
    output wire [ 3:0] swapcfg_wstrb,
    input  wire [31:0] swapcfg_rdata,

    // CPU PSRAM transaction target. Address is local to its 4 KiB page.
    output wire        psramtx_valid,
    output wire        psramtx_instr,
    input  wire        psramtx_ready,
    output wire [31:0] psramtx_addr,
    output wire [31:0] psramtx_wdata,
    output wire [ 3:0] psramtx_wstrb,
    input  wire [31:0] psramtx_rdata,

    // GPU assets: local +0x0000 control, +0x1000..+0x2fff data.
    output wire        font_valid,
    output wire        font_instr,
    input  wire        font_ready,
    output wire [31:0] font_addr,
    output wire [31:0] font_wdata,
    output wire [ 3:0] font_wstrb,
    input  wire [31:0] font_rdata,

    // Rectangle GPU target. Address is local to the final 4 KiB page.
    output wire        gpucfg_valid,
    output wire        gpucfg_instr,
    input  wire        gpucfg_ready,
    output wire [31:0] gpucfg_addr,
    output wire [31:0] gpucfg_wdata,
    output wire [ 3:0] gpucfg_wstrb,
    input  wire [31:0] gpucfg_rdata,

    // External SPI Flash data space (including reserved capacity).
    output wire spiflash_valid,
    output wire spiflash_instr,
    input wire spiflash_ready,
    output wire [31:0] spiflash_addr, spiflash_wdata,
    output wire [3:0] spiflash_wstrb,
    input wire [31:0] spiflash_rdata,
    // External SPI Flash control MMIO.
    output wire spiflashcfg_valid,
    output wire spiflashcfg_instr,
    input wire spiflashcfg_ready,
    output wire [31:0] spiflashcfg_addr, spiflashcfg_wdata,
    output wire [3:0] spiflashcfg_wstrb,
    input wire [31:0] spiflashcfg_rdata,
    output wire spiflash_response_done,

    // High only while the CPU is requesting an address outside every window.
    // Such accesses are completed immediately using UNMAPPED_RDATA.
    output wire        unmapped_valid
);
    wire spiflash_select = mem_addr >= SPIFLASH_BASE && mem_addr < SPIFLASH_END;
    wire spiflashcfg_select = mem_addr[31:12] == SPIFLASHCFG_BASE[31:12];
    wire flash_select;
    wire sram_select;
    wire mmio_select;
    wire psramcfg_select;
    wire swapcfg_select;
    wire psramtx_select;
    wire font_select;
    wire gpucfg_select;

    assign flash_select = (mem_addr & FLASH_MASK) ==
                          (FLASH_BASE & FLASH_MASK);
    assign sram_select = (mem_addr & SRAM_MASK) ==
                         (SRAM_BASE & SRAM_MASK);
    assign mmio_select = (mem_addr & MMIO_MASK) ==
                         (MMIO_BASE & MMIO_MASK);
    assign psramcfg_select = (mem_addr & PSRAMCFG_MASK) ==
                             (PSRAMCFG_BASE & PSRAMCFG_MASK);
    assign swapcfg_select = (mem_addr & SWAPCFG_MASK) ==
                            (SWAPCFG_BASE & SWAPCFG_MASK);
    assign psramtx_select = (mem_addr & PSRAMTX_MASK) ==
                            (PSRAMTX_BASE & PSRAMTX_MASK);
    assign font_select = ((mem_addr & FONT_MASK) == (FONT_BASE & FONT_MASK)) ||
                         ((mem_addr & FONTDATA_MASK) == (FONTDATA_BASE & FONTDATA_MASK));
    assign gpucfg_select = (mem_addr & GPUCFG_MASK) ==
                           (GPUCFG_BASE & GPUCFG_MASK);

    // 下游完成后，响应先在路由器中寄存一拍。mem_ready 为高的这一拍禁止再次
    // 驱动下游，避免组合 ready 外设重复执行副作用。
    wire requestOpen = mem_valid && !mem_ready;
    assign spiflash_valid = requestOpen && spiflash_select;
    assign spiflash_instr = mem_instr;
    assign spiflash_addr = mem_addr - SPIFLASH_BASE;
    assign spiflash_wdata = mem_wdata;
    assign spiflash_wstrb = mem_wstrb;
    assign spiflashcfg_valid = requestOpen && spiflashcfg_select;
    assign spiflashcfg_instr = mem_instr;
    assign spiflashcfg_addr = mem_addr - SPIFLASHCFG_BASE;
    assign spiflashcfg_wdata = mem_wdata;
    assign spiflashcfg_wstrb = mem_wstrb;
    assign spiflash_response_done = mem_valid && mem_ready && spiflash_select;
    assign flash_valid = requestOpen && flash_select;
    assign sram_valid = requestOpen && sram_select;
    assign mmio_valid = requestOpen && mmio_select;
    assign psramcfg_valid = requestOpen && psramcfg_select;
    assign swapcfg_valid = requestOpen && swapcfg_select;
    assign psramtx_valid = requestOpen && psramtx_select;
    assign font_valid = requestOpen && font_select;
    assign gpucfg_valid = requestOpen && gpucfg_select;

    assign flash_instr = mem_instr;
    assign sram_instr = mem_instr;
    assign mmio_instr = mem_instr;
    assign psramcfg_instr = mem_instr;
    assign swapcfg_instr = mem_instr;
    assign psramtx_instr = mem_instr;
    assign font_instr = mem_instr;
    assign gpucfg_instr = mem_instr;

    assign flash_addr = mem_addr - FLASH_BASE;
    assign sram_addr = mem_addr - SRAM_BASE;
    assign mmio_addr = mem_addr - MMIO_BASE;
    assign psramcfg_addr = mem_addr - PSRAMCFG_BASE;
    assign swapcfg_addr = mem_addr - SWAPCFG_BASE;
    assign psramtx_addr = mem_addr - PSRAMTX_BASE;
    assign font_addr = mem_addr - FONT_BASE;
    assign gpucfg_addr = mem_addr - GPUCFG_BASE;

    assign flash_wdata = mem_wdata;
    assign sram_wdata = mem_wdata;
    assign mmio_wdata = mem_wdata;
    assign psramcfg_wdata = mem_wdata;
    assign swapcfg_wdata = mem_wdata;
    assign psramtx_wdata = mem_wdata;
    assign font_wdata = mem_wdata;
    assign gpucfg_wdata = mem_wdata;

    assign flash_wstrb = mem_wstrb;
    assign sram_wstrb = mem_wstrb;
    assign mmio_wstrb = mem_wstrb;
    assign psramcfg_wstrb = mem_wstrb;
    assign swapcfg_wstrb = mem_wstrb;
    assign psramtx_wstrb = mem_wstrb;
    assign font_wstrb = mem_wstrb;
    assign gpucfg_wstrb = mem_wstrb;

    assign unmapped_valid = requestOpen && !flash_select && !sram_select &&
                            !mmio_select && !psramcfg_select &&
                            !swapcfg_select && !psramtx_select &&
                            !font_select && !gpucfg_select && !spiflash_select && !spiflashcfg_select;

    wire downstreamReady = (spiflash_select && spiflash_ready) ||
                           (spiflashcfg_select && spiflashcfg_ready) ||
                           (flash_select && flash_ready) ||
                           (sram_select && sram_ready) ||
                           (mmio_select && mmio_ready) ||
                           (psramcfg_select && psramcfg_ready) ||
                           (swapcfg_select && swapcfg_ready) ||
                           (psramtx_select && psramtx_ready) ||
                           (font_select && font_ready) ||
                           (gpucfg_select && gpucfg_ready) ||
                           unmapped_valid;
    wire [31:0] downstreamRdata =
                    ({32{spiflash_select}} & spiflash_rdata) |
                    ({32{spiflashcfg_select}} & spiflashcfg_rdata) |
                    ({32{flash_select}} & flash_rdata) |
                    ({32{sram_select}} & sram_rdata) |
                    ({32{mmio_select}} & mmio_rdata) |
                    ({32{psramcfg_select}} & psramcfg_rdata) |
                    ({32{swapcfg_select}} & swapcfg_rdata) |
                    ({32{psramtx_select}} & psramtx_rdata) |
                    ({32{font_select}} & font_rdata) |
                    ({32{gpucfg_select}} & gpucfg_rdata) |
                    ({32{unmapped_valid}} & UNMAPPED_RDATA);

    // CPU 只看到本地寄存后的 ready/rdata，地址译码和八路回读 mux 不再落在
    // PicoRV32 的 mem_ready -> 解码/寄存器堆关键路径上。代价是每次访问多一拍。
    always @(posedge clk) begin
        if (!reset_n) begin
            mem_ready <= 1'b0;
            mem_rdata <= UNMAPPED_RDATA;
        end else if (mem_ready) begin
            mem_ready <= 1'b0;
        end else if (requestOpen && downstreamReady) begin
            mem_ready <= 1'b1;
            mem_rdata <= downstreamRdata;
        end
    end
endmodule

`default_nettype wire
