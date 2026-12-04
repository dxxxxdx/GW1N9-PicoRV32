/* 同步命令封装和固定 Flash IRQ 服务。所有代码常驻 UART 程序区，状态在 DATA_RAM。
 * 同步命令保护自己的寄存器设置与结果读取，防止 Flash_IRQ 在中途改写共享参数。 */
#include "Flash.h"
#include "IRQ.h"
/* 每个同步命令的 CPU 轮询预算，不是 SPI 周期数，也不是固定墙钟时间。 */
#define FLASH_POLL_LIMIT 4000000u
#define FLASH_EVENT_MASK 0x1fu
#define FLASH_ACCESS_FAULTS (FLASH_FAULT_MISS | FLASH_FAULT_BUSY | FLASH_FAULT_EXEC)

static volatile int s_irq_auto_refill = 1;
static volatile int s_irq_load_executable;
static FlashIRQCallback volatile s_irq_callback;
static volatile FlashIRQEvent s_irq_event;
static volatile uint32_t s_irq_sequence;
static volatile int s_irq_seen;
static unsigned s_next_window;

/* 只保护 CH1，退出时保留调用前的使能状态，支持 Wait 被同步命令嵌套调用。
 * IRQ 的其他通道不受影响，其他 handler 不得同时提交 Flash 命令。 */
static int mask_flash_irq(void)
{
    int enabled = IRQ_IsEnabled(IRQ_CH1);
    IRQ_Disable(IRQ_CH1);
    return enabled;
}

static void restore_flash_irq(int enabled)
{
    if (enabled) IRQ_Enable(IRQ_CH1);
}

/* 显式逐字段复制，不依赖外部 memcpy 或任何只读查找表。 */
static void copy_irq_event(volatile FlashIRQEvent *to,
                           const volatile FlashIRQEvent *from)
{
    to->sequence = from->sequence;
    to->flags = from->flags;
    to->address = from->address;
    to->info = from->info;
    to->write_data = from->write_data;
    to->status = from->status;
    to->command_result = from->command_result;
    to->action = from->action;
    to->window = from->window;
    to->irq_disabled = from->irq_disabled;
}

int Flash_SetIRQAutoRefill(int enabled)
{
    int irq_enabled = mask_flash_irq();
    int previous = s_irq_auto_refill;
    s_irq_auto_refill = enabled != 0;
    restore_flash_irq(irq_enabled);
    return previous;
}

int Flash_SetIRQLoadExecutable(int executable)
{
    int irq_enabled = mask_flash_irq();
    int previous = s_irq_load_executable;
    s_irq_load_executable = executable != 0;
    restore_flash_irq(irq_enabled);
    return previous;
}

FlashIRQCallback Flash_SetIRQCallback(FlashIRQCallback callback)
{
    int irq_enabled = mask_flash_irq();
    FlashIRQCallback previous = s_irq_callback;
    s_irq_callback = callback;
    restore_flash_irq(irq_enabled);
    return previous;
}

int Flash_GetIRQEvent(FlashIRQEvent *event)
{
    int irq_enabled, available;
    if (event == 0) return 0;
    irq_enabled = mask_flash_irq();
    available = s_irq_seen;
    if (available) copy_irq_event(event, &s_irq_event);
    restore_flash_irq(irq_enabled);
    return available;
}

/* FLAGS 为只读粘滞状态，必须另写 ACK；ENABLEEXE 仅影响后续 CPU 写入。 */
uint32_t Flash_Flags(void) { return FLASH_FLAGS_REG; }
void Flash_Acknowledge(uint32_t mask) { FLASH_ACK_REG = mask & 0x1fu; }
void Flash_SetWriteExecutable(int enabled) { FLASH_ENABLEEXE_REG = enabled != 0; }

int Flash_Wait(uint32_t pollLimit)
{
    int irq_enabled = mask_flash_irq();
    int ok = 0;
    /* 只有 BUSY 结束后 RESULT 才能作为本次完成结果；软件超时不停止硬件。 */
    while (FLASH_STATUS_REG & FLASH_BUSY) {
        if (pollLimit-- == 0u) goto done;
    }
    ok = FLASH_RESULT_REG == 0u;
done:
    /* 先保存结果再放开中断，避免 handler 的后续 LOAD 覆盖这次命令的 RESULT。 */
    restore_flash_irq(irq_enabled);
    return ok;
}

/* 所有窗口命令共用 WINDOW 寄存器，只在控制器空闲时允许改变选择。 */
static int select_window(unsigned window)
{
    if (window > 1u || (FLASH_STATUS_REG & FLASH_BUSY)) return 0;
    FLASH_WINDOW_REG = window;
    return 1;
}

/* 先验证完整偏移再写寄存器，避免把越界地址截低位后映射到错误区域。
 * 脏窗口及重叠映射由硬件在接收 LOAD/CLEAR 时再次检查。 */
static int set_request(unsigned window, uint32_t offset)
{
    if (offset >= FLASH_CAPACITY || (offset & (FLASH_WINDOW_BYTES - 1u)) ||
        !select_window(window)) return 0;
    if (window) FLASH_REQUEST1_REG = offset;
    else FLASH_REQUEST0_REG = offset;
    return 1;
}

