/* 单事务阻塞封装；本库不检查 MAGIC、不加软件锁，也不对轮询设置软件超时。
 * 调用前应确认位流接口匹配，且同一时刻只有一个软件调用方拥有 CPU 邮箱。 */
#include "PSRAM_Queue.h"

/* RESPONSE_VALID 而非 MMIO 应答才是事务完成。
 * 先取回状态/数据再释放，避免后续请求覆盖本次结果；失败回包也要释放。
 * 写请求传NULL，只读取完成码；读请求即使失败也会写入邮箱中的数据，调用者须看状态。 */
static uint32_t wait_response(uint32_t *value)
{
    uint32_t status;
    uint32_t response;

    do {
        status = PSRAM_QUEUE_STATUS_REG;
    } while ((status & PSRAM_QUEUE_RESPONSE_VALID) == 0u);

    response = PSRAM_QUEUE_RESPONSE_REG;
    if (value != 0)
        *value = PSRAM_QUEUE_READ_REG;
    PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_CLEAR_RESPONSE;
    return (response >> PSRAM_QUEUE_RESPONSE_STATUS_SHIFT) & 0xffu;
}

/* 一次覆盖连续4字节，必须让末字节留在4 MiB内；奇地址由硬件拆成16位传输。 */
static int address_valid(uint32_t byteOffset)
{
    return byteOffset <= PSRAM_QUEUE_BACK_BYTES - 4u;
}

/* 完成未消费也算邮箱被占用，不擅自清除别人的回包；接口混用时调用者须先处理旧结果。
 * PHY 未就绪、在途事务没有回包或旧结果未释放，都会继续等待。 */
static void wait_mailbox_idle(void)
{
    while ((PSRAM_QUEUE_LEVELS_REG & PSRAM_QUEUE_INIT_DONE) == 0u) {
    }
    while ((PSRAM_QUEUE_STATUS_REG &
            (PSRAM_QUEUE_BUSY | PSRAM_QUEUE_RESPONSE_VALID)) != 0u) {
    }
}

uint32_t PSRAM_Queue_Read32(uint32_t byteOffset, uint32_t *value)
{
    if (!address_valid(byteOffset) || value == 0)
        return PSRAM_QUEUE_BAD_ADDRESS;

    wait_mailbox_idle();
    /* ADDRESS 是芯片内偏移；不设置 WRITE 位就是读，tag 由硬件自动分配。 */
    PSRAM_QUEUE_ADDRESS_REG = byteOffset;
    PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_SUBMIT;
    return wait_response(value);
}

uint32_t PSRAM_Queue_Write32(uint32_t byteOffset, uint32_t value,
                             uint32_t byteStrobe)
{
    if (!address_valid(byteOffset))
        return PSRAM_QUEUE_BAD_ADDRESS;

    wait_mailbox_idle();
    /* SUBMIT 前配齐地址、数据、写掩码，硬件接收命令时锁存为独立请求。 */
    PSRAM_QUEUE_ADDRESS_REG = byteOffset;
    PSRAM_QUEUE_WRITE_REG = value;
    PSRAM_QUEUE_STROBE_REG = byteStrobe & 0x0fu;
    PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_SUBMIT | PSRAM_QUEUE_WRITE;
    return wait_response(0);
}

void PSRAM_Queue_ClearErrors(void)
{
    /* 只设置清错误位，不带 SUBMIT 或 CLEAR_RESPONSE，保留事务和完成结果。 */
    PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_CLEAR_ERRORS;
}
