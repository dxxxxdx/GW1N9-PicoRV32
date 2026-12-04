#include "HDMI_PSRAM.h"
#include "SwapController.h"
#include "GPU.h"
#include "GPU_Font.h"
#include "UART.h"
#include "IRQ.h"
#include "FlashSelfTest.h"
#include "FirmwareLog.h"

#define SWAP_TIMEOUT       1000000u
#define COLOR_BACKGROUND    0x001fu /* RGB565 蓝色 */
#define ORBIT_PHASES            256u
#define COLOR_PHASES            192u
#define GROUP_WIDTH              24u /* BOB 三个 8 像素字符 */
#define GROUP_HEIGHT             34u /* 蘑菇 16 + 间隔 2 + 字模 16 */
#define LABEL_Y                  18u
#define MUSHROOM_SLOT             0u
#define CAP_COLOR_INDEX           2u

/* 像素索引：0 透明，1 白色，2 蘑菇帽颜色，3 黑色眼睛。
 * 动画只更新素材 BSRAM 中 palette[2]，这份像素数据只装载一次。 */
static const uint8_t mushroomPixels[128] = {
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x02, 0x22, 0x22, 0x20, 0x00, 0x00,
    0x00, 0x02, 0x22, 0x22, 0x22, 0x22, 0x20, 0x00,
    0x00, 0x22, 0x21, 0x12, 0x21, 0x12, 0x22, 0x00,
    0x02, 0x22, 0x21, 0x12, 0x21, 0x12, 0x22, 0x20,
    0x02, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x20,
    0x22, 0x21, 0x12, 0x22, 0x22, 0x21, 0x12, 0x22,
    0x22, 0x21, 0x12, 0x22, 0x22, 0x21, 0x12, 0x22,
    0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22,
    0x02, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x20,
    0x00, 0x00, 0x11, 0x11, 0x11, 0x11, 0x00, 0x00,
    0x00, 0x00, 0x11, 0x31, 0x13, 0x11, 0x00, 0x00,
    0x00, 0x00, 0x11, 0x31, 0x13, 0x11, 0x00, 0x00,
    0x00, 0x00, 0x11, 0x11, 0x11, 0x11, 0x00, 0x00,
    0x00, 0x00, 0x01, 0x11, 0x11, 0x10, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
};

static const uint8_t letterB[16] = {
    0, 0, 0x7c, 0x42, 0x42, 0x7c, 0x42, 0x42,
    0x42, 0x7c, 0, 0, 0, 0, 0, 0
};
static const uint8_t letterO[16] = {
    0, 0, 0x3c, 0x42, 0x42, 0x42, 0x42, 0x42,
    0x42, 0x3c, 0, 0, 0, 0, 0, 0
};

/* 半径 140 像素的四分之一圆，256 步一圈，无浮点或运行时三角函数。 */
static const int16_t orbitQuarter[65] = {
    0, 3, 7, 10, 14, 17, 21, 24, 27, 31, 34, 37, 41,
    44, 47, 50, 54, 57, 60, 63, 66, 69, 72, 75, 78, 81,
    83, 86, 89, 91, 94, 97, 99, 101, 104, 106, 108, 110, 112,
    114, 116, 118, 120, 122, 123, 125, 127, 128, 129, 131, 132, 133,
    134, 135, 136, 137, 137, 138, 138, 139, 139, 140, 140, 140, 140,
};

/* FRONT/BACK 每次只交换映射，各物理 die 分别记住自己的上一幅画面。 */
static uint32_t oldX[2];
static uint32_t oldY[2];
static uint32_t oldValid[2];

static void halt_demo(const char *reason)
{
    FIRMWARE_LOG(
        UART_CStr(reason);
        UART_CStr(" GPU ERROR=0x");
        UART_Hex32(GPU_GetError());
        UART_CStr("\r\n")
    );
    for (;;) {}
}

static int load_assets(void)
{
    GPU_Tile mushroom;
    uint32_t i;
    for (i = 0; i < 16; ++i) mushroom.palette[i] = 0;
    mushroom.palette[1] = 0xffff;
    mushroom.palette[2] = 0xf800;
    mushroom.palette[3] = 0x0000;
    for (i = 0; i < sizeof(mushroom.pixels); ++i)
        mushroom.pixels[i] = mushroomPixels[i];
    return GPU_Font_LoadTile(GPU_TileAddress(MUSHROOM_SLOT), &mushroom) &&
           GPU_Font_LoadASCII(GPU_ASCIIAddress('B'), letterB) &&
           GPU_Font_LoadASCII(GPU_ASCIIAddress('O'), letterO);
}

