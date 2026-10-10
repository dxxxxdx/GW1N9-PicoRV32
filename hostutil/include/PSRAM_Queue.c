#include "PSRAM_Queue.h"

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

static int address_valid(uint32_t byteOffset)
{
    return byteOffset <= PSRAM_QUEUE_BACK_BYTES - 4u;
}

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
    PSRAM_QUEUE_ADDRESS_REG = byteOffset;
    PSRAM_QUEUE_WRITE_REG = value;
    PSRAM_QUEUE_STROBE_REG = byteStrobe & 0x0fu;
    PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_SUBMIT | PSRAM_QUEUE_WRITE;
    return wait_response(0);
}

void PSRAM_Queue_ClearErrors(void)
{
    PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_CLEAR_ERRORS;
}
