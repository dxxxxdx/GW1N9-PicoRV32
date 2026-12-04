# PicoRV32 中断接口

## 1. 接口性质

IRQ 库没有独立的 MMIO 基址或 NVIC 式寄存器页。它通过 PicoRV32 的私有指令管理 core 中断掩码，由常驻汇编入口保存上下文，再调用 C 分发器。

这里不能套用带标准 RISC-V CSR 的 `mtvec/mstatus/mret` 流程，也不能把通道号当成位掩码传参。Flash 的外设原因寄存器另见 [Flash 手册](Flash.md)。

## 2. 通道分配

| core 位号 | 库定义 | 当前来源 | 处理入口 |
| --- | --- | --- | --- |
| 0 | core 内部 | timer，取决于内核配置 | 不属于本库四个外部 handler |
| 1 | core 内部 | EBREAK / 非法指令 | 不属于本库四个外部 handler |
| 2 | core 内部 | core 总线/访存错误 | 不属于本库四个外部 handler |
| 3 | `IRQ_CH0` | 消抖按键脉冲 | `IRQ_Ch0_Handler()`，默认 weak 空实现 |
| 4 | `IRQ_CH1` | Flash 故障电平 | **固定 `Flash_IRQ()` 强符号** |
| 5 | `IRQ_CH2` | 预留，当前未接外部源 | `IRQ_Ch2_Handler()`，默认 weak 空实现 |
| 6 | `IRQ_CH3` | 预留，当前未接外部源 | `IRQ_Ch3_Handler()`，默认 weak 空实现 |

Flash 的 MISS/BUSY/NX 等通过 bit4 上报，不使用 core 的 bit2。GPU、PSRAM 邮箱和换页完成当前不接入独立 CPU IRQ，按各自手册轮询。

## 3. core 状态与入口

下表是架构/RTL状态说明，**不是可以按地址读写的寄存器表**：

| 名称 | 作用 | 软件使用方式 |
| --- | --- | --- |
| `irq_mask` | 32 位屏蔽，1=屏蔽、0=放开；core 复位全1 | 由私有 `maskirq` 指令写入 |
| `irq_pending` | 待处理请求，是否锁存由配置决定 | core 内部管理 |
| `irq_active` | 中断处理中，阻止嵌套进入 | `retirq` 完成返回 |
| `q0` | 中断返回位置 | 由汇编入口/返回机制使用 |
| `q1` | 本次交给软件的 pending 掩码 | 入口用 `getq` 交给 C 分发器 |

当前链接约定：

| CPU 地址 | 用途 |
| --- | --- |
| `0x0000_0000..0x0000_00ff` | 常驻 IRQ 入口，`_irq_entry` 位于0 |
| `0x0000_0100` | `_start` 复位入口 |
| `0x0000_8000` | 初始栈顶，栈位于数据 RAM |

一次中断的路径为：

```text
外设请求 → core 选中未屏蔽请求 → 跳转0x0
   → vectors.S保存调用者寄存器（64字节）
   → irq_dispatch(q1)
   → 按位依次调用CH0、CH1、CH2、CH3
   → 恢复寄存器 → retirq返回
```

同一快照可能有多个通道，分发器使用独立 if，不能写成只处理第一个的 else-if 链。`IRQ_Count()` 统计分发入口次数，不是各通道调用次数之和。

## 4. 屏蔽、锁存与应答

### 4.1 屏蔽不是清事件

`IRQ_Disable(channel)` 只改 core 掩码，不清外设原因。`IRQ_Enable(channel)` 也不替外设应答。库维护一份 `s_masked` 软件影子，`IRQ_IsEnabled()` 读取的是该影子；直接手写 maskirq 绕过库会使影子与硬件不一致。

当前 `LATCHED_IRQ=0xffff_ffef`：

- bit3 按键为锁存脉冲，请求会由 core 保留到被处理。
- bit4 Flash 为电平源，靠外设粘滞 FLAGS 保持请求；标准 Flash_IRQ 保存现场并写 ACK 后撤销。

所以不能笼统认为“所有屏蔽期间的短脉冲都不会丢”。对于电平源，如果 handler 返回前没有消除原因，返回后仍可能再次进入。

### 4.2 初始化时机

标准 `_start` 在数据 RAM 就绪后调用 `IRQ_Init()`，随后 `Flash_Init()` 放开 CH1。应用通常只需放开自己要用的其他通道。

不要在 main 中为开启按键而再次无条件调用 IRQ_Init：它会把 Flash CH1 也重新屏蔽。该函数只清软件统计并屏蔽全部线，不清外设 FLAGS 或 core 已锁存事件。

