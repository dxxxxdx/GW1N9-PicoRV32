#include "GPU.h"
#include "GPU_Font.h"

int GPU_IsBusy(void) { return (GPU_STATUS_REG & GPU_STATUS_BUSY) != 0u; }
uint32_t GPU_GetCompletionCount(void) { return GPU_STATUS_REG >> GPU_STATUS_COUNT_SHIFT; }
uint32_t GPU_GetError(void) { return GPU_ERROR_REG; }
void GPU_WaitIdle(void) { while (GPU_IsBusy()) {} }

int GPU_FillRectangleAsync(uint32_t x, uint32_t y, uint32_t width,
                           uint32_t height, uint16_t color)
{
    if (GPU_IsBusy()) return 0;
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
    GPU_WaitIdle();
    (void)GPU_FillRectangleAsync(x, y, width, height, color);
    GPU_WaitIdle();
}

int GPU_DrawTileAsync(uint32_t x, uint32_t y, uint32_t sourceAddress)
{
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
    GPU_WaitIdle();
    if (!GPU_DrawTileAsync(x, y, sourceAddress)) return 0;
    GPU_WaitIdle();
    return GPU_GetError() == GPU_ERROR_NONE;
}

int GPU_DrawASCIIAsync(uint32_t x, uint32_t y, uint32_t sourceAddress,
                        uint16_t foreground, uint16_t background)
{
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
    GPU_WaitIdle();
    if (!GPU_DrawASCIIAsync(x, y, sourceAddress, foreground, background)) return 0;
    GPU_WaitIdle();
    return GPU_GetError() == GPU_ERROR_NONE;
}
