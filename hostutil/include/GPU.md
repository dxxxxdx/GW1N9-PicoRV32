# GPU 矩形、图块与 ASCII 绘制引擎

## 1. 功能概述

GPU 将绘制结果通过事务环写入**当前逻辑 BACK PSRAM**，支持三种模式：

| MODE | 图元 | 数据来源 | 颜色格式 |
| --- | --- | --- | --- |
| 0 | 纯色矩形 | 坐标、尺寸、COLOR | RGB565 |
| 1 | 固定 16×16 图块 | GPU_Font 的 160 字节记录 | 独立 RGB565 调色板，索引 0 透明 |
| 2 | 固定 8×16 ASCII | GPU_Font 的 16 字节字模 | RGXB5515 前景/背景，写显存时转换为 RGB565 |

当前帧缓冲为 640×480，行距 1280 字节。GPU 不开启 HDMI、不执行 FRONT/BACK 交换、不从外部 Flash 直接取素材。

## 2. 寄存器总表

基址 `GPU_MMIO_BASE=0x0300_f000`，均按对齐的 32 位字访问。

| 偏移 | C 宏 | 访问 | RTL 复位/固定值 | 用途 |
| --- | --- | --- | --- | --- |
| `0x00` | `GPU_MAGIC_REG` | R | `0x4750_5531` | 接口标识 `GPU1` |
| `0x04` | `GPU_STATUS_REG` | R | `0x0000_0000` | 忙状态和完成计数 |
| `0x08` | `GPU_X_REG` | RW | `0x0000_0000` | 左上角 X，低 16 位 |
| `0x0c` | `GPU_Y_REG` | RW | `0x0000_0000` | 左上角 Y，低 16 位 |
| `0x10` | `GPU_WIDTH_REG` | RW | `0x0000_0000` | 矩形宽度，低 16 位 |
| `0x14` | `GPU_HEIGHT_REG` | RW | `0x0000_0000` | 矩形高度，低 16 位 |
| `0x18` | `GPU_COLOR_REG` | RW | `0x0000_0000` | 矩形 RGB565 颜色，低 16 位 |
| `0x1c` | `GPU_COMMAND_REG` | W1P | 读为 0 | bit0 START |
| `0x20` | `GPU_FRAME_SIZE_REG` | R | `0x01e0_0280` | 高 16 位为 480，低 16 位为 640 |
| `0x24` | `GPU_MODE_REG` | RW | `0x0000_0000` | 0 矩形、1 图块、2 ASCII |
| `0x28` | `GPU_SRC_ADDR_REG` | RW | `0x0000_0000` | 图块/字模的完整 CPU 素材地址 |
| `0x2c` | `GPU_ASCII_FOREGROUND_REG` | RW | `0x0000_ffff` | ASCII 前景 RGXB5515 |
| `0x30` | `GPU_ASCII_BACKGROUND_REG` | RW | `0x0000_0000` | ASCII 背景 RGXB5515 |
| `0x34` | `GPU_ERROR_REG` | R | `0x0000_0000` | 最近作业错误码 |

参数只在空闲时可写。**BUSY=1 时，参数和 START 写仍有总线应答，但被忽略。** GPU 没有命令队列，不能靠连续 START 排队。

## 3. 状态、触发与错误

### 3.1 STATUS

| 位 | 含义 |
| --- | --- |
| 0 | `GPU_STATUS_BUSY`，作业未完成 |
| `[15:1]` | 读 0 |
| `[31:16]` | 完成计数，包含失败作业，16 位回绕 |

BUSY 清零表示作业已经完成，包含对实际 PSRAM 完成响应的等待；它不是“描述符刚交给请求环”。读状态不清计数。

### 3.2 COMMAND.START

bit0 写 1 锁存当时的模式、坐标、颜色和源地址，启动作业，并清上次 ERROR。其余位保留，读取为 0。触发需要最低字节写使能。

