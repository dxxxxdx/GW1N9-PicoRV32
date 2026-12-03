# PSRAM 双缓冲与 GPU：软件调用和 RTL 数据通路

GPU 支持纯色矩形、独立调色板的 16×16 图块和 8×16 ASCII，统一把 RGB565
像素写入逻辑 BACK 帧缓冲；HDMI 从另一颗物理 PSRAM die（逻辑 FRONT）读取。
两颗片内 x8 PSRAM 各 4 MiB，每帧使用从 die 偏移 0 开始的
`640 × 480 × 2 = 614400` 字节。交换 FRONT/BACK 只改路由，不复制像素。

## 软件怎样调用

头文件位于 `hostutil/include/`：`GPU.h`、`SwapController.h`、
`HDMI_PSRAM.h` 和 `PSRAM_Queue.h`。正常绘制用 `GPU_FillRectangle()`；
不再对旧的 `0x0200_0000` PSRAM 窗口直接 `lw/sw`。

```c
#include "GPU.h"
#include "HDMI_PSRAM.h"
#include "SwapController.h"
#include "PSRAM_Queue.h"

int framebuffer_start(void)
{
    if (GPU_MAGIC_REG != GPU_MAGIC_EXPECTED ||
        SWAP_CONTROLLER_MAGIC_REG != SWAP_CONTROLLER_MAGIC_EXPECTED)
        return 0;
    HDMI_PSRAM_WaitReady(); /* 这个库函数本身没有超时 */
    /* HDMI 尚未打开：先把两颗 die 都画成完整的初始画面。 */
    for (uint32_t die = 0; die != 2; ++die) {
        if (!SwapController_SelectBackBeforeHDMI(die, 4000000u))
            return 0;
        GPU_FillRectangle(0, 0, 640, 480, 0x2104); /* RGB565 背景 */
    }
    HDMI_PSRAM_Enable();
    return 1;
}

int show_rectangle(void)
{
    /* 之后只改 BACK；GPU 完成后请求在 HDMI 帧边界换页。 */
    GPU_FillRectangle(100, 80, 64, 48, 0x07e0); /* 绿色矩形 */
    return SwapController_SwapAtHDMIFrame(4000000u);
}
```

`GPU_FillRectangle()` 先等空闲、提交命令，再等最后一个 PSRAM 突发的完成；
它没有超时。`GPU_FillRectangleAsync()` 只在空闲时提交，返回 1 表示命令
已接受，返回 0 表示 GPU 忙，**不代表绘制已完成**。硬件没有第二条命令的
排队空间；忙时直接写 GPU 寄存器虽会得到总线应答，却会被丢弃。多个软件上下文
（包括中断）不能交错写 X/Y/宽/高/颜色/START。`GPU_STATUS_REG` 的 bit 0
是 busy，高 16 位是完成计数，成功和失败均计数。作业结束后 `GPU_GetError()`
返回 0 成功、1 参数错误、2 填槽失败或超时、3 执行响应错误；START 清除错误。

动画必须记住**每颗物理 die 自己**的旧画面。一次 swap 后新 BACK 是刚才的
FRONT，不能只用一份旧坐标去擦除它。当前 BOB 蘑菇演示的 `draw_frame()`
按 `oldX[die]`、`oldY[die]` 擦除该 die 中上一帧的蘑菇和名字，再绘制并换页。

## 图块和 ASCII 调用

素材控制页 `0x0300_3000` 的魔数为 FNT2；数据改为 `0x0300_4000..0x0300_5fff`。
前 6144 字节存图块记录，后 2048 字节存 ASCII。旧 FNT1 的数据窗口和 scratch 已取消。

每张图块固定 16×16，160 字节记录由 16 项 RGB565 调色板和 128 字节像素组成。
调色板第 0 项保留，像素索引 0 永远透明；索引 1..15 使用该图块的颜色。
每字节高 4 bit 是左像素，低 4 bit 是右像素。6 KiB 可连续存放 38 张记录，
第 n 张地址由 `GPU_TileAddress(n)` 返回。图块可以跨 BSRAM 块边界。

