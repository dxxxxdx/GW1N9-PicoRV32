#include "GPU_Font.h"

_Static_assert(sizeof(GPU_Tile) == GPU_TILE_BYTES, "GPU tile record layout");

uint32_t GPU_TileAddress(uint32_t tileIndex)
{
    return tileIndex < GPU_TILE_COUNT ?
        GPU_FONT_DATA_BASE + tileIndex * GPU_TILE_BYTES : 0u;
}

uint32_t GPU_ASCIIAddress(uint32_t code)
{
    return code < GPU_ASCII_COUNT ?
        GPU_FONT_ASCII_BASE + code * GPU_ASCII_BYTES : 0u;
}

int GPU_Font_Write32(uint32_t byteOffset, uint32_t value)
{
    if ((byteOffset & 3u) != 0u || byteOffset > GPU_FONT_BYTES - 4u)
        return 0;
    *(volatile uint32_t *)(uintptr_t)(GPU_FONT_DATA_BASE + byteOffset) = value;
    return 1;
}

int GPU_Font_Read32(uint32_t byteOffset, uint32_t *value)
{
    if (value == 0 || (byteOffset & 3u) != 0u ||
        byteOffset > GPU_FONT_BYTES - 4u)
        return 0;
    *value = *(volatile const uint32_t *)(uintptr_t)(GPU_FONT_DATA_BASE + byteOffset);
    return 1;
}

int GPU_Font_LoadWords(uint32_t byteOffset, const uint32_t *words,
                       uint32_t wordCount)
{
    uint32_t i;
    if ((byteOffset & 3u) != 0u || byteOffset > GPU_FONT_BYTES ||
        wordCount > (GPU_FONT_BYTES - byteOffset) / 4u ||
        (wordCount != 0u && words == 0))
        return 0;
    for (i = 0u; i < wordCount; ++i)
        *(volatile uint32_t *)(uintptr_t)(GPU_FONT_DATA_BASE + byteOffset + i * 4u) = words[i];
    return 1;
}

int GPU_Font_LoadBytes(uint32_t byteOffset, const uint8_t *data,
                       uint32_t byteCount)
{
    uint32_t i;
    if (byteOffset > GPU_FONT_BYTES ||
        byteCount > GPU_FONT_BYTES - byteOffset ||
        (byteCount != 0u && data == 0))
        return 0;
    for (i = 0u; i < byteCount; ++i)
        *(volatile uint8_t *)(uintptr_t)(GPU_FONT_DATA_BASE + byteOffset + i) = data[i];
    return 1;
}

/* 将字节打包为 CPU 小端 32 位写，避免未对齐访问及严格别名问题。 */
static void load_aligned(uint32_t address, const uint8_t *bytes, uint32_t length)
{
    uint32_t i;
    for (i = 0u; i < length; i += 4u) {
        uint32_t value = (uint32_t)bytes[i] |
                        ((uint32_t)bytes[i + 1u] << 8) |
                        ((uint32_t)bytes[i + 2u] << 16) |
                        ((uint32_t)bytes[i + 3u] << 24);
        *(volatile uint32_t *)(uintptr_t)(address + i) = value;
    }
}

int GPU_Font_LoadTile(uint32_t address, const GPU_Tile *tile)
{
    if (tile == 0 || (address & 3u) != 0u ||
        address < GPU_FONT_DATA_BASE ||
        address > GPU_FONT_ASCII_BASE - GPU_TILE_BYTES)
        return 0;
    load_aligned(address, (const uint8_t *)tile, GPU_TILE_BYTES);
    return 1;
}

int GPU_Font_LoadASCII(uint32_t address, const uint8_t rows[16])
{
    if (rows == 0 || (address & 15u) != 0u ||
        address < GPU_FONT_ASCII_BASE ||
        address > GPU_FONT_DATA_BASE + GPU_FONT_BYTES - GPU_ASCII_BYTES)
        return 0;
    load_aligned(address, rows, GPU_ASCII_BYTES);
    return 1;
}
