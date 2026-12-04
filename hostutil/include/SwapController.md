# FRONT / BACK 帧缓冲交换控制器

## 1. 功能概述

两颗 PSRAM 的物理编号固定为 die0、die1，但软件按逻辑角色使用它们：

- **FRONT**：HDMI 正在显示的那颗 die。
- **BACK**：CPU 邮箱和 GPU 当前允许绘制的那颗 die。

交换只改变路由，不复制图像数据。硬件会等待 GPU、BACK 事务及帧边界等条件满足后提交交换，从而避免一笔绘制横跨两颗 die，或把未画完的画面提前显示出来。

复位映射为 **FRONT=die1、BACK=die0**。两颗 die 的存储内容不会因交换或控制器复位自动清零。

## 2. 寄存器总表

基址 `SWAP_CONTROLLER_BASE = 0x0300_1000`，均使用对齐的 32 位访问。

| 偏移 | C 宏 | 访问 | RTL 复位值 | 含义 |
| --- | --- | --- | --- | --- |
| `0x00` | `SWAP_CONTROLLER_MAGIC_REG` | R | `0x5357_5031` | 接口标识 `SWP1` |
| `0x04` | `SWAP_CONTROLLER_STATUS_REG` | R | `0x0000_0002` | 映射、待交换状态、完成计数 |
| `0x08` | `SWAP_CONTROLLER_CTRL_REG` | W1P | 读为 0 | 请求交换/注入启动期帧末 |

## 3. 寄存器说明

### 3.1 STATUS

| 位 | 头文件定义 | 含义 |
| --- | --- | --- |
| 0 | `SWAP_STATUS_PENDING` | 1=有一次交换正在等待完成 |
| 1 | `SWAP_STATUS_FRONT_DIE` | 0=FRONT 是 die0，1=FRONT 是 die1 |
| 2 | `SWAP_STATUS_BACK_DIE` | 0=BACK 是 die0，1=BACK 是 die1 |
| 3 | `SWAP_STATUS_HDMI_REQUEST` | BACK 已排空，已向 HDMI 武装交换请求 |
| `[15:4]` | 保留 | 读 0 |
| `[31:16]` | `SWAP_STATUS_COUNT_SHIFT=16` | 完成交换计数，16 位回绕 |

FRONT/BACK 位直接编码物理编号，并不是“是否存在前台/后台”的布尔状态。二者总是互补。读 STATUS 不会清除 pending、计数或任何事件。

计数改变是确认“映射已经提交”的软件依据。STATUS 经时钟域同步后可见，发出 CTRL 写之后，不能立即凭旧 FRONT/BACK 位假定交换已经完成。

### 3.2 CTRL

| 位 | 头文件定义 | 写 1 的作用 |
| --- | --- | --- |
| 0 | `SWAP_REQUEST` | 请求一次 FRONT/BACK 交换 |
| 1 | `SWAP_SOFT_FRAME_DONE` | 注入软件模拟的帧末事件，仅用于 HDMI 未开启的启动阶段 |
| `[31:2]` | 保留 | 写 0 |

常用写值：

| 写值 | 用法 |
| --- | --- |
| `0x1` | 运行时请求交换，等待真实 HDMI 帧末 |
| `0x3` | 启动时请求交换并注入软件帧末 |
| `0x0` | 不产生上述动作，不取消先前请求 |

CTRL 需要最低字节写使能。每次写 1 产生事件，不用再写 0。只有一个待处理交换槽，没有队列；尚未完成时重复写请求不等于排入多次交换，也不要连续快速写来尝试累计次数。

## 4. 运行时交换过程

1. 软件向 BACK 绘制一帧，再请求交换。
2. GPU 尚忙时，硬件允许其当前作业继续提交后续突发，HDMI 继续读旧 FRONT。
3. GPU 作业结束后封住新的 BACK 请求，并排空已提交事务。
4. 硬件向 HDMI 武装交换，在完整帧边界停止旧 FRONT 的读帧通路。
5. 两颗 die 的相关事务空闲后，原子改变角色并增加交换计数。
6. 显示继续从新的 FRONT 读取，软件可在新的 BACK 上绘制下一帧。

