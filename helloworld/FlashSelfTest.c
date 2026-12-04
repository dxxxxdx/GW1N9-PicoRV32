#include "FlashSelfTest.h"
#include "Flash.h"
#include "IRQ.h"
#include "UART.h"
#include "FirmwareLog.h"

#define TEST_SECTOR       (FLASH_CAPACITY - 4096u)
#define TEST_JIT_ADDRESS  (FLASH_CPU_BASE + TEST_SECTOR + 256u)
#define POLL_LIMIT        4000000u
#define FAULT_MASK        0x0fu
#define ALL_FLAGS         0x1fu
#define VALID0           (1u << 0)
#define VALID1           (1u << 1)
#define DIRTY0           (1u << 2)
#define DIRTY1           (1u << 3)

/* This optional screen-assets marker is checked only after the hardware tests.
 * An erased Flash is a valid test target and requires no preloaded data.
 * All diagnostic strings and captured results live in DATA_RAM. */
static const uint32_t signature[4] = {
    0x46535431u, 0x89abcdefu, 0x13579bdfu, 0x2468ace0u
};
static uint32_t original_sector[1024];
static unsigned passed, failed;
static volatile uint32_t irq_count, irq_flags, irq_address, irq_info;
static volatile uint32_t executable_address, repaired;
static volatile uint32_t original_readback[9];

/* These are intentionally writable .data, copied into DATA_RAM by startup.
 * Diagnostics must work before Flash contains assets, while its windows move,
 * and while it is busy. Game assets and all actual .rodata remain in Flash. */
static char text_prefix[] = "[FLASH] ";
static char text_begin[] = "[FLASH] BEGIN ";
static char text_pass[] = " PASS ";
static char text_fail[] = " FAIL ";
static char text_diag[] = "[FLASH] DIAG ";
static char text_boot_fail[] = "[FLASH] BOOT FAIL ";
static char text_done[] = "[FLASH] DONE p=";
static char text_failed[] = " f=";
static char text_restored[] = " r=";
static char text_skip[] = "[FLASH] DISPLAY SKIP NO ASSETS\r\n";
static char text_space[] = " ";
static char text_equals[] = "=";
static char text_newline[] = "\r\n";
static char diagnostic_names[][24] = {
    "data_ram", "write_zero", "write_ones", "write_55", "write_AA",
    "after_sw", "after_sb", "after_sh", "byte_zero", "next_word",
    "other_window", "window_flags", "first_read", "second_read",
    "first_byte", "flags_before_reload", "check_before_reload",
    "irq_before_reload", "saved_after_reload", "flash_after_reload",
    "irq_after_reload"
};

static int constants_match(void)
{
    volatile const uint32_t *words = signature;
    return words[0] == 0x46535431u && words[1] == 0x89abcdefu &&
           words[2] == 0x13579bdfu && words[3] == 0x2468ace0u;
}

static void result(unsigned number, int ok, uint32_t value)
{
    FIRMWARE_LOG(
        UART_CStr(text_prefix);
        UART_UInt(number);
        UART_CStr(ok ? text_pass : text_fail);
        UART_Hex32(value);
        UART_CStr(text_newline)
    );
    if (ok) ++passed;
    else ++failed;
}

static uint32_t checksum(const uint32_t *words, unsigned count)
{
    uint32_t hash = 0x6d2b79f5u;
    unsigned i;
    for (i = 0; i < count; ++i)
        hash = ((hash << 5) | (hash >> 27)) ^ words[i];
    return hash;
}

static volatile uint32_t *sector_words(void)
{
    return (volatile uint32_t *)(uintptr_t)(FLASH_CPU_BASE + TEST_SECTOR);
}

static uint32_t pattern(unsigned index)
{
    return 0xa55ac33cu ^ ((uint32_t)index << 16) ^ index;
}

static void diagnose_word(unsigned step, uint32_t value)
{
    FIRMWARE_LOG(
        UART_CStr(text_diag);
        UART_UInt(step);
        UART_CStr(text_space);
        UART_CStr(diagnostic_names[step]);
        UART_CStr(text_equals);
        UART_Hex32(value);
        UART_CStr(text_newline)
    );
}

