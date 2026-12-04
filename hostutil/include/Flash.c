/* 同步命令封装：先设置共享命令参数，再启动，最后等待；不替调用者屏蔽 IRQ。 */
#include "Flash.h"
#include "IRQ.h"
/* 每个同步命令的 CPU 轮询预算，不是 SPI 周期数，也不是固定墙钟时间。 */
#define FLASH_POLL_LIMIT 4000000u

/* FLAGS 为只读粘滞状态，必须另写 ACK；ENABLEEXE 仅影响后续 CPU 写入。 */
uint32_t Flash_Flags(void) { return FLASH_FLAGS_REG; }
void Flash_Acknowledge(uint32_t mask) { FLASH_ACK_REG = mask & 0x1fu; }
void Flash_SetWriteExecutable(int enabled) { FLASH_ENABLEEXE_REG = enabled != 0; }

int Flash_Wait(uint32_t pollLimit)
{
    /* 只有 BUSY 结束后 RESULT 才能作为本次完成结果；软件超时不停止硬件。 */
    while (FLASH_STATUS_REG & FLASH_BUSY) {
        if (pollLimit-- == 0u) return 0;
    }
    return FLASH_RESULT_REG == 0u;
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
    if (!set_request(window, offset)) return 0;
    /* LOAD_EXE 是本次整窗换入策略，与 CPU store 使用的 ENABLEEXE 分开。 */
    FLASH_LOAD_EXE_REG = executable != 0;
    FLASH_COMMAND_REG = FLASH_CMD_LOAD;
    return Flash_Wait(FLASH_POLL_LIMIT);
}

int Flash_Clear(unsigned window, uint32_t offset)
{
    if (!set_request(window, offset)) return 0;
    /* CLEAR 只建立可写的空白缓存；后续显式 COMMIT 才会真正擦写芯片。 */
    FLASH_COMMAND_REG = FLASH_CMD_CLEAR;
    return Flash_Wait(FLASH_POLL_LIMIT);
}

int Flash_Commit(unsigned window)
{
    if (!select_window(window)) return 0;
    /* 使用当前 ACTIVE 地址；另一窗口从命令接受时起就不能再访问或回写。 */
    FLASH_COMMAND_REG = FLASH_CMD_COMMIT;
    return Flash_Wait(FLASH_POLL_LIMIT);
}

int Flash_Discard(unsigned window)
{
    if (!select_window(window)) return 0;
    /* 丢弃修改是软件的明确选择，避免隐式 LOAD 吞掉未提交的数据。 */
    FLASH_COMMAND_REG = FLASH_CMD_DISCARD;
    return Flash_Wait(FLASH_POLL_LIMIT);
}

int Flash_Init(void)
{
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
    /* core bit4 为电平中断；调用者应在放开前准备好 handler，并在其中 ACK。 */
    IRQ_Enable(IRQ_CH1);
    return 1;
}
