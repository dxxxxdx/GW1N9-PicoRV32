/* 素材布局检查和拷贝封装。所有范围检查都在首次 MMIO 写之前完成，
 * 但一次装载由多次访问组成，不能与 GPU 读同一份素材并发地视作原子更新。 */
#include "GPU_Font.h"

/* 保证 C 结构体没有改变硬件约定的160字节记录布局。 */
_Static_assert(sizeof(GPU_Tile) == GPU_TILE_BYTES, "GPU tile record layout");

uint32_t GPU_TileAddress(uint32_t tileIndex)
{
    /* 编号接口只分配完整图块槽位，不把图块区最后64字节当成第39张图块。 */
    return tileIndex < GPU_TILE_COUNT ?
        GPU_FONT_DATA_BASE + tileIndex * GPU_TILE_BYTES : 0u;
}

uint32_t GPU_ASCIIAddress(uint32_t code)
{
    /* 每个字符固定16字节，128个码点正好占满2 KiB字模区。 */
    return code < GPU_ASCII_COUNT ?
        GPU_FONT_ASCII_BASE + code * GPU_ASCII_BYTES : 0u;
}

int GPU_Font_Write32(uint32_t byteOffset, uint32_t value)
{
    /* 使用相对偏移，先保证完整4字节落在窗口内，再转换为绝对 MMIO 地址。 */
    if ((byteOffset & 3u) != 0u || byteOffset > GPU_FONT_BYTES - 4u)
        return 0;
    *(volatile uint32_t *)(uintptr_t)(GPU_FONT_DATA_BASE + byteOffset) = value;
    return 1;
}

int GPU_Font_Read32(uint32_t byteOffset, uint32_t *value)
{
    /* 参数无效时既不读硬件，也不改输出；读取应答已包含跨域读完成。 */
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
    /* 用剩余容量除以4比较数量，避免先做 wordCount*4 导致整数溢出绕过检查。 */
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
    /* 先检查起点再比较剩余字节数；非零长度才要求源指针有效。 */
    if (byteOffset > GPU_FONT_BYTES ||
        byteCount > GPU_FONT_BYTES - byteOffset ||
        (byteCount != 0u && data == 0))
        return 0;
    for (i = 0u; i < byteCount; ++i)
        *(volatile uint8_t *)(uintptr_t)(GPU_FONT_DATA_BASE + byteOffset + i) = data[i];
    return 1;
}

/* 将源字节打包为 CPU 小端32位写，避免源未对齐访问及严格别名问题。
 * 仅由下面两种固定记录装载调用，address/length 已保证4字节对齐及完整记录长度。 */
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
    /* 这里接收绝对地址，与 LoadWords/LoadBytes 的相对偏移参数不同。 */
    if (tile == 0 || (address & 3u) != 0u ||
        address < GPU_FONT_DATA_BASE ||
        address > GPU_FONT_ASCII_BASE - GPU_TILE_BYTES)
        return 0;
    load_aligned(address, (const uint8_t *)tile, GPU_TILE_BYTES);
    return 1;
}

int GPU_Font_LoadASCII(uint32_t address, const uint8_t rows[16])
{
    /* 字模必须16字节对齐，且最后一个完整记录只能从0x03005ff0开始。 */
    if (rows == 0 || (address & 15u) != 0u ||
        address < GPU_FONT_ASCII_BASE ||
        address > GPU_FONT_DATA_BASE + GPU_FONT_BYTES - GPU_ASCII_BYTES)
        return 0;
    load_aligned(address, rows, GPU_ASCII_BYTES);
    return 1;
}