static void diagnose_window_writes(void)
{
    volatile uint32_t *memory = sector_words();
    volatile uint32_t ordinary_ram = 0x11223344u;
    Flash_SetWriteExecutable(0);
    diagnose_word(0u, ordinary_ram);
    memory[0] = 0u;
    diagnose_word(1u, memory[0]);
    memory[0] = 0xffffffffu;
    diagnose_word(2u, memory[0]);
    memory[0] = 0x55555555u;
    diagnose_word(3u, memory[0]);
    memory[0] = 0xaaaaaaaau;
    diagnose_word(4u, memory[0]);
    memory[0] = 0x11223344u;
    diagnose_word(5u, memory[0]);
    ((volatile uint8_t *)memory)[1] = 0x7fu;
    diagnose_word(6u, memory[0]);
    ((volatile uint16_t *)memory)[1] = 0xa1eeu;
    diagnose_word(7u, memory[0]);
    diagnose_word(8u, ((volatile uint8_t *)memory)[0]);
    memory[1] = 0x12345678u;
    diagnose_word(9u, memory[1]);
    memory[512] = 0x12345678u;
    diagnose_word(10u, memory[512]);
    diagnose_word(11u, FLASH_WINDOWS_REG);
    for (unsigned i = 0; i < 9u; ++i)
        diagnose_word(12u + i, original_readback[i]);
    /* Diagnostics change cache only. finish discards both dirty windows. */
}

/* 自检通过标准 Flash_IRQ 的回调观察事件，不再定义或覆盖 CH1 中断入口。
 * 仅测试7对已知的两条 JIT 指令作显式授权；这不是驱动的默认 NX 策略。 */
static int selftest_flash_event(const FlashIRQEvent *event)
{
    uint32_t flags = event->flags;
    uint32_t address = event->address;
    int handled = 0;
    irq_flags = flags;
    irq_address = address;
    irq_info = event->info;
    if ((flags & FLASH_FAULT_EXEC) && executable_address != 0u &&
        (address == executable_address || address == executable_address + 4u) &&
        !(FLASH_STATUS_REG & FLASH_BUSY)) {
        uint32_t old_policy = FLASH_ENABLEEXE_REG;
        Flash_SetWriteExecutable(1);
        *(volatile uint32_t *)(uintptr_t)address =
            address == executable_address ? 0x02a00513u : 0x00008067u;
        Flash_SetWriteExecutable(old_policy != 0u);
        ++repaired;
        handled = 1;
    }
    /* 事件已由固定驱动快照和 ACK；返回1只表示上面的已知取指确实已恢复。 */
    ++irq_count;
    return handled;
}

static int wait_irq(uint32_t previous)
{
    uint32_t remaining = POLL_LIMIT;
    while (irq_count == previous && remaining != 0u) --remaining;
    return irq_count == previous + 1u;
}

static int wait_command(uint32_t *observed_busy)
{
    uint32_t remaining = POLL_LIMIT;
    do {
        uint32_t status = FLASH_STATUS_REG;
        *observed_busy |= status;
        if (!(status & FLASH_BUSY)) return FLASH_RESULT_REG == 0u;
    } while (--remaining != 0u);
    return 0;
}

static int map_sector(void)
{
    return Flash_Discard(0u) && Flash_Discard(1u) &&
           Flash_Load(0u, TEST_SECTOR, 0) &&
           Flash_Load(1u, TEST_SECTOR + FLASH_WINDOW_BYTES, 0);
}

static int restore_sector(void)
{
    unsigned window, i;
    volatile uint32_t *memory = sector_words();
    /* Restore both halves independently, including recovery from a failed
     * test commit which could have modified any part of the erased sector. */
    for (window = 0; window < 2u; ++window) {
        if (!Flash_Discard(window) ||
            !Flash_Clear(window, TEST_SECTOR + window * FLASH_WINDOW_BYTES))
            return 0;
        for (i = 0; i < 512u; ++i)
            memory[window * 512u + i] = original_sector[window * 512u + i];
        if (!Flash_Commit(window)) return 0;
    }
    if (!Flash_Load(0u, TEST_SECTOR, 0)) return 0;
    for (i = 0; i < 1024u; ++i)
        if (memory[i] != original_sector[i]) return 0;
    return 1;
}

