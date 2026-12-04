/**
 * @file Flash.h
 * 外部 SPI Flash 的双窗口存储接口。
 *
 * CPU 地址 = FLASH_CPU_BASE + 芯片内字节偏移。8 MiB 全部参与地址译码，
 * 但只有两个有效的 2 KiB 窗口能直接读写；store 只改 BSRAM，不自动写芯片。
 * 窗口未命中或控制器忙时，数据 load 返回 0，store 被丢弃，并记录故障请求 IRQ。
 * 不可执行的取指返回自循环指令并请求 IRQ，由片内 handler 决定如何恢复。
 *
 * 本库的命令接口同步等待完成，不可由主程序和中断交错使用同一组配置寄存器。
 * Flash 忙时，代码、中断入口及所需数据必须驻留 UART 程序区或 DATA_RAM。
 */
#ifndef GW1NR9_FLASH_H
#define GW1NR9_FLASH_H
#include <stdint.h>

/* 区分完整 CPU 地址、芯片内偏移和窗口编号；下列操作函数的 offset 均为芯片偏移。 */
#define FLASH_CPU_BASE          0x10000000u
#define FLASH_CAPACITY          0x00800000u
#define FLASH_WINDOW_BYTES      2048u
#define FLASH_CFG_BASE          0x03006000u
#define FLASH_REG(offset) (*(volatile uint32_t *)(uintptr_t)(FLASH_CFG_BASE + (offset)))
/* 32 位 MMIO 寄存器；R=只读，W=只写，RW=可读写。读只写项返回 0。 */
#define FLASH_ID_REG            FLASH_REG(0x00) /* R：控制器标识 FLS1。 */
#define FLASH_STATUS_REG        FLASH_REG(0x04) /* R：[4:0]忙；[6:5]有效；[8:7]脏。 */
#define FLASH_COMMAND_REG       FLASH_REG(0x08) /* W：提交 FLASH_CMD_*，作用于 WINDOW。 */
#define FLASH_WINDOW_REG        FLASH_REG(0x0c) /* RW：后续命令选择窗口 0 或 1。 */
#define FLASH_REQUEST0_REG      FLASH_REG(0x10) /* RW：窗口 0 下次 LOAD/CLEAR 的偏移。 */
#define FLASH_REQUEST1_REG      FLASH_REG(0x14) /* RW：窗口 1 下次 LOAD/CLEAR 的偏移。 */
#define FLASH_ACTIVE0_REG       FLASH_REG(0x18) /* R：窗口 0 当前驻留偏移，须配合 VALID。 */
#define FLASH_ACTIVE1_REG       FLASH_REG(0x1c) /* R：窗口 1 当前驻留偏移，须配合 VALID。 */
#define FLASH_WINDOWS_REG       FLASH_REG(0x20) /* R：[1:0]VALID，[3:2]DIRTY。 */
#define FLASH_ENABLEEXE_REG     FLASH_REG(0x24) /* RW：后续 CPU store 所写字节的执行标记。 */
#define FLASH_FLAGS_REG         FLASH_REG(0x28) /* R：故障/完成粘滞位，读取不清除。 */
#define FLASH_ACK_REG           FLASH_REG(0x2c) /* W：对应位写 1 清零，写 0 保留。 */
#define FLASH_FAULT_ADDR_REG    FLASH_REG(0x30) /* R：首个未清除访问故障的完整 CPU 地址。 */
#define FLASH_FAULT_INFO_REG    FLASH_REG(0x34) /* R：bit0取指，bit1写，[5:2]写字节掩码。 */
#define FLASH_FAULT_DATA_REG    FLASH_REG(0x38) /* R：该次访问的 CPU 写数据。 */
#define FLASH_RESULT_REG        FLASH_REG(0x3c) /* R：最近命令结果；0成功，见下方说明。 */
#define FLASH_LOAD_EXE_REG      FLASH_REG(0x40) /* RW：后续 LOAD 换入字节的执行标记。 */
#define FLASH_JEDEC_REG         FLASH_REG(0x44) /* R：READ_ID 结果，低24位厂商/类型/容量。 */
#define FLASH_IRQ_ENABLE_REG    FLASH_REG(0x48) /* RW：[3:0]故障 IRQ 使能；复位为 0x0f。 */
#define FLASH_CAPACITY_REG      FLASH_REG(0x4c) /* R：硬件支持的芯片容量，单位字节。 */
/* RESULT：1=忙/CPU访问冲突，2=非法命令或窗口条件不满足，3=硬件超时，
 * 4=写使能 WEL 未置位，5=整扇区写后校验不一致。DONE 不等于 RESULT 成功。 */
