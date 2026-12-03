/* 8 KiB 素材内存：6 KiB 独立调色板图块 + 2 KiB ASCII 字模。 */
#ifndef GW1NR9_RV32_GPU_FONT_H
#define GW1NR9_RV32_GPU_FONT_H
#include <stdint.h>

#define GPU_FONT_BASE             0x03003000u
#define GPU_FONT_MAGIC_REG        (*(volatile uint32_t *)(GPU_FONT_BASE + 0x00u))
#define GPU_FONT_STATUS_REG       (*(volatile uint32_t *)(GPU_FONT_BASE + 0x04u))
#define GPU_FONT_BYTES_REG        (*(volatile uint32_t *)(GPU_FONT_BASE + 0x08u))
#define GPU_FONT_TILE_BYTES_REG   (*(volatile uint32_t *)(GPU_FONT_BASE + 0x0cu))
#define GPU_FONT_ASCII_BYTES_REG  (*(volatile uint32_t *)(GPU_FONT_BASE + 0x10u))
#define GPU_FONT_TILE_SIZE_REG    (*(volatile uint32_t *)(GPU_FONT_BASE + 0x14u))
#define GPU_FONT_DATA_BASE        0x03004000u
#define GPU_FONT_ASCII_BASE       0x03005800u
#define GPU_FONT_MAGIC_EXPECTED   0x464e5432u /* FNT2：旧 FNT1 地址布局不再适用 */
#define GPU_FONT_BYTES            8192u
#define GPU_FONT_TILE_BYTES       6144u
#define GPU_FONT_ASCII_BYTES      2048u
#define GPU_TILE_BYTES            160u
#define GPU_TILE_COUNT            38u
#define GPU_ASCII_BYTES           16u
#define GPU_ASCII_COUNT           128u
#define GPU_FONT_STATUS_READ_VALID (1u << 0)
#define GPU_FONT_STATUS_CPU_WRITE  (1u << 1) /* CPU 读写跨域操作忙 */

/* palette[0] 保留；像素编号 0 固定透明。其余颜色为 RGB565。
 * pixels 每行 8 字节，高半字节表示左侧像素，共 16 行。 */
typedef struct {
    uint16_t palette[16];
    uint8_t pixels[128];
} GPU_Tile;

/* 返回完整 CPU MMIO 地址；编号越界返回 0。 */
uint32_t GPU_TileAddress(uint32_t tileIndex);
uint32_t GPU_ASCIIAddress(uint32_t code);

/* byteOffset 相对于 GPU_FONT_DATA_BASE；32 位访问要求 4 字节对齐。
 * 失败返回 0，且不执行部分写入。CPU 请求优先于 GPU 素材读取。
 * 更新正在绘制的素材可能产生混合画面，需要一致性时先等 GPU 空闲。 */
int GPU_Font_Write32(uint32_t byteOffset, uint32_t value);
int GPU_Font_Read32(uint32_t byteOffset, uint32_t *value);
int GPU_Font_LoadWords(uint32_t byteOffset, const uint32_t *words,
                       uint32_t wordCount);
/* 支持任意字节偏移及长度；零长度允许 data 为 0。 */
int GPU_Font_LoadBytes(uint32_t byteOffset, const uint8_t *data,
                       uint32_t byteCount);
/* address 是完整 CPU MMIO 地址。图块需 4 字节对齐；字模需 16 字节对齐。 */
int GPU_Font_LoadTile(uint32_t address, const GPU_Tile *tile);
int GPU_Font_LoadASCII(uint32_t address, const uint8_t rows[16]);
#endif