```c
#include "GPU.h"
#include "GPU_Font.h"

int show_assets(const GPU_Tile *tile, const uint8_t glyph[16])
{
    uint32_t tileAddress = GPU_TileAddress(0);
    uint32_t glyphAddress = GPU_ASCIIAddress('A');
    GPU_WaitIdle(); /* 避免修改当前正绘制的素材 */
    if (!GPU_Font_LoadTile(tileAddress, tile) ||
        !GPU_Font_LoadASCII(glyphAddress, glyph))
        return 0;
    if (!GPU_DrawTile(60, 20, tileAddress))
        return 0;
    return GPU_DrawASCII(80, 20, glyphAddress,
                         GPU_RGXB_RED, GPU_RGXB_TRANSPARENT);
}
```

`GPU_DrawTile()` 和 `GPU_DrawASCII()` 都接收完整 CPU MMIO 源地址，阻塞到实际写入
完成并返回成功与否。Async 版只提交；返回 0 表示忙或源地址非法，不修改参数。
完成后再读 ERROR。矩形库每次显式设置 MODE=0，因此可以与图块、ASCII 交替调用。

ASCII 每个字模固定 8×16、共 16 字节，一行 1 字节，bit 7 在左。前景/背景使用
RGXB5515：R[15:11]、G[10:6]、X[5]、B[4:0]。X=0 保留背景，X=1 写入颜色；
字模位为 1 选前景，为 0 选背景。红色为 `0xf820`，不透明黑色为 `0x0020`，
透明背景可写 `0x0000`。写显存时用绿色最高位替换 bit 5，转换为 RGB565。

`GPU_Font_LoadWords()`、`GPU_Font_Write32()`、`GPU_Font_Read32()` 的偏移均相对
新的 8 KiB 数据基址，32 位操作需对齐；`GPU_Font_LoadBytes()` 支持任意字节范围。
范围检查在写入前完成。CPU 写素材优先，但不会回收已经读取的像素或调色板；
若要保持完整图像一致，应在 GPU 空闲时修改正在使用的素材。

CPU 如需读写 BACK 中的少量数据，可使用：

```c
uint32_t value;
uint32_t status = PSRAM_Queue_Read32(0x1000u, &value);
if (status == PSRAM_QUEUE_OK) {
    /* value 是刚从当前 BACK die 读出的 4 字节 */
}
status = PSRAM_Queue_Write32(0x1000u, 0x12345678u, 0xFu);
```

偏移是当前 BACK die 内的 22 位字节地址；4 字节库调用允许起点
`0..0x3ffffc`，不要求对齐。写掩码
bit 0..3 分别控制四个字节；CPU 邮箱一次只允许一条请求在途。CR0 配置寄存器
的诊断读由 `HDMI_PSRAM_ReadCR0(die)` **绕过事务环**直接访问物理 PHY，
不能当作 CPU 邮箱正常的证据。

## MMIO 摘要

| 页面 | 用途 | 主要寄存器 |
| --- | --- | --- |
| `0x0300_0000` | PSRAM/HDMI | `+0x04` 状态，`+0x08/+0x10` CR0 诊断，`+0x1c` HDMI 使能 |
| `0x0300_1000` | 换页 | `+0x04` FRONT/BACK/pending，`+0x08` 提交 swap |
| `0x0300_2000` | CPU 事务邮箱 | `+0x08` 地址，`+0x0c` 写数据，`+0x10` 字节写掩码，`+0x14` 提交，`+0x18` 读数据 |
| `0x0300_3000` | FNT2 素材控制页 | 总容量 8192、图块区 6144、ASCII 区 2048、记录大小 160 |
| `0x0300_4000..0x0300_57ff` | 图块记录 | 每张独立调色板，索引 0 透明 |
| `0x0300_5800..0x0300_5fff` | ASCII 字模 | 128 个 8×16 位图 |
| `0x0300_f000` | GPU | `+0x04` busy/完成计数，`+0x08` X，`+0x0c` Y，`+0x10` 宽，`+0x14` 高，`+0x18` RGB565，`+0x1c` START |

GPU 坐标、宽高在硬件里截为低 16 位；超出 640×480 的部分被裁剪。
零宽、零高和完全在画面外的命令不写 PSRAM，但仍算完成。完整寄存器位定义
以对应头文件为准。

## Verilog 怎么实现