#define FLASH_MAGIC             0x464c5331u
/* STATUS：BUSY 表示有命令在进行，低四位区分当前阶段；软件超时不取消命令。 */
#define FLASH_BUSY_OTHER        (1u << 0)
#define FLASH_BUSY_READ         (1u << 1)
#define FLASH_BUSY_ERASE        (1u << 2)
#define FLASH_BUSY_PROGRAM      (1u << 3)
#define FLASH_BUSY              (1u << 4)
/* FLAGS/ACK：故障接 core bit4（IRQ_CH1），须由软件显式 ACK。
 * DONE 可轮询/清除，当前 IRQ_ENABLE 只支持低四个故障位，不支持 DONE IRQ。 */
#define FLASH_FAULT_MISS        (1u << 0)
#define FLASH_FAULT_BUSY        (1u << 1)
#define FLASH_FAULT_EXEC        (1u << 2)
#define FLASH_FAULT_COMMAND     (1u << 3)
#define FLASH_DONE              (1u << 4)
/* 命令码；LOAD/CLEAR 读取 REQUEST，COMMIT 使用 ACTIVE，而 DISCARD 仅失效缓存。 */
#define FLASH_CMD_LOAD          1u
#define FLASH_CMD_COMMIT        2u
#define FLASH_CMD_DISCARD       3u
#define FLASH_CMD_CLEAR         4u
#define FLASH_CMD_READ_ID       5u

/**
 * 检查控制器 ID/容量、读取并核对 JEDEC=EF4017，将偏移 0 和 0x800 装入窗口。
 * 窗口换入和后续 CPU 写默认不可执行，最后清标志并开启 IRQ_CH1。
 * 调用前须完成 .data/.bss 初始化和 IRQ_Init；不检查屏幕素材，也不擦写芯片。
 * @return 1=初始化成功；0=接口、芯片 ID、命令或窗口装载失败。
 */
int Flash_Init(void);
/**
 * 等待 BUSY 清零，再检查 RESULT。不清 FLAGS，也不提交新命令。
 * @param pollLimit 允许等待的忙轮询次数，非毫秒；0 只允许立即完成。
 * @return 1=当前命令结束且 RESULT=0；0=软件等待超限或硬件报告失败。
 * 返回 0 不代表芯片已空闲；继续操作前应检查 STATUS。
 */
int Flash_Wait(uint32_t pollLimit);
/**
 * 将芯片中一段完整 2 KiB 数据装入指定窗口，并同步等待完成。
 * @param window 0 或 1。
 * @param offset 小于 FLASH_CAPACITY 且按 2 KiB 对齐的芯片内字节偏移。
 * @param executable 非零使本次换入的所有字节可执行，不修改 ENABLEEXE。
 * @return 1=成功；0=参数错误、忙、脏窗口未处理、与另一有效窗口重叠或命令失败。
 * 成功后窗口有效且不脏；LOAD 不自动丢弃当前脏数据，先 COMMIT 或 DISCARD。
 */
int Flash_Load(unsigned window, uint32_t offset, int executable);
/**
 * 将指定偏移映射成填满 0xff 的有效、脏、不可执行窗口，不读取/擦除物理 Flash。
 * window/offset 与 Load 相同；同样拒绝覆盖脏窗口或与另一有效窗口重叠。
 * @return 1=缓存准备完成；0=参数、状态或命令失败。
 */
int Flash_Clear(unsigned window, uint32_t offset);
/**
 * 以 window（0/1）的有效 2 KiB 缓存提交一次物理擦写，并等待整扇区校验完成。
 * 命令接受时另一窗口立即失效，连同其脏修改一起丢弃。硬件从芯片保留扇区
 * 另一半，擦除 4 KiB，再按 256 字节页重新编程整个扇区；成功后源窗口清脏。
 * @return 1=提交并校验成功；0=无效窗口、忙、超时或擦写/校验失败。
 */
int Flash_Commit(unsigned window);
/** 令窗口 0/1 失效并清脏，不写芯片；成功返回 1，参数错误/忙/失败返回 0。 */
int Flash_Discard(unsigned window);
/** 设置后续 CPU store 所写字节的执行标记；非零允许执行，不追溯修改已有字节。 */
void Flash_SetWriteExecutable(int enabled);
/** 返回 FLAGS 原值；可重复读取，所有粘滞位都保持到显式 ACK。 */
uint32_t Flash_Flags(void);
/** 将 mask 的低五位写入 ACK，逐位清除相应标志；不会修改 IRQ_ENABLE。 */
void Flash_Acknowledge(uint32_t mask);
#endif
