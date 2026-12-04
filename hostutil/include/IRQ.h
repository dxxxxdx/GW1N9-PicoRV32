/*
 * @file IRQ.h
 * PicoRV32 中断（hostutil 库）—— 静态分发
 *
 * 硬件侧：rv32top.v 把外设中断线拼成 32 位送进 core 的 irq 端口。core 只有
 * 一个中断入口（PROGADDR_IRQ = 0x00000000），进入时把“这次要处理哪几条线”
 * 放进 q1。vectors.S 的 _irq_entry 压好栈后，用
 *
 *     getq a0, q1          把 q1（本次 pending 掩码）放进 a0
 *     call irq_dispatch    a0 就是 C 的第一个参数
 *
 * 交给下面的 irq_dispatch()，所以分发逻辑是纯 C。
 *
 * 本文件是静态分发：CH1 固定调用 Flash.h/Flash.c 的 Flash_IRQ 强符号，
 * CH0/CH2/CH3 才提供 weak 空实现，可在应用中用同名强定义覆盖。
 *
 * 通道号 == 硬件 irq 位号。core 自己占了 3 条线，不能接外部源：
 *
 *     bit 0 = timer        bit 1 = EBREAK / 非法指令       bit 2 = 总线错误
 *
 * 所以外部通道从 bit 3 开始。
 */

#ifndef GW1NR9_RV32_FIRMWARE_IRQ_H
#define GW1NR9_RV32_FIRMWARE_IRQ_H

#include <stdint.h>

/* 参数是位号而非 (1 << 位号) 掩码；bit0..2 是 core 内部中断。 */
#define IRQ_CH0     3u /* 当前接消抖按键脉冲，core 锁存。 */
#define IRQ_CH1     4u /* 当前接 Flash 故障，电平触发，handler 须写 Flash ACK。 */
#define IRQ_CH2     5u /* 预留；当前顶层未接外部源。 */
#define IRQ_CH3     6u /* 预留；当前顶层未接外部源。 */

/*
 * CH0/CH2/CH3 的处理函数，可在自己的 .c 里定义同名函数覆盖库里的空实现。
 * CH1 的固定入口由 Flash.h 声明，应用通过 Flash 的事件回调补充处理策略。
 *
 * 注意：这里故意不写 __attribute__((weak))。如果头文件的声明带了 weak，你包含
 * 头文件后写的定义也会继承成 weak，于是和库里的空实现变成两个 weak 抢符号，
 * 谁赢取决于链接顺序——处理函数可能根本不执行。weak 只写在 IRQ.c 的定义处。
 *
 * 处理函数运行在 core 的 irq_active 保护下，不会嵌套。与主程序共享的数据仍需
 * 正确使用 volatile/同步，读改写操作也不会因为禁止嵌套就自动变成原子操作。
 * Flash handler 及其数据不能依赖正在忙碌或未驻留窗口中的 Flash 内容。
 */
void IRQ_Ch0_Handler(void);
void IRQ_Ch2_Handler(void);
void IRQ_Ch3_Handler(void);

/** 屏蔽 core 的全部 32 条线并清零软件统计；不清外设状态或 core 已锁存的事件。 */
void IRQ_Init(void);

/*
 * 放开 / 屏蔽单条线，channel 是 0..31 位号（通常使用 IRQ_CHn），越界则不操作。
 * Enable 不清外设原因，Disable 不等于 ACK；两者只更新 core irq_mask 的对应位。
 * 屏蔽期间是否保留事件由 LATCHED_IRQ 和外设决定：按键脉冲会锁存；Flash 为
 * 电平源，靠外设粘滞 FLAGS 持续请求，显式 ACK 后撤销，不能假定任意短脉冲都保留。
 * 软件维护共享掩码影子，主程序和 handler 不应无保护地交错修改。
 */
void IRQ_Enable(uint16_t channel);
void IRQ_Disable(uint16_t channel);
/** 读取库维护的掩码影子，channel=0..31，已放开返回1；被屏蔽/越界返回0。 */
int IRQ_IsEnabled(uint16_t channel);

/*
 * 调试用：累计出现过的、不属于这 4 个通道的 pending 位，也就是 core 内部的
 * bit 0/1/2 以及没用到的线。返回值仅保留低 16 位；0x02 表示收到 bit1。
 * 未知位只被记录，不调用 handler，也不替外设 ACK；IRQ_Init 清除此记录。
 */
uint16_t IRQ_Unhandled(void);

/** 进入分发函数的累计次数，非各通道之和；uint16_t 溢出回绕，IRQ_Init 清零。 */
uint16_t IRQ_Count(void);

/** 由 vectors.S 传入 q1 的本次 pending 掩码；依次处理 CH0..CH3 中所有置位项。 */
void irq_dispatch(uint32_t pending);

#endif //GW1NR9_RV32_FIRMWARE_IRQ_H