```text
CPU MMIO ──> psramCpuMMIO ──┐
                            ├─> psramRequestIngress ─> TX ring ─> engine ─┐
rectangleGpu ───────────────┘                                               │
CPU/GPU completion <─ dispatcher <─ RX ring <─ engine response               v
                                                                    psramSwitcher
HDMI reader <────────────── FRONT route <───────────────────────────┤         ├─> PHY die0
                                                                    └─────────┴─> PHY die1
```

`rv32top.v` 连接 GPU、PSRAM 子系统、换页器、HDMI 读帧器和 MMIO 地址译码。
`rectangleGpu.v` 在 40 MHz CPU 域锁存 MODE、源地址、颜色和坐标尺寸，在 80 MHz
PHY 域裁剪矩形、按 1280 字节行距生成地址，然后把每行拆成最多 64 个
16-bit 像素的写请求。突发不会跨 PSRAM 的 128 字节回绕边界；纯色像素由
寄存器重复发出。图块先读取自己的调色板到 32 字节寄存器表，再逐像素查色；
ASCII 按位选择前景/背景。源字与输出像素各有一级寄存器，源读取返回也有寄存，
全部模式等待每笔完成响应后推进地址，不设置整幅图像中转 RAM。

`psramRequestIngress.v` 在 CPU/GPU 同时申请时轮转选择，并持有一个完整请求
直到描述符和载荷全部写好；`psramTxRing.v` 是 8 槽、每槽 128 个 18-bit 字
的 BSRAM 环。每槽开头 8 字存类型、tag、地址、长度等，后面存最多 128 字节
数据和逐字节掩码。`psramTransactionEngine.v` 校验帧并将其拆为物理突发；
`psramSwitcher.v` 路由到当前 BACK die，`psramPhy.v` 发送 CA、DQ、RWDS，
完成帧通过 `psramRxRing.v` 回到 `psramResponseDispatcher.v`，分别交还 CPU
邮箱或 GPU。环中请求按提交顺序执行；它不是让 GPU 绕过 CPU 的专用通道。

`psramHdmiReader.v` 在独立的 FRONT die 上做 128 字节读突发，并用双时钟
BSRAM FIFO 把像素送到 HDMI 像素域。`psramSubsystem.v` 的 swap 控制会先等
GPU 作业结束、封住新 BACK 请求并排空环，再让 HDMI 在完整帧边界停住；
两颗 die 空闲后原子交换 FRONT/BACK 映射。

PLL 的 50 MHz 输入生成 80 MHz PHY/CK 和 40 MHz CPU。当前板上通过的配置
是静态 phase 5、`DUTYDA_SEL=8`；曾经的 `DUTYDA_SEL=13` 把 CK 低电平压到
约 2.344 ns，造成两颗 die 的 CR0 和所有数据读回 `0xDEAD`。当前固件的
PHASE MMIO 只读回寄存值，**不会改变实际 CK 相位**。PSRAM 启动写
CR0=`0x9FEC`。此前矩形版的实板日志中，两颗 CR0、CPU 邮箱读写、GPU 矩形读回均通过，
HDMI 画面正常。

## 验证边界

`tb/tb_psramSubsystemDevice.v` 用双 die 引脚模型验证 CPU/GPU 写读路径，
`tb/tb_psramPllDuty.v` 用高云 rPLL 仿真模型检查占空比和 phase 5；
历史 `legacy/tests/tb_psramKnownGoodPin.v` 用本机保留的旧版快照校准引脚模型。
引脚模型不能覆盖
封装内走线、电压温度和 PSRAM 模拟采样窗口。内部 STA 为零 setup/hold 违例，
但 SDC 尚未完整约束 PSRAM I/O 时序，不能把它等同于板级时序保证。

扩容版完整 route 2 的 BSRAM 为 24/26，CLS 为 3885/4320，PSRAM Fmax 83.504 MHz，
CPU Fmax 40.951 MHz，内部 setup/hold 违例为 0。`tb_gpuAssets` 连接真实 GPU、素材内存、
事务环和两颗引脚模型，检查独立调色板、透明、裁剪、源地址、超时恢复及响应错误。
`bash tb/run_gpu_library.sh` 在主机映射模拟 MMIO 区，检查 C 库的装载布局和参数验证。
当前扩容版尚未进行实板显示验证。
