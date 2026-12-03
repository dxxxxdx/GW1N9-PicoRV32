#define _GNU_SOURCE
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include "GPU.h"
#include "GPU_Font.h"

/* Host test: a fixed MMIO mapping checks C-side address validation, packing,
 * mode selection and the no-side-effects contract. Hardware handshakes and
 * execution are covered by tb_gpuAssets rather than emulated here. */
int main(void)
{
    void *mapping = mmap((void *)(uintptr_t)GPU_FONT_BASE, 0xd000,
        PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
    if (mapping == MAP_FAILED) { perror("GPU MMIO test mapping"); return 1; }
    assert(sizeof(GPU_Tile) == 160);
    assert(GPU_TileAddress(0) == 0x03004000);
    assert(GPU_TileAddress(37) == 0x03005720);
    assert(GPU_TileAddress(38) == 0);
    assert(GPU_ASCIIAddress(127) == 0x03005ff0);
    assert(GPU_ASCIIAddress(128) == 0);
    assert(GPU_RGXB5515(31,0,0,1) == 0xf820);
    assert(GPU_RGXB5515(31,31,31,1) == 0xffff);
    assert(GPU_RGXB5515(0,0,0,1) == 0x0020);
    assert(GPU_RGXB5515(0,0,31,0) == 0x001f);
    uint32_t words[2] = {0x12345678,0xabcdef01}, value;
    assert(GPU_Font_LoadWords(8192-8,words,2));
    assert(GPU_Font_Read32(8192-4,&value) && value == words[1]);
    assert(!GPU_Font_LoadWords(UINT32_MAX-3,words,2));
    assert(!GPU_Font_LoadWords(8192-4,words,2));
    assert(!GPU_Font_LoadWords(0,0,1));
    assert(GPU_Font_LoadWords(8192,0,0));
    assert(!GPU_Font_Write32(8192,0));
    assert(!GPU_Font_Write32(1,0));
    assert(!GPU_Font_Read32(0,0));
    GPU_Tile tile;
    for(unsigned i=0;i<16;++i) tile.palette[i]=(uint16_t)(i*0x101);
    for(unsigned i=0;i<128;++i) tile.pixels[i]=(uint8_t)i;
    assert(GPU_Font_LoadTile(GPU_TileAddress(37),&tile));
    assert(memcmp((void *)(uintptr_t)GPU_TileAddress(37),&tile,160)==0);
    assert(!GPU_Font_LoadTile(0x03005764,&tile));
    assert(!GPU_Font_LoadTile(0x83004000,&tile));
    assert(!GPU_Font_LoadTile(0x03004002,&tile));
    uint8_t glyph[16];
    memset(glyph,0xa5,sizeof(glyph));
    assert(GPU_Font_LoadASCII(GPU_ASCIIAddress(127),glyph));
    assert(memcmp((void *)(uintptr_t)GPU_ASCIIAddress(127),glyph,16)==0);
    assert(!GPU_Font_LoadASCII(0x03005ff4,glyph));
    assert(!GPU_Font_LoadBytes(UINT32_MAX,glyph,16));
    assert(!GPU_Font_LoadBytes(8190,glyph,3));
    assert(GPU_Font_LoadBytes(8191,glyph,1));
    assert(GPU_DrawTileAsync(60,3,GPU_TileAddress(1)));
    assert(GPU_MODE_REG == GPU_MODE_TILE && GPU_SRC_ADDR_REG == GPU_TileAddress(1));
    assert(GPU_X_REG == 60 && GPU_Y_REG == 3 && GPU_COMMAND_REG == 1);
    assert(GPU_DrawASCIIAsync(5,9,GPU_ASCIIAddress(65),GPU_RGXB_RED,GPU_RGXB_BLACK));
    assert(GPU_MODE_REG == GPU_MODE_ASCII && GPU_SRC_ADDR_REG == GPU_ASCIIAddress(65));
    assert(GPU_ASCII_FOREGROUND_REG == 0xf820 && GPU_ASCII_BACKGROUND_REG == 0x0020);
    assert(GPU_FillRectangleAsync(1,2,3,4,0x07e0));
    assert(GPU_MODE_REG == GPU_MODE_RECTANGLE && GPU_COLOR_REG == 0x07e0);
    uint32_t priorMode = GPU_MODE_REG, priorX = GPU_X_REG;
    GPU_COMMAND_REG = 0xdead;
    assert(!GPU_DrawTileAsync(10,10,0xfffffff0));
    assert(!GPU_DrawASCIIAsync(10,10,0x03004000,0,0));
    assert(GPU_COMMAND_REG == 0xdead && GPU_MODE_REG == priorMode && GPU_X_REG == priorX);
    GPU_STATUS_REG = GPU_STATUS_BUSY;
    assert(!GPU_DrawTileAsync(10,10,GPU_TileAddress(0)));
    assert(!GPU_DrawASCIIAsync(10,10,GPU_ASCIIAddress(0),0,0));
    assert(!GPU_FillRectangleAsync(10,10,1,1,0));
    assert(GPU_COMMAND_REG == 0xdead && GPU_X_REG == priorX);
    GPU_STATUS_REG = 0;
    assert(munmap(mapping,0xd000)==0);
    puts("PASS: GPU C library MMIO, source bounds, per-tile records and RGXB5515");
    return 0;
}