int Flash_Load(unsigned window, uint32_t offset, int executable)
{
    int irq_enabled = mask_flash_irq();
    int ok = 0;
    if (set_request(window, offset)) {
        /* LOAD_EXE 与 CPU store 使用的 ENABLEEXE 分开。 */
        FLASH_LOAD_EXE_REG = executable != 0;
        FLASH_COMMAND_REG = FLASH_CMD_LOAD;
        ok = Flash_Wait(FLASH_POLL_LIMIT);
    }
    restore_flash_irq(irq_enabled);
    return ok;
}

int Flash_Clear(unsigned window, uint32_t offset)
{
    int irq_enabled = mask_flash_irq();
    int ok = 0;
    if (set_request(window, offset)) {
        /* CLEAR 只建空白缓存，后续显式 COMMIT 才会真正擦写芯片。 */
        FLASH_COMMAND_REG = FLASH_CMD_CLEAR;
        ok = Flash_Wait(FLASH_POLL_LIMIT);
    }
    restore_flash_irq(irq_enabled);
    return ok;
}

int Flash_Commit(unsigned window)
{
    int irq_enabled = mask_flash_irq();
    int ok = 0;
    if (select_window(window)) {
        /* 使用 ACTIVE 地址；另一窗口从命令接受时起就不能再访问或回写。 */
        FLASH_COMMAND_REG = FLASH_CMD_COMMIT;
        ok = Flash_Wait(FLASH_POLL_LIMIT);
    }
    restore_flash_irq(irq_enabled);
    return ok;
}

int Flash_Discard(unsigned window)
{
    int irq_enabled = mask_flash_irq();
    int ok = 0;
    if (select_window(window)) {
        /* 丢弃修改必须由应用明确选择，默认 IRQ 服务不会做这一步。 */
        FLASH_COMMAND_REG = FLASH_CMD_DISCARD;
        ok = Flash_Wait(FLASH_POLL_LIMIT);
    }
    restore_flash_irq(irq_enabled);
    return ok;
}

int Flash_Init(void)
{
    IRQ_Disable(IRQ_CH1);
    s_irq_auto_refill = 1;
    s_irq_load_executable = 0;
    s_irq_callback = 0;
    s_irq_sequence = 0;
    s_irq_seen = 0;
    s_next_window = 0;
    /* 固定匹配当前硬件协议和 EF4017 芯片，接口不符时不继续发送命令。 */
    if (FLASH_ID_REG != FLASH_MAGIC || FLASH_CAPACITY_REG != FLASH_CAPACITY)
        return 0;
    Flash_Acknowledge(0x1fu);
    FLASH_ENABLEEXE_REG = 0;
    FLASH_COMMAND_REG = FLASH_CMD_READ_ID;
    if (!Flash_Wait(FLASH_POLL_LIMIT) || FLASH_JEDEC_REG != 0x00ef4017u)
        return 0;
    /* 启动常量只作数据读取，两个窗口共覆盖偏移 0..0xfff。
     * 更远的素材由软件显式换窗；初始化不验证 Flash 内是否已经烧入素材。 */
    if (!Flash_Load(0u, 0u, 0) || !Flash_Load(1u, FLASH_WINDOW_BYTES, 0))
        return 0;
    Flash_Acknowledge(0x1fu);
    /* core bit4 为电平中断，分发器固定进入下面的 Flash_IRQ。 */
    IRQ_Enable(IRQ_CH1);
    return 1;
}

/* 先用空窗口；都有效时只轮换干净窗口。绝不隐式提交/丢弃应用的脏修改。 */
static unsigned choose_irq_window(uint32_t windows)
{
    unsigned i, window;
    for (i = 0; i < 2u; ++i) {
        window = (s_next_window + i) & 1u;
        if (!(windows & ((1u << window) | (1u << (window + 2u)))))
            return window;
    }
    for (i = 0; i < 2u; ++i) {
        window = (s_next_window + i) & 1u;
        if (!(windows & (1u << (window + 2u)))) return window;
    }
    return FLASH_IRQ_NO_WINDOW;
}

/* 服务自己等待/发起的命令时，保存完成或失败原因，再只清这些命令事件。
 * 不在函数末尾盲目重写入口 ACK 掩码，以免吞掉处理中后来出现的新故障。 */
static void collect_irq_command(FlashIRQEvent *event)
{
    uint32_t flags = Flash_Flags() & (FLASH_DONE | FLASH_FAULT_COMMAND);
    event->flags |= flags;
    event->command_result = FLASH_RESULT_REG;
    Flash_Acknowledge(flags);
}

