# HDMI / PSRAM 管理与诊断外设

## 1. 功能概述

本外设负责观察两颗片内 x8 PSRAM 的初始化和工作状态、发起直接 CR0 诊断、控制 HDMI 输出。它不是帧缓冲数据窗口。

- 物理 die0、die1 各 4 MiB。
- HDMI 读取逻辑 FRONT，CPU 与 GPU 使用逻辑 BACK。
- 当前画面为 640×480、RGB565，每行 1280 字节，每帧 614400 字节。
- CPU 少量读写用 [PSRAM_Queue](PSRAM_Queue.md)，角色交换用 [SwapController](SwapController.md)，绘制用 [GPU](GPU.md)。

## 2. 寄存器总表

基址 `HDMI_PSRAM_CFG_BASE = 0x0300_0000`，寄存器均按对齐的 32 位字访问。

| 偏移 | C 宏 | 访问 | RTL 复位值 | 用途 |
| --- | --- | --- | --- | --- |
| `0x00` | `HDMI_PSRAM_TIMING_REG` | RW | `0x0000_0070` | 保存历史 readTap/writeTap |
| `0x04` | `HDMI_PSRAM_STATUS_REG` | R | `0x0000_0002` | 初始化和实时忙状态 |
| `0x08` | `HDMI_PSRAM_CR0_CTRL_REG` | 混合 R/W1P | `0x0000_0000` | 诊断忙、物理 die 选择与触发 |
| `0x0c` | `HDMI_PSRAM_MAGIC_REG` | R | `0x4850_5341` | 接口标识 `HPSA` |
| `0x10` | `HDMI_PSRAM_CR0_DATA_REG` | R | `0x0000_0000` | 最近一次 CR0 的 16 位样本 |
| `0x14` | `HDMI_PSRAM_PHASE_REG` | RW | `0x0000_0005` | 保存历史相位编号 |
| `0x18` | `HDMI_PSRAM_REINIT_REG` | W1P | 读为 0 | 触发两颗 PHY 重新初始化 |
| `0x1c` | `HDMI_PSRAM_CTRL_REG` | RW | `0x0000_0000` | HDMI 输出使能 |
| `0x20` | `HDMI_PSRAM_RWDS_LO_REG` | R | `0x0000_0000` | 最近诊断的 RWDS 轨迹低 32 位 |
| `0x24` | `HDMI_PSRAM_RWDS_HI_REG` | R | `0x0000_0000` | 最近诊断的 RWDS 轨迹高 16 位 |
| `0x28` | `HDMI_PSRAM_TRACE_ID_REG` | R | `0x5257_4431` | 轨迹格式标识 `RWD1` |

STATUS 复位时 `PHY_BUSY=1`；解除复位后必须重新读取，不能用表中的复位值判断初始化已经完成。所有表中未定义的高位均保留。

## 3. 寄存器说明

### 3.1 TIMING：历史定标值

| 位 | 字段 | 说明 |
| --- | --- | --- |
| `[3:0]` | READ_TAP | 保存的读档位，复位为 0 |
| `[7:4]` | WRITE_TAP | 保存的写档位，复位为 7 |
| `[31:8]` | 保留 | 写 0 |

**当前 PHY 未使用这些输入。** 写入后可以读回，不会改变实际读采样、写发射时序；不能把 getter 的读数当作测量或训练结果。

### 3.2 STATUS：实时状态

| 位 | 头文件掩码 | 置 1 的意义 |
| --- | --- | --- |
| 0 | `HDMI_PSRAM_INIT_DONE` | 两颗 die 都完成 PHY 初始化 |
| 1 | `HDMI_PSRAM_PHY_BUSY` | 交换/PSRAM BACK 通路仍忙 |
| 2 | `HDMI_PSRAM_DIE0_READY` | die0 初始化完成 |
| 3 | `HDMI_PSRAM_DIE1_READY` | die1 初始化完成 |
| 4 | `HDMI_PSRAM_GPU_ACTIVE` | GPU 作业活动 |
| 5 | `HDMI_PSRAM_HDMI_ACTIVE` | HDMI 读取通路活动 |
| `[31:6]` | 保留 | 读 0 |

这些位从 PHY 域同步到 CPU 域，存在同步延迟，读取不清零。`INIT_DONE=1` 只表示初始化就绪，不表示整个系统空闲，也不代替 GPU、邮箱或交换器各自的完成条件。

### 3.3 CR0_CTRL / CR0_DATA：直接配置寄存器诊断

| CR0_CTRL 位 | 读操作 | 写操作 |
| --- | --- | --- |
| 0 | 1 表示本次诊断尚未完成 | 写 1 请求一次 CR0 读取；已有诊断忙时忽略新请求 |
| 1 | 当前诊断所选的物理 die | 随触发写入：0=die0，1=die1 |
| `[31:2]` | 读 0 | 写 0 |

结果就绪后，bit0 自动清零，CR0_DATA 的 `[15:0]` 保存样本，高 16 位为 0。bit1 选择的是物理 die，不受 FRONT/BACK 交换影响。

示例：空闲时写 `CR0_CTRL=1` 读取 die0，写 `CR0_CTRL=3` 读取 die1。读取 CR0_DATA 不触发新诊断。

这条诊断通路绕过 CPU/GPU 事务环，因此“CR0 读对了”不能证明邮箱、GPU 或显存读写都正常。当前上电配置使用 `CR0=0x9fec`；样本本身没有单独的“有效/成功”返回位。

### 3.4 PHASE：相位兼容寄存器