static int restore_constants(void)
{
    return Flash_Discard(0u) && Flash_Discard(1u) &&
           Flash_Load(0u, 0u, 0) && Flash_Load(1u, FLASH_WINDOW_BYTES, 0);
}

void FlashSelfTest_BootFailure(void)
{
    /* MMIO identity, chip identity, live state, then the last command result. */
    FIRMWARE_LOG(
        UART_CStr(text_boot_fail);
        UART_Hex32(FLASH_ID_REG); UART_CStr(text_space);
        UART_Hex32(FLASH_JEDEC_REG); UART_CStr(text_space);
        UART_Hex32(FLASH_STATUS_REG); UART_CStr(text_space);
        UART_Hex32(FLASH_RESULT_REG); UART_CStr(text_newline)
    );
}

int FlashSelfTest_Run(void)
{
    volatile uint32_t *memory = sector_words();
    uint32_t saved_crc, value, first_flags, previous, seen, code_value;
    unsigned i;
    int ok, touched_flash = 0, windows_ok, assets_ok = 0, prerequisites_ok = 0;
    int previous_auto_refill;
    FlashIRQCallback previous_callback;
    passed = failed = 0;
    irq_count = irq_flags = irq_address = irq_info = 0;
    executable_address = repaired = 0;
    IRQ_Init();
    /* 原有控制器测试需要自己掌握窗口，暂时只观察事件，不让缺页测试换掉备份页。
     * 固定 Flash_IRQ 仍负责快照/ACK，退出时恢复应用策略。 */
    previous_auto_refill = Flash_SetIRQAutoRefill(0);
    previous_callback = Flash_SetIRQCallback(selftest_flash_event);
    Flash_Acknowledge(ALL_FLAGS);
    IRQ_Enable(IRQ_CH1);
    FIRMWARE_LOG(
        UART_CStr(text_begin);
        UART_Hex32(TEST_SECTOR);
        UART_CStr(text_newline)
    );

    /* 1. 只核对控制器接口、容量和芯片 ID；空白 Flash 也必须能通过。
     * 屏幕素材留到全部硬件测试完成后检查，不作为自检前提。 */
    ok = FLASH_ID_REG == FLASH_MAGIC && FLASH_CAPACITY_REG == FLASH_CAPACITY &&
         FLASH_JEDEC_REG == 0x00ef4017u;
    result(1u, ok, FLASH_JEDEC_REG);
    if (!ok) goto finish;
    prerequisites_ok = 1;

    /* 2. 两个窗口分别装入最后扇区的上下半区，将完整 4 KiB 备份到 RAM。
     * 后面的擦写测试结束后，要用这份备份恢复原始内容。 */
    ok = map_sector();
    if (ok) {
        for (i = 0; i < 1024u; ++i) original_sector[i] = memory[i];
        ok = FLASH_ACTIVE0_REG == TEST_SECTOR &&
             FLASH_ACTIVE1_REG == TEST_SECTOR + FLASH_WINDOW_BYTES &&
             (FLASH_WINDOWS_REG & (VALID0 | VALID1)) == (VALID0 | VALID1);
    }
    saved_crc = checksum(original_sector, 1024u);
    result(2u, ok, saved_crc);
    if (!ok) goto finish;

    /* 3. 对同一个窗口字连续执行 SW、SB、SH，预期变化为：
     * 11223344 -> 11227F44 -> A1EE7F44，未选中字节必须保留。
     * 三次写之间不打印；先保存首次读回和状态，失败时再输出诊断。
     * 随后丢弃并重新装入，确认普通 store 没有改动物理 Flash。 */
    Flash_SetWriteExecutable(0);
    memory[0] = 0x11223344u;
    ((volatile uint8_t *)memory)[1] = 0x7fu;
    ((volatile uint16_t *)memory)[1] = 0xa1eeu;
    value = memory[0];
    /* 先记录连续写后的原始现场，避免串口打印或重装窗口改变观察结果。 */
    original_readback[0] = value;
    original_readback[1] = memory[0];
    original_readback[2] = ((volatile uint8_t *)memory)[0];
    original_readback[3] = FLASH_WINDOWS_REG;
    ok = value == 0xa1ee7f44u && (FLASH_WINDOWS_REG & DIRTY0);
    original_readback[4] = ok;
    original_readback[5] = irq_count;
    ok = Flash_Discard(0u) && Flash_Load(0u, TEST_SECTOR, 0) && ok;
    ok = memory[0] == original_sector[0] && ok;
    original_readback[6] = value;
    original_readback[7] = memory[0];
    original_readback[8] = irq_count;
    result(3u, ok, value);
    if (!ok) {
        diagnose_window_writes();
        goto finish;
    }

    /* 4. 屏蔽 IRQ 后访问未驻留地址：本次 LW 必须返回 0。
     * 连读两次 FLAGS，验证读标志不会自动清零。 */
    IRQ_Disable(IRQ_CH1);
    Flash_Acknowledge(ALL_FLAGS);
    previous = irq_count;
    value = *(volatile uint32_t *)(uintptr_t)(FLASH_CPU_BASE + 0x00400000u);
    first_flags = Flash_Flags();
    ok = value == 0u && (first_flags & FLASH_FAULT_MISS) &&
         Flash_Flags() == first_flags && irq_count == previous &&
         FLASH_FAULT_ADDR_REG == FLASH_CPU_BASE + 0x00400000u;
    result(4u, ok, first_flags);
    /* 5. 解除屏蔽，片内 RAM 中的 handler 应只执行一次，并写 ACK 清标志。 */
    IRQ_Enable(IRQ_CH1);
    ok = wait_irq(previous) && (irq_flags & FLASH_FAULT_MISS) &&
         irq_address == FLASH_CPU_BASE + 0x00400000u &&
         !(Flash_Flags() & FAULT_MASK);
    result(5u, ok, irq_count);

    /* 6. 启动异步 LOAD 后立即读窗口：LW 返回 0，并保留 BUSY 故障。
     * 轮询确认经过 READ BUSY 阶段，再放开中断检查 BUSY IRQ。 */
    IRQ_Disable(IRQ_CH1);
    Flash_Acknowledge(ALL_FLAGS);
    previous = irq_count;
    FLASH_WINDOW_REG = 0u;
    FLASH_REQUEST0_REG = TEST_SECTOR;
    FLASH_LOAD_EXE_REG = 0u;
    FLASH_COMMAND_REG = FLASH_CMD_LOAD;
    value = memory[0];
    first_flags = Flash_Flags();
    seen = 0u;
    ok = wait_command(&seen);
    ok = value == 0u && (first_flags & FLASH_FAULT_BUSY) && ok;
    IRQ_Enable(IRQ_CH1);
    ok = wait_irq(previous) && (irq_flags & FLASH_FAULT_BUSY) &&
         (seen & FLASH_BUSY_READ) && ok;
    result(6u, ok, seen);
    if (!ok) goto finish;

    /* 7. 以 ENABLEEXE=1 写入 li a0,42 / ret，调用后应返回 42。
     * 再以 ENABLEEXE=0 重写首条指令，调用时必须触发 NX 中断；
     * handler 仅给这条已知测试指令重新授权，返回后重试执行成功。 */
    executable_address = TEST_JIT_ADDRESS;
    Flash_SetWriteExecutable(1);
    *(volatile uint32_t *)(uintptr_t)TEST_JIT_ADDRESS = 0x02a00513u; /* li a0,42 */
    *(volatile uint32_t *)(uintptr_t)(TEST_JIT_ADDRESS + 4u) = 0x00008067u; /* ret */
    Flash_SetWriteExecutable(0);
    previous = irq_count;
    code_value = ((uint32_t (*)(void))(uintptr_t)TEST_JIT_ADDRESS)();
    ok = code_value == 42u && irq_count == previous;
    *(volatile uint32_t *)(uintptr_t)TEST_JIT_ADDRESS = 0x02a00513u;
    repaired = 0u;
    Flash_Acknowledge(ALL_FLAGS);
    code_value = ((uint32_t (*)(void))(uintptr_t)TEST_JIT_ADDRESS)();
    ok = code_value == 42u && irq_count == previous + 1u && repaired == 1u &&
         (irq_flags & FLASH_FAULT_EXEC) && irq_address == TEST_JIT_ADDRESS && ok;
    executable_address = 0u;
    result(7u, ok, code_value);

    /* 8. 两个窗口都写脏，但只提交上半区；下半区缓存必须立即失效。
     * 记录过程中出现的 READ、ERASE、PROGRAM 三种忙状态。 */
    memory[0] = 0xdeadbeefu;
    for (i = 0; i < 512u; ++i) memory[512u + i] = pattern(i);
    Flash_Acknowledge(ALL_FLAGS);
    FLASH_WINDOW_REG = 1u;
    touched_flash = 1;
    FLASH_COMMAND_REG = FLASH_CMD_COMMIT;
    value = FLASH_WINDOWS_REG;
    seen = 0u;
    ok = wait_command(&seen);
    ok = !(value & (VALID0 | DIRTY0)) && (value & VALID1) && ok;
    ok = (seen & (FLASH_BUSY_READ | FLASH_BUSY_ERASE | FLASH_BUSY_PROGRAM)) ==
         (FLASH_BUSY_READ | FLASH_BUSY_ERASE | FLASH_BUSY_PROGRAM) && ok;
    result(8u, ok, seen);
    if (!ok) goto recover;

    /* 9. 从芯片重新读下半区，应仍等于原始备份；上半区应等于测试图案。
     * 这样同时检查提交有效，以及被丢弃窗口的脏数据确实没有写回。 */
    ok = Flash_Load(0u, TEST_SECTOR, 0);
    if (ok) {
        for (i = 0; i < 512u; ++i) {
            if (memory[i] != original_sector[i] || memory[512u + i] != pattern(i))
                ok = 0;
        }
    }
    result(9u, ok, memory[512u]);

recover:
    /* 10. 分别恢复原始上下半区，再完整比较 1024 个字。
     * 提交失败也走这条恢复路径，因为物理擦除可能已经开始。 */
    ok = restore_sector();
    if (ok) touched_flash = 0;
    result(10u, ok, saved_crc);

finish:
    /* 发生过物理写入却未恢复成功时，再作一次有限的恢复尝试。
     * 随后恢复常量窗口；屏幕素材检查不能影响前面硬件自检的结论。 */
    if (touched_flash && !(FLASH_STATUS_REG & FLASH_BUSY))
        touched_flash = !restore_sector();
    IRQ_Disable(IRQ_CH1);
    executable_address = 0u;
    Flash_SetWriteExecutable(0);
    windows_ok = restore_constants();
    if (windows_ok && prerequisites_ok) assets_ok = constants_match();
    Flash_Acknowledge(ALL_FLAGS);
    Flash_SetIRQCallback(previous_callback);
    Flash_SetIRQAutoRefill(previous_auto_refill);
    IRQ_Enable(IRQ_CH1);
    if ((!windows_ok && prerequisites_ok) || touched_flash)
        result(11u, 0, FLASH_RESULT_REG);
    FIRMWARE_LOG(
        UART_CStr(text_done); UART_UInt(passed);
        UART_CStr(text_failed); UART_UInt(failed);
        UART_CStr(text_restored); UART_UInt(!touched_flash);
        UART_CStr(text_newline)
    );
    /* Missing screen assets do not invalidate any hardware test. The screen
     * demo alone needs their marker; never print strings from an erased chip. */
    if (windows_ok && prerequisites_ok && !assets_ok)
        FIRMWARE_LOG(UART_CStr(text_skip));
    return prerequisites_ok && windows_ok && assets_ok && !touched_flash
           ? failed == 0u : -1;
}
