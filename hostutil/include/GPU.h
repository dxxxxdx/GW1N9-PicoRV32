/**
 * @file GPU.h
 * 矩形、16×16 图块和 8×16 ASCII 绘制接口，目标为当前逻辑 BACK PSRAM。
 * 像素最终写成 RGB565，帧缓冲宽高由硬件决定（当前 640×480）。
 * GPU 只有一份参数和一个在途作业，参数写入到 START 必须由同一调用方连续完成。
 * 忙时硬件仍应答 MMIO，但忽略参数及 START；Async 返回 1 仅代表已提交，
 * 后续应等空闲并检查 GetError，绘制完成后才请求换页。
 */
#ifndef GW1NR9_RV32_GPU_H
#define GW1NR9_RV32_GPU_H
#include <stdint.h>

/* 32 位寄存器表；参数项在 GPU 空闲时可写，COMMAND 只写，其余状态只读。
 * +00 MAGIC           R   GPU1。
 * +04 STATUS          R   bit0忙，[31:16]完成计数，包含失败作业，16位回绕。
 * +08/+0c X/Y         RW  目的左上角，取低16位。
 * +10/+14 WIDTH/HEIGHT RW 矩形宽高，取低16位；图块/ASCII 使用固定尺寸。
 * +18 COLOR           RW  矩形颜色，低16位 RGB565。
 * +1c COMMAND         W   bit0 START，锁存当前参数并清除上次错误。
 * +20 FRAME_SIZE      R   [31:16]高，[15:0]宽，单位像素，不是字节数。
 * +24 MODE            RW  0矩形、1图块、2ASCII。
 * +28 SRC_ADDR        RW  素材 BSRAM 的完整 CPU 地址，不是 Flash 地址。
 * +2c/+30 FG/BG       RW  ASCII 前景/背景，低16位 RGXB5515。
 * +34 ERROR           R   最近完成作业的错误码，读取不清除。
 */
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
/* ERROR 和 Async 返回值分开：Async 的成功不能代替硬件完成检查。 */
#define GPU_ERROR_NONE            0u
#define GPU_ERROR_PARAMETER       1u /* 模式或素材地址非法。 */
#define GPU_ERROR_SUBMIT          2u /* 向 PSRAM 事务入口提交失败。 */
#define GPU_ERROR_RESPONSE        3u /* PSRAM 回包类型、tag 或完成状态异常。 */
/* ASCII 专用颜色格式，透明黑和不透明黑须区分；矩形/调色板不用这些编码。 */
#define GPU_RGXB_TRANSPARENT      0x0000u
#define GPU_RGXB_BLACK            0x0020u
#define GPU_RGXB_WHITE            0xffffu
#define GPU_RGXB_RED              0xf820u

/**
 * 打包 ASCII 的 RGXB5515：R[15:11]、G[10:6]、X[5]、B[4:0]。
 * r5/g5/b5 只保留低5位；draw=0透明，非零不透明。GPU 再转换为 RGB565。
 */
static inline uint16_t GPU_RGXB5515(uint32_t r5, uint32_t g5,
                                  uint32_t b5, uint32_t draw)
{
    return (uint16_t)(((r5 & 31u) << 11) | ((g5 & 31u) << 6) |
                      ((draw != 0u ? 1u : 0u) << 5) | (b5 & 31u));
}

/** 返回非零表示当前作业尚未完成；不等待，不清状态。 */
int GPU_IsBusy(void);
/** 读取累计完成计数的低16位并零扩展，包含失败；复位清零，65536次后回绕。 */
uint32_t GPU_GetCompletionCount(void);
/** 读取最近作业的错误码；须在 WaitIdle 后判断，下一次 START 会清除旧错误。 */
uint32_t GPU_GetError(void);
/** 无超时阻塞到作业完成，包含等待实际 PSRAM 回包；不自动判断成功或换页。 */
void GPU_WaitIdle(void);

/**
 * 提交 RGB565 填充矩形，x/y 为左上角，width/height 单位为像素。
 * 坐标、尺寸取低16位，按无符号值处理；硬件裁剪右/下边界，不处理负坐标。
 * @return 1=已发 START；0=GPU 当前忙，此时不修改任何参数。
 */
int GPU_FillRectangleAsync(uint32_t x, uint32_t y, uint32_t width,
                           uint32_t height, uint16_t color);
/** 等上一作业结束、提交矩形、等待完成；无返回值，调用后用 GetError 检查结果。 */
void GPU_FillRectangle(uint32_t x, uint32_t y, uint32_t width,
                       uint32_t height, uint16_t color);
/**
 * 在 (x,y) 提交一张固定16×16图块，自动裁剪右/下边界。
 * @param sourceAddress 160字节图块记录的完整素材 MMIO 地址，须4字节对齐，
 *                      且整个记录位于图块区域；通常取 GPU_TileAddress 的返回值。
 * 像素索引0透明，其他索引查询记录前32字节的 RGB565 调色板。
 * @return 1=已提交；0=忙或源地址错误，不修改参数；素材内容需事先装入 BSRAM。
 */
int GPU_DrawTileAsync(uint32_t x, uint32_t y, uint32_t sourceAddress);
/** 无超时等待、提交并等待完成；1=硬件成功，0=参数错误或硬件作业失败。 */
int GPU_DrawTile(uint32_t x, uint32_t y, uint32_t sourceAddress);
/**
 * 在 (x,y) 提交一个固定8×16字模，sourceAddress 须16字节对齐并位于字模区。
 * 它是完整素材 MMIO 地址，通常来自 GPU_ASCIIAddress，不是 ASCII 码本身。
 * foreground/background 用 RGXB5515，分别控制字模1/0位的颜色和透明属性。
 * @return 1=已提交；0=忙或源地址错误，不修改参数。
 */
int GPU_DrawASCIIAsync(uint32_t x, uint32_t y, uint32_t sourceAddress,
                        uint16_t foreground, uint16_t background);
/** 无超时等待、提交并等待完成；1=硬件成功，0=参数错误或硬件作业失败。 */
int GPU_DrawASCII(uint32_t x, uint32_t y, uint32_t sourceAddress,
                   uint16_t foreground, uint16_t background);
#endif