static void service_irq_access(FlashIRQEvent *event)
{
    uint32_t offset, page, windows, selected, request0, request1, load_executable;
    unsigned window;
    int ok;

    if (!s_irq_auto_refill) {
        event->action = FLASH_IRQ_OBSERVED;
        return;
    }
    if (event->address < FLASH_CPU_BASE ||
        event->address - FLASH_CPU_BASE >= FLASH_CAPACITY) {
        event->action = FLASH_IRQ_BAD_ADDRESS;
        return;
    }

    /* BUSY 故障可能来自 LOAD/COMMIT；必须等它结束后重新检查实际驻留状态。
     * 软件等待超限不等于硬件已停止，因此超限时不继续提交新的换窗命令。 */
    if (FLASH_STATUS_REG & FLASH_BUSY) {
        ok = Flash_Wait(FLASH_POLL_LIMIT);
        collect_irq_command(event);
        if (!ok) {
            event->action = (FLASH_STATUS_REG & FLASH_BUSY) ?
                FLASH_IRQ_WAIT_TIMEOUT : FLASH_IRQ_COMMAND_FAILED;
            return;
        }
    }

    offset = event->address - FLASH_CPU_BASE;
    page = offset & ~(FLASH_WINDOW_BYTES - 1u);
    windows = FLASH_WINDOWS_REG;
    if ((windows & 1u) && FLASH_ACTIVE0_REG == page) {
        event->window = 0u;
        event->action = FLASH_IRQ_READY;
        return;
    }
    if ((windows & 2u) && FLASH_ACTIVE1_REG == page) {
        event->window = 1u;
        event->action = FLASH_IRQ_READY;
        return;
    }
    window = choose_irq_window(windows);
    if (window == FLASH_IRQ_NO_WINDOW) {
        event->action = FLASH_IRQ_NO_CLEAN_WINDOW;
        return;
    }
    event->window = window;

    /* 换入使用自己的参数快照，结束后还原应用暂存的请求寄存器。
     * ACTIVE/VALID 是本次换窗的实际结果，不恢复；ENABLEEXE 从始至终不动。 */
    selected = FLASH_WINDOW_REG;
    request0 = FLASH_REQUEST0_REG;
    request1 = FLASH_REQUEST1_REG;
    load_executable = FLASH_LOAD_EXE_REG;
    ok = Flash_Load(window, page, s_irq_load_executable);
    collect_irq_command(event);
    FLASH_REQUEST0_REG = request0;
    FLASH_REQUEST1_REG = request1;
    FLASH_LOAD_EXE_REG = load_executable;
    FLASH_WINDOW_REG = selected;
    if (!ok) {
        event->action = (FLASH_STATUS_REG & FLASH_BUSY) ?
            FLASH_IRQ_WAIT_TIMEOUT : FLASH_IRQ_COMMAND_FAILED;
        return;
    }
    s_next_window = window ^ 1u;
    event->action = ((event->info & FLASH_ACCESS_INSTRUCTION) &&
                     !s_irq_load_executable) ?
        FLASH_IRQ_EXEC_DENIED : FLASH_IRQ_REFILLED;
}

void Flash_IRQ(void)
{
    static FlashIRQEvent event;
    FlashIRQCallback callback;
    uint32_t flags = Flash_Flags() & FLASH_EVENT_MASK;
    if (flags == 0u) return;

    event.sequence = ++s_irq_sequence;
    event.flags = flags;
    event.address = FLASH_FAULT_ADDR_REG;
    event.info = FLASH_FAULT_INFO_REG;
    event.write_data = FLASH_FAULT_DATA_REG;
    event.status = FLASH_STATUS_REG;
    event.command_result = FLASH_RESULT_REG;
    event.action = FLASH_IRQ_NO_ACTION;
    event.window = FLASH_IRQ_NO_WINDOW;
    event.irq_disabled = 0u;

    /* 先完整保存现场再 ACK，后来的命令错误另行采集，避免把新事件一并清掉。 */
    Flash_Acknowledge(flags);
    if (flags & FLASH_FAULT_COMMAND)
        event.action = FLASH_IRQ_COMMAND_FAILED;
    else if (flags & FLASH_FAULT_EXEC)
        event.action = FLASH_IRQ_EXEC_DENIED;
    else if (flags & (FLASH_FAULT_MISS | FLASH_FAULT_BUSY))
        service_irq_access(&event);

    /* 回调只扩展应用策略，不能替换固定 IRQ 入口。标准驱动不含测试指令常量。 */
    callback = s_irq_callback;
    if (callback != 0 && callback(&event))
        event.action = FLASH_IRQ_CALLBACK_HANDLED;

    if ((event.flags & FLASH_ACCESS_FAULTS) &&
        (event.info & FLASH_ACCESS_INSTRUCTION) &&
        event.action != FLASH_IRQ_READY && event.action != FLASH_IRQ_REFILLED &&
        event.action != FLASH_IRQ_CALLBACK_HANDLED) {
        /* 未恢复的取指会再次执行硬件自循环；屏蔽 CH1，保留记录供应用恢复。
         * 这不会授予执行权限，也不会把取指故障伪装成成功。 */
        IRQ_Disable(IRQ_CH1);
        event.irq_disabled = 1u;
    }
    copy_irq_event(&s_irq_event, &event);
    s_irq_seen = 1;
}