参数必须先写完，再写 START。一个软件调用方必须拥有整段设置过程，不能由主程序和中断交替写其中几项。

### 3.3 ERROR

| 低 8 位数值 | 宏 | 含义 |
| --- | --- | --- |
| 0 | `GPU_ERROR_NONE` | 作业成功，包括裁剪后的空图元 |
| 1 | `GPU_ERROR_PARAMETER` | MODE 或素材源参数不合法 |
| 2 | `GPU_ERROR_SUBMIT` | 向 PSRAM 请求入口提交失败 |
| 3 | `GPU_ERROR_RESPONSE` | PSRAM 回包方向、tag 或完成码异常 |

高 24 位读 0。读 ERROR 不清它；下一次有效 START 清旧错误。应在当前作业空闲后读 ERROR，再决定是否换页。

## 4. 绘制参数

### 4.1 坐标、尺寸与裁剪

X/Y 为目的左上角，单位像素。坐标、宽高按低 16 位无符号值解释，不能用负值表达左/上裁剪。超出画面右边或下边的部分由硬件裁剪。

矩形宽或高为 0，或图元完全在画面外时，不写 PSRAM，但仍产生一次正常完成并增加计数。图块宽高固定为 16×16，ASCII 固定为 8×16，WIDTH/HEIGHT 只对矩形模式有效。

### 4.2 两种颜色编码

矩形 COLOR 和图块 palette 使用 RGB565：

```text
15       11 10          5 4          0
     R5          G6           B5
```

常用值：红 `0xf800`，绿 `0x07e0`，蓝 `0x001f`，白 `0xffff`，黑 `0x0000`。

ASCII 前景和背景使用 RGXB5515：

```text
[15:11] R5 | [10:6] G5 | [5] X | [4:0] B5
X=0：透明，保留原帧缓冲像素
X=1：不透明，按颜色绘制
```

| 头文件常量 | 数值 | 用于 ASCII 时的意义 |
| --- | --- | --- |
| `GPU_RGXB_TRANSPARENT` | `0x0000` | 透明 |
| `GPU_RGXB_BLACK` | `0x0020` | 不透明黑 |
| `GPU_RGXB_WHITE` | `0xffff` | 不透明白 |
| `GPU_RGXB_RED` | `0xf820` | 不透明红 |

可用 `GPU_RGXB5515(r5,g5,b5,draw)` 构造：三个颜色参数只保留低 5 位，draw 非零为不透明。GPU 写帧缓冲时把绿色扩展到 6 位。不要把 RGB565 的 `0xf800` 直接当成 ASCII 不透明红，其 X 位是 0。

### 4.3 SRC_ADDR

| 模式 | 合法源范围 | 对齐 | 源大小 |
| --- | --- | --- | --- |
| 图块 | `0x0300_4000..0x0300_5760` 的记录起点 | 4 字节 | 完整 160 字节记录必须位于图块区 |
| ASCII | `0x0300_5800..0x0300_5ff0` 的记录起点 | 16 字节 | 16 字节 |

通常分别使用 `GPU_TileAddress(index)` 和 `GPU_ASCIIAddress(code)`。SRC_ADDR 不能是图块编号、字符码、RAM 数组指针或 Flash 地址。先用 [GPU_Font](GPU_Font.md) 装入素材，GPU 才能正确读取。

MODE 只允许完整数值 0、1、2；其他值不属于可用模式。

## 5. 操作流程

1. 核对 MAGIC，确认 PSRAM 已初始化，帧缓冲和必要素材有效。
2. 等 BUSY=0。
3. 写 MODE 和本模式需要的全部参数。
4. 写 START=1。
5. 等 BUSY=0，读取 ERROR。
6. 成功时由应用请求帧边界交换。

GPU 在当前 BACK 上绘制，整个作业由硬件与交换器协调；应用应避免多调用方相互交错提交。需要更新图块/字模时，先完成当前作业再修改素材。

