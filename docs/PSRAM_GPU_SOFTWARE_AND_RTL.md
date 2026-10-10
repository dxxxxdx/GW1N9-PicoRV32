# PSRAM 双缓冲与矩形 GPU：软件调用和 RTL 数据通路

当前位流有一块硬件 2D 矩形填充器，不是通用 3D GPU。它把纯色 RGB565
矩形写入逻辑 BACK 帧缓冲；HDMI 从另一颗物理 PSRAM die（逻辑 FRONT）读取。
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
是 busy，高 16 位是完成计数；当前接口没有独立的 GPU 错误码，异常完成也会
清 busy，关键内容应像 `helloworld/main.c` 那样经 CPU 邮箱读回验证。

动画必须记住**每颗物理 die 自己**的旧画面。一次 swap 后新 BACK 是刚才的
FRONT，不能只用一份“旧矩形坐标”去擦除它。演示程序的
`draw_gpu_scene()` / `animate_gpu_square()` 就是完整范例。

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
| `0x0300_3000` | 字模/工作 BSRAM | CPU 可读写；当前矩形 GPU 未连接其 GPU 端口 |
| `0x0300_f000` | 矩形 GPU | `+0x04` busy/完成计数，`+0x08` X，`+0x0c` Y，`+0x10` 宽，`+0x14` 高，`+0x18` RGB565，`+0x1c` START |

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
`rectangleGpu.v` 在 40 MHz CPU 域接收并锁存五个参数及 START，在 80 MHz
PHY 域裁剪矩形、按 1280 字节行距生成地址，然后把每行拆成最多 64 个
16-bit 像素的写请求。突发不会跨 PSRAM 的 128 字节回绕边界；纯色像素由
寄存器重复发出，GPU 自身没有像素 FIFO。它等待每笔完成响应后才推进地址。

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
CR0=`0x9FEC`。这次实板日志中，两颗 CR0、CPU 邮箱读写、GPU 矩形读回均通过，
HDMI 画面正常。

## 验证边界

`tb/tb_psramSubsystemDevice.v` 用双 die 引脚模型验证 CPU/GPU 写读路径，
`tb/tb_psramPllDuty.v` 用高云 rPLL 仿真模型检查占空比和 phase 5；
历史 `legacy/tests/tb_psramKnownGoodPin.v` 用本机保留的旧版快照校准引脚模型。
引脚模型不能覆盖
封装内走线、电压温度和 PSRAM 模拟采样窗口。内部 STA 为零 setup/hold 违例，
但 SDC 尚未完整约束 PSRAM I/O 时序，不能把它等同于板级时序保证。
