/**
 * @file Flash.h
 * 外部 SPI Flash 的双窗口存储接口。
 *
 * CPU 地址 = FLASH_CPU_BASE + 芯片内字节偏移。8 MiB 全部参与地址译码，
 * 但只有两个有效的 2 KiB 窗口能直接读写；store 只改 BSRAM，不自动写芯片。
 * 窗口未命中或控制器忙时，数据 load 返回 0，store 被丢弃，并记录故障请求 IRQ。
 * 不可执行的取指返回自循环指令并请求 IRQ，由片内 handler 决定如何恢复。
 *
 * 本库同步命令在设置参数、提交和等待期间暂时屏蔽 Flash IRQ，结束后恢复原状态。
 * 其他中断/调用方仍不能交错使用命令寄存器；直接操作 MMIO 时须自行保护这段流程。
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
/* FAULT_INFO：地址是总线对齐后的完整 CPU 地址，写掩码对应32位写数据的四个字节。 */
#define FLASH_ACCESS_INSTRUCTION (1u << 0)
#define FLASH_ACCESS_WRITE       (1u << 1)
#define FLASH_ACCESS_STROBE_SHIFT 2u
/* 命令码；LOAD/CLEAR 读取 REQUEST，COMMIT 使用 ACTIVE，而 DISCARD 仅失效缓存。 */
#define FLASH_CMD_LOAD          1u
#define FLASH_CMD_COMMIT        2u
#define FLASH_CMD_DISCARD       3u
#define FLASH_CMD_CLEAR         4u
#define FLASH_CMD_READ_ID       5u

/* Flash_IRQ 的软件处理结果，与硬件 RESULT 寄存器的命令结果分开。 */
#define FLASH_IRQ_NO_ACTION       0u
#define FLASH_IRQ_READY           1u /* 等待结束后，目标已经驻留。 */
#define FLASH_IRQ_REFILLED        2u /* 已换入目标页，数据访问须由软件重试。 */
#define FLASH_IRQ_OBSERVED        3u /* 自动换窗已关闭，仅记录和通知回调。 */
#define FLASH_IRQ_CALLBACK_HANDLED 4u /* 应用回调声明已恢复本次故障。 */
#define FLASH_IRQ_BAD_ADDRESS     0x80u
#define FLASH_IRQ_NO_CLEAN_WINDOW 0x81u
#define FLASH_IRQ_EXEC_DENIED     0x82u
#define FLASH_IRQ_WAIT_TIMEOUT    0x83u
#define FLASH_IRQ_COMMAND_FAILED  0x84u
#define FLASH_IRQ_NO_WINDOW       0xffffffffu

/** 最近一次 Flash IRQ 的现场和处理结果，全部保存在 DATA_RAM。 */
typedef struct {
    uint32_t sequence;       /* 服务序号，uint32_t 回绕。 */
    uint32_t flags;          /* 入口 FLAGS，以及本次服务处理的命令事件。 */
    uint32_t address;        /* 访问故障的完整 CPU 地址；仅命令事件时可能是旧现场。 */
    uint32_t info;           /* 原始 FAULT_INFO。 */
    uint32_t write_data;     /* 原始 FAULT_DATA，失败 store 不会由驱动自动重放。 */
    uint32_t status;         /* 进入 IRQ 时的 STATUS。 */
    uint32_t command_result; /* 硬件 RESULT，须结合 BUSY 和软件 action 判断。 */
    uint32_t action;         /* FLASH_IRQ_* 软件处理结果。 */
    uint32_t window;         /* 命中/选中的窗口0或1，未选择为 FLASH_IRQ_NO_WINDOW。 */
    uint32_t irq_disabled;   /* 未恢复的取指故障导致驱动屏蔽 CH1 时为1。 */
} FlashIRQEvent;

/**
 * 自动处理结束、返回 IRQ 前调用；函数和所用数据须常驻 UART 程序区/DATA_RAM。
 * 返回非零表示应用已经恢复故障（如显式授权某条已知指令），驱动据此允许返回重试。
 * 返回0仅表示观察/未恢复。禁止把普通通知也返回1，否则可能对取指故障反复进中断。
 * event 指针只在本次回调期间有效，不可保留它；IRQ 返回后可用 GetIRQEvent 读记录。
 * 不可从回调递归调用 Flash_IRQ；入口记录会在回调结束后发布。
 */
typedef int (*FlashIRQCallback)(const FlashIRQEvent *event);

/**
 * CH1 固定入口，IRQ 分发器直接调用，无 weak 替换。
 * 快照并 ACK 入口事件；BUSY 先等待命令结束，MISS 按2 KiB对齐换入目标页。
 * 优先用无效窗口，否则轮换干净窗口；不丢弃脏数据、不自动 COMMIT、不重放失败 store。
 * 已有字节的 NX 故障不会自动授权；无法恢复的取指故障屏蔽 CH1，CPU 保持硬件自循环，
 * 由应用回调或其他恢复入口明确处理，避免无止境 IRQ 重入。
 * 已经返回0的数据 load 不会被补改，失败 store 也没有隐式完成，调用方须重新访问。
 * 本函数由 IRQ 分发器调用，应用通过配置/回调接口参与处理，不应手工模拟 IRQ 入口。
 */
void Flash_IRQ(void);
/**
 * 设置未命中/BUSY 后的自动换窗，非零开启；返回原设置。Init 默认开启。
 * 关闭时仍快照、ACK 并调用回调，供应用自己决定映射策略或进行控制器诊断。
 */
int Flash_SetIRQAutoRefill(int enabled);
/**
 * 设置自动 LOAD 的执行标记，默认0；返回原设置。只有应用明确设1后，新换入页才可执行。
 * 不追溯授权已驻留字节，不修改 ENABLEEXE，也不把一次 NX 故障当成授权理由。
 */
int Flash_SetIRQLoadExecutable(int executable);
/** 设置/移除事件回调（NULL移除），返回旧回调；固定入口始终仍是 Flash_IRQ。 */
FlashIRQCallback Flash_SetIRQCallback(FlashIRQCallback callback);
/** 一致读取最近完成的 IRQ 记录；成功1，输出NULL或尚无记录返回0，读取不清记录。 */
int Flash_GetIRQEvent(FlashIRQEvent *event);

/**
 * 检查控制器 ID/容量、读取并核对 JEDEC=EF4017，将偏移 0 和 0x800 装入窗口。
 * 窗口换入和后续 CPU 写默认不可执行，最后清标志并开启 IRQ_CH1。
 * 调用前须完成 .data/.bss 初始化和 IRQ_Init；不检查屏幕素材，也不擦写芯片。
 * 重置 IRQ 记录和回调，默认自动换窗开启、换入页不可执行；失败时 CH1 保持屏蔽。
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
