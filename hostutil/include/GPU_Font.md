# GPU 图块与 ASCII 素材内存

## 1. 功能概述

GPU_Font 是 CPU 和 GPU 共用的 **8 KiB 片内素材 BSRAM**。CPU 通过数据窗口装入/修改素材，GPU 绘制时从这里读取图块调色板、像素索引和 ASCII 字模。

它不保存屏幕帧缓冲，也不直接等同于外部 Flash。Flash 中的素材需要 CPU 先复制到这片 BSRAM，GPU 的源地址才能指向它。

控制器复位只复位访问状态，不清空素材 BSRAM。软件必须先装入有效素材，再提交依赖该素材的绘制。

## 2. 地址空间

| CPU 范围 | 大小 | 用途 |
| --- | --- | --- |
| `0x0300_3000..0x0300_3fff` | 4 KiB 控制页 | 只读标识、容量和状态寄存器 |
| `0x0300_4000..0x0300_57ff` | 6 KiB | 图块记录，可读写 |
| `0x0300_5800..0x0300_5fff` | 2 KiB | ASCII 字模，可读写 |

数据窗口基址 `GPU_FONT_DATA_BASE=0x0300_4000`。ASCII 起点相对于它的偏移为 `0x1800`。控制页基址 `GPU_FONT_BASE=0x0300_3000`，不要把这两个基址混用。

## 3. 控制寄存器总表

控制寄存器按 32 位访问，偏移相对 `GPU_FONT_BASE`。

| 偏移 | C 宏 | 访问 | RTL 复位/固定值 | 含义 |
| --- | --- | --- | --- | --- |
| `0x00` | `GPU_FONT_MAGIC_REG` | R | `0x464e_5432` | 接口标识 `FNT2` |
| `0x04` | `GPU_FONT_STATUS_REG` | R | `0x0000_0000` | GPU 读有效、CPU 跨域操作忙 |
| `0x08` | `GPU_FONT_BYTES_REG` | R | `0x0000_2000` | 总数据容量，8192 字节 |
| `0x0c` | `GPU_FONT_TILE_BYTES_REG` | R | `0x0000_1800` | 图块区域容量，6144 字节 |
| `0x10` | `GPU_FONT_ASCII_BYTES_REG` | R | `0x0000_0800` | 字模区域容量，2048 字节 |
| `0x14` | `GPU_FONT_TILE_SIZE_REG` | R | `0x0000_00a0` | 一条完整图块记录，160 字节 |

### STATUS 位定义

| 位 | 头文件定义 | 含义 |
| --- | --- | --- |
| 0 | `GPU_FONT_STATUS_READ_VALID` | GPU 侧素材读数据本拍有效，供诊断观察 |
| 1 | `GPU_FONT_STATUS_CPU_WRITE` | CPU 跨域素材操作忙，实际上包含读和写 |
| `[31:2]` | 保留 | 读 0 |

READ_VALID 是 GPU 读取通路的瞬时信号，不是 CPU 应当等待/清除的完成标志。CPU 数据窗口访问会等跨域操作完成才应答，所以库不需要额外轮询 STATUS。读取这些状态位不清零。

## 4. 图块记录格式

每张图块固定 **16×16 像素**、160 字节：

| 记录内偏移 | 大小 | 内容 |
| --- | --- | --- |
| `0x00..0x1f` | 32 字节 | `uint16_t palette[16]`，小端 RGB565 调色板 |
| `0x20..0x9f` | 128 字节 | `uint8_t pixels[128]`，4 bit 像素索引 |

每行 16 像素，占 8 字节，共 16 行。一个字节的**高半字节是左像素**，低半字节是右像素。例如 `0x12` 表示左像素用 palette[1]，右像素用 palette[2]。

像素索引 0 固定透明，GPU 保留原帧缓冲像素，palette[0] 的内容不会把透明索引变成不透明。索引 1..15 使用该记录自己的 RGB565 调色板。

头文件的 `GPU_Tile` 与上述布局一致，库有 160 字节大小的静态断言。

### 标准图块槽位

```text
完整 CPU 地址 = GPU_FONT_DATA_BASE + tileIndex × 160
tileIndex 合法范围 = 0..37
```

6144 字节只能容纳 38 条完整记录，末尾 `0x0300_57c0..0x0300_57ff` 的 64 字节不构成第 39 张图块。

`GPU_TileAddress()` 按标准槽位计算地址。直接使用 LoadTile/DrawTile 时允许图块区内任意 **4 字节对齐且能放下完整记录**的位置，若自己安排非标准位置，需要自己避免记录相互覆盖。

## 5. ASCII 字模格式

每个字模固定 **8×16**、16 字节，一行一个字节，bit7 在最左、bit0 在最右。

```text
完整 CPU 地址 = GPU_FONT_ASCII_BASE + code × 16
code 合法范围 = 0..127
最后一个字模从 0x0300_5ff0 开始
```

字模只保存 1/0 位图，不保存前景/背景颜色；颜色和透明属性由 GPU 绘制命令提供。`GPU_ASCIIAddress('A')` 得到字符 A 的记录地址，不会自动生成或装入它的字体。

## 6. 数据窗口访问规则