static void orbit_position(uint32_t phase, uint32_t *x, uint32_t *y)
{
    uint32_t step = phase & 63u;
    uint32_t quadrant = (phase >> 6) & 3u;
    int32_t sine = orbitQuarter[step];
    int32_t cosine = orbitQuarter[64u - step];
    int32_t dx, dy;
    if (quadrant == 0u) { dx = cosine; dy = sine; }
    else if (quadrant == 1u) { dx = -sine; dy = cosine; }
    else if (quadrant == 2u) { dx = -cosine; dy = -sine; }
    else { dx = sine; dy = -cosine; }
    *x = (uint32_t)((int32_t)(HDMI_WIDTH / 2u - GROUP_WIDTH / 2u) + dx);
    *y = (uint32_t)((int32_t)(HDMI_HEIGHT / 2u - GROUP_HEIGHT / 2u) + dy);
}

/* 以 5 bit 通道走红、黄、绿、青、蓝、紫，再回到红色。 */
static uint16_t cap_color(uint32_t phase)
{
    uint32_t ramp = phase & 31u;
    uint32_t r, g, b;
    switch (phase >> 5) {
        case 0: r = 31; g = ramp; b = 0; break;
        case 1: r = 31 - ramp; g = 31; b = 0; break;
        case 2: r = 0; g = 31; b = ramp; break;
        case 3: r = 0; g = 31 - ramp; b = 31; break;
        case 4: r = ramp; g = 0; b = 31; break;
        default: r = 31; g = 0; b = 31 - ramp; break;
    }
    return (uint16_t)((r << 11) | (((g << 1) | (g >> 4)) << 5) | b);
}

static int update_mushroom_palette(uint32_t phase)
{
    uint32_t pair;
    uint32_t offset = GPU_TileAddress(MUSHROOM_SLOT) - GPU_FONT_DATA_BASE +
                      CAP_COLOR_INDEX * 2u;
    GPU_WaitIdle();
    /* CPU 实际读取素材的调色板，再修改低半字 palette[2]。
     * 同一 32 位字的高半字 palette[3] 是眼睛颜色，必须保留。 */
    if (!GPU_Font_Read32(offset, &pair)) return 0;
    return GPU_Font_Write32(offset, (pair & 0xffff0000u) | cap_color(phase));
}

static int draw_bob(uint32_t die, uint32_t x, uint32_t y)
{
    static const char name[3] = {'B', 'O', 'B'};
    uint32_t i;
    if (!GPU_DrawTile(x + 4u, y, GPU_TileAddress(MUSHROOM_SLOT))) return 0;
    for (i = 0; i < 3; ++i)
        if (!GPU_DrawASCII(x + i * 8u, y + LABEL_Y, GPU_ASCIIAddress(name[i]),
                           GPU_RGXB_WHITE, GPU_RGXB_TRANSPARENT))
            return 0;
    oldX[die] = x;
    oldY[die] = y;
    oldValid[die] = 1;
    return 1;
}

static int draw_frame(uint32_t phase, uint32_t colorPhase)
{
    uint32_t die = SwapController_GetBackDie();
    uint32_t x, y;
    if (oldValid[die]) {
        GPU_FillRectangle(oldX[die], oldY[die], GROUP_WIDTH, GROUP_HEIGHT,
                           COLOR_BACKGROUND);
        if (GPU_GetError() != GPU_ERROR_NONE) return 0;
    }
    if (!update_mushroom_palette(colorPhase)) return 0;
    orbit_position(phase, &x, &y);
    return draw_bob(die, x, y);
}

int main(void)
{
    uint32_t die, x, y;
    uint32_t phase = 1;
    uint32_t colorPhase = 1;

    /* UART-only Flash self-test runs first; the existing screen demo follows. */
    if (FlashSelfTest_Run() < 0) {
        /* UART tests are complete. Leave the screen demo stopped when its
         * assets are absent or the hardware state is unsafe. */
        for (;;) { }
    }
    FIRMWARE_LOG(UART_CStr("BOB mushroom: blue background, circular orbit, palette cycling\r\n"));
    if (GPU_FONT_MAGIC_REG != GPU_FONT_MAGIC_EXPECTED ||
        GPU_MAGIC_REG != GPU_MAGIC_EXPECTED)
        halt_demo("GPU asset interface mismatch");
    HDMI_PSRAM_WaitReady();
    if (!load_assets()) halt_demo("Asset load failed");
    orbit_position(0, &x, &y);
    for (die = 0; die < 2; ++die) {
        if (!SwapController_SelectBackBeforeHDMI(die, SWAP_TIMEOUT))
            halt_demo("Framebuffer select failed");
        GPU_FillRectangle(0, 0, HDMI_WIDTH, HDMI_HEIGHT, COLOR_BACKGROUND);
        if (GPU_GetError() != GPU_ERROR_NONE || !draw_bob(die, x, y))
            halt_demo("Initial frame failed");
    }
    HDMI_PSRAM_Enable();
    FIRMWARE_LOG(UART_CStr("BOB animation running\r\n"));
    for (;;) {
        if (!draw_frame(phase, colorPhase)) halt_demo("Animation draw failed");
        if (!SwapController_SwapAtHDMIFrame(SWAP_TIMEOUT))
            halt_demo("Frame swap timeout");
        phase = (phase + 1u) & (ORBIT_PHASES - 1u);
        if (++colorPhase == COLOR_PHASES) colorPhase = 0;
    }
}