`[3:0]` 可写、可读回，复位为 5。当前顶层将实际 PLL CK 相位固定为 5，该寄存器不会使时钟动态调相。修改它后看到读值变化，不能据此认为物理相位发生了变化。

### 3.5 REINIT：重新初始化

向 bit0 写 1，触发两颗 PHY 的重新初始化及 CR0 重写；读取为 0。它不是只重置 CPU 邮箱的清错误按钮。

应在显示、GPU、事务邮箱等通路停用并排空时操作，等待两颗 PHY 重新就绪后再恢复使用。REINIT 不清屏，也不会替软件重建帧缓冲；若中断了在途事务，其结果需要软件另行处理。

### 3.6 CTRL：HDMI 使能

| 位 | 字段 | 含义 |
| --- | --- | --- |
| 0 | `HDMI_PSRAM_ENABLE` | 0=关闭取帧/输出，1=开启 |
| `[31:1]` | 保留 | 写 0 |

写 1 不会清屏、初始化帧缓冲、交换 die 或等待第一帧显示结束。软件应先准备好有效 FRONT。库提供 Enable；需要关闭时可直接写 `HDMI_PSRAM_CTRL_REG=0u`。

### 3.7 RWDS_LO / RWDS_HI / TRACE_ID

最近一次直接 CR0 诊断锁存 48 位 RWDS IDDR 采样轨迹，覆盖前 24 个采样拍，每拍 2 位，最新一拍在低位：

```text
trace[47:32] = RWDS_HI[15:0]
trace[31:0]  = RWDS_LO[31:0]
```

应先等待诊断结束，再读取两个分量；读取期间不要再启动下一次诊断。TRACE_ID 应为 `RWD1`，用来确认软件解释的轨迹格式与位流匹配。这些寄存器是诊断样本，不是累计计数或待软件清零的中断标志。

TIMING、CR0_CTRL、PHASE、REINIT 和 CTRL 的触发/配置写都需要最低字节写使能；使用头文件的 32 位写即可满足。

## 4. 推荐启动流程

1. 核对 `MAGIC=HPSA`。
2. 等 `INIT_DONE=1`。
3. 保持 HDMI 关闭，通过启动期换页分别初始化 die0 和 die1 的画面。
4. 装入需要的图块/字模，并完成首幅绘制。
5. 调用 `HDMI_PSRAM_Enable()`。
6. 后续画完 BACK 后，使用真实 HDMI 帧边界交换。

```c
#include "HDMI_PSRAM.h"
#include "SwapController.h"
#include "GPU.h"

int display_start(void)
{
    if (HDMI_PSRAM_MAGIC_REG != HDMI_PSRAM_MAGIC_EXPECTED ||
        SWAP_CONTROLLER_MAGIC_REG != SWAP_CONTROLLER_MAGIC_EXPECTED ||
        GPU_MAGIC_REG != GPU_MAGIC_EXPECTED)
        return 0;

    HDMI_PSRAM_CTRL_REG = 0u;
    HDMI_PSRAM_WaitReady();
    for (uint32_t die = 0; die < 2u; ++die) {
        if (!SwapController_SelectBackBeforeHDMI(die, 1000000u))
            return 0;
        GPU_FillRectangle(0u, 0u, HDMI_WIDTH, HDMI_HEIGHT, 0x001fu);
        if (GPU_GetError() != GPU_ERROR_NONE) return 0;
    }
    HDMI_PSRAM_Enable();
    return 1;
}
```

该例只显示蓝底，不依赖 Flash 素材。它不应在已有并发绘制/显示任务时当作普通运行时函数反复调用。

## 5. C 库接口

| 接口 | 行为 | 等待与返回 |
| --- | --- | --- |
| `HDMI_PSRAM_Ready()` | 读两颗 die 的初始化汇总 | 非零=均就绪，不等待 |
| `HDMI_PSRAM_WaitReady()` | 等汇总就绪 | 无软件超时，返回轮询次数而非时间 |
| `HDMI_PSRAM_Enable()` | 向 CTRL 写 1 | 不等待显示完成 |
| `HDMI_PSRAM_SetTimingTaps(writeTap, readTap)` | 保存两个低 4 位档位 | 当前不改变 PHY 时序 |
| `HDMI_PSRAM_GetWriteTap()` | 读高半字节档位 | 0..15 |
| `HDMI_PSRAM_GetReadTap()` | 读低半字节档位 | 0..15 |
| `HDMI_PSRAM_ReadCR0(die)` | 等诊断空闲、触发、等结果 | die 取低 1 位，无软件超时，返回零扩展 16 位样本 |

## 6. 常见现象

| 现象 | 说明/排查方向 |
| --- | --- |
| WaitReady 一直不返回 | 查看 DIE0_READY/DIE1_READY，确认时钟和 PHY 初始化 |
| ReadCR0 正常但邮箱失败 | 两条数据路径不同，继续查 PSRAM_Queue 的完成码 |
| 改 TIMING/PHASE 没效果 | 当前实现保留寄存器，但实际 PHY/PLL 不使用这些动态配置 |
| Enable 后出现旧画面或随机数据 | Enable 不清屏，必须先初始化将成为 FRONT 的帧缓冲 |

## 7. 源码依据

- [HDMI_PSRAM.h](HDMI_PSRAM.h)、[HDMI_PSRAM.c](HDMI_PSRAM.c)
- [psramSubsystem.v](../../rv32/PSRAM/psramSubsystem.v)
- [psramPhy.v](../../rv32/PSRAM/psramPhy.v)、[rv32top.v](../../rv32/rv32top.v)
- [返回外设目录](README.md)