## 6. C 库接口

| 接口 | 等待行为 | 返回 |
| --- | --- | --- |
| `GPU_IsBusy()` | 不等待 | 非零=忙 |
| `GPU_GetCompletionCount()` | 不等待 | 零扩展的 16 位计数 |
| `GPU_GetError()` | 不等待、不清错误 | 最近完成错误码 |
| `GPU_WaitIdle()` | 无软件超时 | 只等完成，不判断成功 |
| `GPU_FillRectangleAsync(x,y,w,h,color)` | 不等前后作业 | 1=已提交，0=当前忙且不改参数 |
| `GPU_FillRectangle(x,y,w,h,color)` | 等上一作业，提交，再等完成 | void；完成后另读 GetError |
| `GPU_DrawTileAsync(x,y,address)` | 不等完成 | 1=已提交，0=忙/源非法且不改参数 |
| `GPU_DrawTile(x,y,address)` | 等待并检查结果 | 1=成功，0=参数/硬件失败 |
| `GPU_DrawASCIIAsync(x,y,address,fg,bg)` | 不等完成 | 1=已提交，0=忙/源非法且不改参数 |
| `GPU_DrawASCII(x,y,address,fg,bg)` | 等待并检查结果 | 1=成功，0=参数/硬件失败 |

阻塞绘制及 WaitIdle 没有软件超时。本外设当前没有独立接入 CPU 的完成 IRQ。

## 7. 使用示例

### 7.1 纯色矩形

```c
#include "GPU.h"

int red_rectangle(void)
{
    /* 前提：PSRAM 和帧缓冲已初始化。 */
    GPU_FillRectangle(20u, 30u, 100u, 60u, 0xf800u);
    return GPU_GetError() == GPU_ERROR_NONE;
}
```

### 7.2 手工寄存器提交

```c
GPU_WaitIdle();
GPU_MODE_REG = GPU_MODE_RECTANGLE;
GPU_X_REG = 20u;
GPU_Y_REG = 30u;
GPU_WIDTH_REG = 100u;
GPU_HEIGHT_REG = 60u;
GPU_COLOR_REG = 0xf800u;
GPU_COMMAND_REG = GPU_COMMAND_START;
GPU_WaitIdle();
uint32_t error = GPU_ERROR_REG;
```

### 7.3 素材已经装好时绘制

```c
#include "GPU_Font.h"

int draw_assets(void)
{
    if (!GPU_DrawTile(40u, 40u, GPU_TileAddress(0u))) return 0;
    return GPU_DrawASCII(64u, 40u, GPU_ASCIIAddress('A'),
                         GPU_RGXB_WHITE, GPU_RGXB_TRANSPARENT);
}
```

上述例子需要先装入图块0和字模A，不会由地址计算函数自动生成素材。绘制完成后是否显示由 HDMI/换页流程决定。

## 8. 常见现象

| 现象 | 说明/排查方向 |
| --- | --- |
| 写了 START 但没有新作业 | 忙时 START 被忽略，检查提交前 BUSY |
| 完成计数增加但没像素 | 检查零尺寸、完全屏外和 ERROR；失败也增加计数 |
| ASCII 红色不显示 | 颜色用了 RGB565，X 位为 0；使用 RGXB 常量 |
| 图块颜色混合或局部变动 | 绘制过程中源素材被 CPU 改写 |
| DrawTile/DrawASCII 返回 0 | 检查完整源地址、区域、对齐及 ERROR |
| BACK 画好了但屏幕没变 | GPU 不自动交换，完成后请求 SwapController |

## 9. 源码依据

- [GPU.h](GPU.h)、[GPU.c](GPU.c)
- [rectangleGpu.v](../../rv32/GPU/rectangleGpu.v)
- [GPU_Font 手册](GPU_Font.md)、[SwapController 手册](SwapController.md)
- [返回外设目录](README.md)