## 5. C 库接口

| 接口 | 参数/返回 | 语义 |
| --- | --- | --- |
| `IRQ_Init()` | void | 全部屏蔽，清 `IRQ_Count` 和 `IRQ_Unhandled` 软件统计 |
| `IRQ_Enable(channel)` | channel为位号0..31 | 对应mask位清0；越界不操作 |
| `IRQ_Disable(channel)` | channel为位号0..31 | 对应mask位置1；越界不操作 |
| `IRQ_IsEnabled(channel)` | 1=库影子中放开；0=屏蔽/越界 | 不读取CSR、不清事件 |
| `IRQ_Unhandled()` | uint16_t | 未被四个通道处理的pending位历史OR，仅保留低16位，读不清 |
| `IRQ_Count()` | uint16_t | 分发入口次数，溢出回绕，读不清 |
| `irq_dispatch(pending)` | uint32_t掩码 | 由汇编入口调用，应用不用手工调用 |

`IRQ_Enable(IRQ_CH1)` 正确；`IRQ_Enable(1u << IRQ_CH1)` 会被当成位号16，含义完全不同。虽然接口允许位号0..31，分发器只有上述四个外部入口，不能据此假设所有位都有相应应用处理器。

未知位只记入软件统计，库不为它生成专用 handler 或外设 ACK；高16位还会因统计类型而被截去。

## 6. 使用示例

### 6.1 给按键提供强定义

```c
#include "IRQ.h"

static volatile uint32_t button_presses;

void IRQ_Ch0_Handler(void)
{
    ++button_presses;
}

void button_irq_start(void)
{
    /* 标准启动已完成IRQ_Init，不在这里重新屏蔽其他通道。 */
    IRQ_Enable(IRQ_CH0);
}
```

应用函数不加 weak 属性。同名强定义替换 IRQ.c 中 CH0 的 weak 空实现；CH2、CH3 同理。

### 6.2 临时屏蔽后恢复原状态

```c
uint32_t take_button_count(void)
{
    int was_enabled = IRQ_IsEnabled(IRQ_CH0);
    IRQ_Disable(IRQ_CH0);
    uint32_t count = button_presses;
    button_presses = 0u;
    if (was_enabled) IRQ_Enable(IRQ_CH0);
    return count;
}
```

不要无条件重新 Enable 原本已被上层屏蔽的通道。`volatile` 用于让主程序观察中断改动，但不是复合操作的互斥机制。

### 6.3 扩展 Flash 事件处理

CH1 已固定，不再定义 `IRQ_Ch1_Handler()` 或另一份 `Flash_IRQ()`。应用注册 `Flash_SetIRQCallback()`，只观察时返回0，真正恢复后才返回非零。接口和默认换窗策略见 [Flash 的中断章节](Flash.md#8-中断连接与标准驱动)。

## 7. handler 编写规则

处理期间 core 不嵌套进入，但 handler 仍会中断主程序。共享数据要有明确同步方式，不能把“无嵌套”当成所有读改写都原子。

Flash 忙或窗口移动时，handler 代码及调用链应常驻 UART 程序区，所需数据使用 DATA_RAM/立即数。不要在 Flash handler 中直接读取可能位于 Flash 的字符串或 const 表。默认驱动不在 IRQ 中打印日志。

掩码影子是共享状态，应用不应让多个上下文无保护地同时更改同一通道的使能策略。其他 handler 也不应中途提交 Flash 命令或重开驱动临时保护的 CH1。

## 8. 常见现象

| 现象 | 说明/排查方向 |
| --- | --- |
| 开启按键后Flash不进中断 | 是否又调用了IRQ_Init，或把位号传成掩码 |
| Flash反复进入 | 是否清了外设原因，回调是否错误声称恢复了NX |
| 无法覆盖CH1 | 这是固定Flash_IRQ设计，应用用回调，不用weak替换 |
| Unhandled出现bit1 | 收到了core内部异常类请求，不是普通Flash未命中 |
| 统计与按键次数不一致 | IRQ_Count按分发计数，不是每个来源独立计数 |

## 9. 源码依据

- [IRQ.h](IRQ.h)、[IRQ.c](IRQ.c)、[Flash.c](Flash.c)
- [vectors.S](../dxxdx_start_ld/vectors.S)、[start.S](../dxxdx_start_ld/start.S)
- [rv32top.v](../../rv32/rv32top.v)、[picorv32.v](../../rv32/picorv32/picorv32.v)
- [返回外设目录](README.md)
