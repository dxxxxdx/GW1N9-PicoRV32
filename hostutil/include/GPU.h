/* GPU 三种模式共用逻辑 BACK 的事务环，像素输出为 RGB565。
 * 参数写入和 START 不能在主程序/中断或多个调用方之间交错。 */
#ifndef GW1NR9_RV32_GPU_H
#define GW1NR9_RV32_GPU_H
#include <stdint.h>

#define GPU_MMIO_BASE       0x0300f000u
#define GPU_MAGIC_REG       (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x00u))
#define GPU_STATUS_REG      (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x04u))
#define GPU_X_REG           (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x08u))
#define GPU_Y_REG           (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x0cu))
#define GPU_WIDTH_REG       (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x10u))
#define GPU_HEIGHT_REG      (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x14u))
#define GPU_COLOR_REG       (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x18u))
#define GPU_COMMAND_REG     (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x1cu))
#define GPU_FRAME_SIZE_REG  (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x20u))
#define GPU_MODE_REG        (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x24u))
#define GPU_SRC_ADDR_REG    (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x28u))
#define GPU_ASCII_FOREGROUND_REG (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x2cu))
#define GPU_ASCII_BACKGROUND_REG (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x30u))
#define GPU_ERROR_REG       (*(volatile uint32_t *)(GPU_MMIO_BASE + 0x34u))

#define GPU_MAGIC_EXPECTED        0x47505531u
#define GPU_STATUS_BUSY           (1u << 0)
#define GPU_STATUS_COUNT_SHIFT    16u
#define GPU_COMMAND_START         (1u << 0)
#define GPU_MODE_RECTANGLE        0u
#define GPU_MODE_TILE             1u
#define GPU_MODE_ASCII            2u
#define GPU_ERROR_NONE            0u
#define GPU_ERROR_PARAMETER       1u
#define GPU_ERROR_SUBMIT          2u
#define GPU_ERROR_RESPONSE        3u
#define GPU_RGXB_TRANSPARENT      0x0000u
#define GPU_RGXB_BLACK            0x0020u
#define GPU_RGXB_WHITE            0xffffu
#define GPU_RGXB_RED              0xf820u

/* R[15:11], G[10:6], X[5], B[4:0]；X=0 透明，X=1 绘制。 */
static inline uint16_t GPU_RGXB5515(uint32_t r5, uint32_t g5,
                                  uint32_t b5, uint32_t draw)
{
    return (uint16_t)(((r5 & 31u) << 11) | ((g5 & 31u) << 6) |
                      ((draw != 0u ? 1u : 0u) << 5) | (b5 & 31u));
}

int GPU_IsBusy(void);
uint32_t GPU_GetCompletionCount(void);
/* 完成计数包含失败作业；等待 idle 后用 GetError 检查结果。
 * START 清除错误，busy 时的所有 GPU 参数和 START 写入均应答并忽略。 */
uint32_t GPU_GetError(void);
void GPU_WaitIdle(void); /* 无超时，等待最后一笔实际 PSRAM 完成响应。 */

/* 坐标尺寸取低 16 位，硬件裁剪右/下边界。
 * Async：已提交返回 1；忙或源地址非法返回 0，不改参数。
 * Tile/ASCII 的阻塞版：等上一作业结束，提交并等待本次完成，成功返回 1。 */
int GPU_FillRectangleAsync(uint32_t x, uint32_t y, uint32_t width,
                           uint32_t height, uint16_t color);
void GPU_FillRectangle(uint32_t x, uint32_t y, uint32_t width,
                       uint32_t height, uint16_t color);
/* sourceAddress 指向 160 字节图块记录的完整 CPU MMIO 地址。
 * 每张固定 16x16；索引 0 透明，其他索引查询该记录前 32 字节的 RGB565 调色板。 */
int GPU_DrawTileAsync(uint32_t x, uint32_t y, uint32_t sourceAddress);
int GPU_DrawTile(uint32_t x, uint32_t y, uint32_t sourceAddress);
/* sourceAddress 指向 16 字节 ASCII 字模的完整 CPU MMIO 地址，固定 8x16。
 * foreground/background 都为 RGXB5515，分别控制字模 1/0 位的颜色与透明。 */
int GPU_DrawASCIIAsync(uint32_t x, uint32_t y, uint32_t sourceAddress,
                        uint16_t foreground, uint16_t background);
int GPU_DrawASCII(uint32_t x, uint32_t y, uint32_t sourceAddress,
                   uint16_t foreground, uint16_t background);
#endif
