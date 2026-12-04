/* 参数暂存与 START 是多次 MMIO 写，没有软件锁；调用者须串行提交完整作业。
 * Async 只检查提交前状态，阻塞版再等待实际完成，并按各自接口约定报告错误。 */
#include "GPU.h"
#include "GPU_Font.h"

/* 状态读取不清除完成计数或错误；只有下一次 START 会清除上次错误。 */
int GPU_IsBusy(void) { return (GPU_STATUS_REG & GPU_STATUS_BUSY) != 0u; }
uint32_t GPU_GetCompletionCount(void) { return GPU_STATUS_REG >> GPU_STATUS_COUNT_SHIFT; }
uint32_t GPU_GetError(void) { return GPU_ERROR_REG; }
void GPU_WaitIdle(void) { while (GPU_IsBusy()) {} }

int GPU_FillRectangleAsync(uint32_t x, uint32_t y, uint32_t width,
                           uint32_t height, uint16_t color)
{
    if (GPU_IsBusy()) return 0;
    /* 先写模式及全部参数，最后写 START，硬件在该时刻一次性拍下作业快照。 */
    GPU_MODE_REG = GPU_MODE_RECTANGLE;
    GPU_X_REG = x;
    GPU_Y_REG = y;
    GPU_WIDTH_REG = width;
    GPU_HEIGHT_REG = height;
    GPU_COLOR_REG = color;
    GPU_COMMAND_REG = GPU_COMMAND_START;
    return 1;
}

void GPU_FillRectangle(uint32_t x, uint32_t y, uint32_t width,
                       uint32_t height, uint16_t color)
{
    /* 与 Async 不同，阻塞版先等上一作业，且不能把本次提交当作已经画完。 */
    GPU_WaitIdle();
    (void)GPU_FillRectangleAsync(x, y, width, height, color);
    GPU_WaitIdle();
}

int GPU_DrawTileAsync(uint32_t x, uint32_t y, uint32_t sourceAddress)
{
    /* 用完整地址及整条记录长度检查边界，避免越界源地址被低位截断成镜像。 */
    if ((sourceAddress & 3u) != 0u || sourceAddress < GPU_FONT_DATA_BASE ||
        sourceAddress > GPU_FONT_ASCII_BASE - GPU_TILE_BYTES || GPU_IsBusy())
        return 0;
    GPU_MODE_REG = GPU_MODE_TILE;
    GPU_X_REG = x;
    GPU_Y_REG = y;
    GPU_SRC_ADDR_REG = sourceAddress;
    GPU_COMMAND_REG = GPU_COMMAND_START;
    return 1;
}

int GPU_DrawTile(uint32_t x, uint32_t y, uint32_t sourceAddress)
{
    /* 最终成功必须同时满足“参数能提交”和“PSRAM 完成无错误”。 */
    GPU_WaitIdle();
    if (!GPU_DrawTileAsync(x, y, sourceAddress)) return 0;
    GPU_WaitIdle();
    return GPU_GetError() == GPU_ERROR_NONE;
}

int GPU_DrawASCIIAsync(uint32_t x, uint32_t y, uint32_t sourceAddress,
                        uint16_t foreground, uint16_t background)
{
    /* 字模固定16字节，要求完整记录处于 ASCII 区；前景/背景在 START 时锁存。 */
    if ((sourceAddress & 15u) != 0u || sourceAddress < GPU_FONT_ASCII_BASE ||
        sourceAddress > GPU_FONT_DATA_BASE + GPU_FONT_BYTES - GPU_ASCII_BYTES ||
        GPU_IsBusy())
        return 0;
    GPU_MODE_REG = GPU_MODE_ASCII;
    GPU_X_REG = x;
    GPU_Y_REG = y;
    GPU_SRC_ADDR_REG = sourceAddress;
    GPU_ASCII_FOREGROUND_REG = foreground;
    GPU_ASCII_BACKGROUND_REG = background;
    GPU_COMMAND_REG = GPU_COMMAND_START;
    return 1;
}

int GPU_DrawASCII(uint32_t x, uint32_t y, uint32_t sourceAddress,
                   uint16_t foreground, uint16_t background)
{
    /* 等待函数本身不返回错误码，所以完成后显式检查 ERROR。 */
    GPU_WaitIdle();
    if (!GPU_DrawASCIIAsync(x, y, sourceAddress, foreground, background)) return 0;
    GPU_WaitIdle();
    return GPU_GetError() == GPU_ERROR_NONE;
}