推荐由一个软件调用方拥有交换控制权。库不替应用组织绘制任务，也不会因一次请求而清除旧画面。

## 5. C 库接口

| 接口 | 行为 | 返回 |
| --- | --- | --- |
| `SwapController_GetBackDie()` | 读 BACK 的物理编号 | 0 或 1 |
| `SwapController_GetFrontDie()` | 读 FRONT 的物理编号 | 0 或 1 |
| `SwapController_GetCount()` | 读完成计数并零扩展 | 0..65535 |
| `SwapController_Request()` | 向 CTRL 写 `0x1` | 不等待 |
| `SwapController_BootRequest()` | 向 CTRL 写 `0x3` | 不等待 |
| `SwapController_SwapBeforeHDMI(timeout)` | 发启动交换并等计数变化 | 1=完成，0=预算耗尽 |
| `SwapController_SwapAtHDMIFrame(timeout)` | 发运行时交换并等计数变化 | 1=完成，0=预算耗尽 |
| `SwapController_SelectBackBeforeHDMI(die, timeout)` | 启动期将指定物理 die 选为 BACK | 已是目标或成功交换返回 1，否则 0 |

`die` 只使用低 1 位。`timeout` 是 CPU 轮询次数，不是微秒或帧数。

两个 `Swap...` 阻塞接口在 `timeout=0` 时仍发请求，只是不轮询并返回 0。SelectBack 在目标已经是 BACK 时直接返回 1，不需要预算。**任何超时都不取消已经提交的交换**，之后必须继续检查计数/映射，而不是立即假设旧 BACK 仍归软件使用。

## 6. 使用示例

### 6.1 显示运行时绘制并换页

前提：两份帧缓冲已初始化，HDMI 已开启，没有另一个调用方提交绘制或交换。

```c
#include "GPU.h"
#include "SwapController.h"

int draw_and_present(void)
{
    GPU_FillRectangle(20u, 20u, 64u, 64u, 0xf800u);
    if (GPU_GetError() != GPU_ERROR_NONE) return 0;
    return SwapController_SwapAtHDMIFrame(1000000u);
}
```

### 6.2 手工操作寄存器

```c
uint32_t before = SWAP_CONTROLLER_STATUS_REG >> 16;
SWAP_CONTROLLER_CTRL_REG = SWAP_REQUEST;

/* 阻塞例，没有软件超时；先保存 before，再发请求。 */
while ((SWAP_CONTROLLER_STATUS_REG >> 16) == before) { }
uint32_t new_back_die = SwapController_GetBackDie();
```

### 6.3 双缓冲中的旧位置记录

动画要按物理 die 分别记住上一幅画面的位置：

```c
uint32_t die = SwapController_GetBackDie();
/* 用 old_x[die]/old_y[die] 擦除本颗 die 上的旧对象，再画新的对象。 */
```

只保留一组“上一帧坐标”会把两个帧缓冲的历史混在一起，容易留下残影。

## 7. 常见现象

| 现象 | 说明/排查方向 |
| --- | --- |
| 写 CTRL 后 BACK 没立刻变 | 请求尚在等待排空/帧末，等完成计数变化 |
| HDMI 关闭时运行时交换超时 | 没有真实帧末；启动阶段应使用 BootRequest 或 SwapBeforeHDMI |
| 超时后稍后画面仍然交换 | 超时只是软件停止等待，没有取消硬件请求 |
| 交换后同一个 PSRAM 偏移读到另一份内容 | 该偏移属于新的逻辑 BACK，物理 die 已变 |
| 多次请求只交换一次 | 控制器没有多请求队列 |

## 8. 源码依据

- [SwapController.h](SwapController.h)、[SwapController.c](SwapController.c)
- [psramSubsystem.v](../../rv32/PSRAM/psramSubsystem.v)
- [psramSwitcher.v](../../rv32/PSRAM/psramSwitcher.v)
- [返回外设目录](README.md)