- CPU 可按字节读写数据窗口；32 位读写须按 4 字节对齐。
- 每笔 MMIO 应答包含该笔素材访问的跨域完成等待。
- CPU 素材操作优先于 GPU 读，但不会撤回 GPU 已经读到的像素或调色板。
- 一次 LoadTile/LoadBytes 是多次 MMIO 访问，不是整张图的原子替换。
- 修改正在使用的素材前，调用 `GPU_WaitIdle()`，并保证没有其他调用方同时提交绘制。

若源数组在外部 Flash，复制前应让源数据全部驻留，或按窗口分块复制。装载函数不会自动重试源指针的失败读取；不能指望 Flash IRQ 换窗后补回已经返回 0 的字节。

## 7. C 库接口与参数单位

| 接口 | 地址/数量单位 | 成功与失败 |
| --- | --- | --- |
| `GPU_TileAddress(tileIndex)` | 图块编号 0..37 | 完整 CPU 地址；越界为 0 |
| `GPU_ASCIIAddress(code)` | 字符编号 0..127 | 完整 CPU 地址；越界为 0 |
| `GPU_Font_Write32(byteOffset, value)` | 相对 DATA_BASE 的字节偏移，4 字节对齐，最大 `0x1ffc` | 完成 1；参数非法 0 |
| `GPU_Font_Read32(byteOffset, value)` | 同上，输出指针非 NULL | 完成 1；参数非法 0，不改输出 |
| `GPU_Font_LoadWords(byteOffset, words, wordCount)` | 目的字节偏移，数量按 32 位字计 | 完整复制 1；参数非法 0 |
| `GPU_Font_LoadBytes(byteOffset, data, byteCount)` | 目的字节偏移和字节数，允许不对齐 | 完整复制 1；参数非法 0 |
| `GPU_Font_LoadTile(address, tile)` | **完整 CPU 地址**，4 字节对齐 | 复制 160 字节，成功 1 |
| `GPU_Font_LoadASCII(address, rows)` | **完整 CPU 地址**，16 字节对齐 | 复制 16 字节，成功 1 |

Words/Bytes 都先检查整个目的范围，参数检查失败时不产生部分写入。零长度允许源指针为 NULL，目的起点可等于 `GPU_FONT_BYTES`；Words 即使零长度也要求目的偏移按 4 字节对齐。非零长度时源缓冲区必须可访问，Words 的源须能按 `uint32_t` 正常读取。

Read/Write 的返回 1 表示 MMIO 完成，不包含额外的内容读回验证。LoadTile/LoadASCII 按源字节显式打包成小端字写，不要求源具备 32 位读取对齐。

## 8. 使用示例

### 8.1 创建并装入一个红色图块

```c
#include "GPU.h"
#include "GPU_Font.h"

static GPU_Tile tile; /* DATA_RAM；初始值由 .bss 清零。 */

int load_red_tile(void)
{
    if (GPU_FONT_MAGIC_REG != GPU_FONT_MAGIC_EXPECTED) return 0;
    GPU_WaitIdle();
    tile.palette[1] = 0xf800u;
    for (uint32_t i = 0; i < 128u; ++i) tile.pixels[i] = 0x11u;
    return GPU_Font_LoadTile(GPU_TileAddress(0u), &tile);
}

/* 帧缓冲已初始化时，再调用：
 * GPU_DrawTile(20u, 20u, GPU_TileAddress(0u)); */
```

### 8.2 装入 A 字模

```c
static uint8_t glyph_a[16] = {
    0x00, 0x00, 0x18, 0x24, 0x42, 0x42, 0x7e, 0x42,
    0x42, 0x42, 0x42, 0x00, 0x00, 0x00, 0x00, 0x00
};

int load_a(void)
{
    GPU_WaitIdle();
    return GPU_Font_LoadASCII(GPU_ASCIIAddress('A'), glyph_a);
}
```

字模数组有意不声明 const。绘制时用 `GPU_DrawASCII` 指定前景和背景，见 [GPU 手册](GPU.md)。

### 8.3 修改图块调色板的一个颜色

一项 palette 占 2 字节，而 Read32/Write32 访问 4 字节。下面保留相邻颜色：

```c
int change_tile0_color2(uint16_t rgb565)
{
    uint32_t pair;
    GPU_WaitIdle();
    /* palette[2] 偏移4，在低半字；高半字是 palette[3]。 */
    if (!GPU_Font_Read32(4u, &pair)) return 0;
    return GPU_Font_Write32(4u, (pair & 0xffff0000u) | rgb565);
}
```

## 9. 常见现象

| 现象 | 说明/排查方向 |
| --- | --- |
| 修改 palette[0] 没有显示效果 | 索引 0 固定透明 |
| 左右像素颜色对调 | 高半字节在左，低半字节在右 |
| ASCII 水平翻转 | 每行 bit7 在左 |
| 字模已有但绘制失败 | 检查传的是完整 CPU 素材地址，且对齐/区域正确 |
| 边装载边绘制出现新旧混合 | 整块装载不是原子操作，应先等 GPU 空闲 |
| FNT1 程序访问位置异常 | 当前是 FNT2 的 6 KiB 图块 + 2 KiB 字模布局 |

## 10. 源码依据

- [GPU_Font.h](GPU_Font.h)、[GPU_Font.c](GPU_Font.c)
- [gpuFontMemory.v](../../rv32/GPU/gpuFontMemory.v)
- [rectangleGpu.v](../../rv32/GPU/rectangleGpu.v)
- [返回外设目录](README.md)
