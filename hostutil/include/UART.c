/* 发送函数只依赖 UART MMIO 和当前参数，数字转换的临时缓冲在栈上。
 * 文本源是否来自忙碌的 Flash 由调用者保证；日志模块使用 DATA_RAM 字符串。 */

#include "UART.h"

void UART_String(const uint8_t *data, uint8_t len)
{
    uint8_t index;

    if (data == 0)
        return;

    /* 显式长度允许发送二进制中的 NUL；每次先等空闲再写 DATA、触发 ENABLE。 */
    for (index = 0; index < len; ++index) {
        while (UART_TX_IDLE_REG == 0u) {
        }

        UART_TX_DATA_REG = data[index];
        UART_TX_ENABLE_REG = 1u;
    }
}

/* 公用单字节发送原语：本次字节被接受后返回，不追加最后一字节的排空等待。 */
static void UART_Byte(uint8_t value)
{
    while (UART_TX_IDLE_REG == 0u) {
    }

    UART_TX_DATA_REG = value;
    UART_TX_ENABLE_REG = 1u;
}

int UART_CStrN(const char *text, uint32_t maxBytes)
{
    if (text == 0)
        return 0;

    /* 读取前先扣预算，避免终止符缺失时跨过约定边界持续读取并打印。 */
    while (maxBytes-- != 0u) {
        uint8_t byte = (uint8_t)*text++;
        if (byte == 0u) return 1;
        UART_Byte(byte);
    }
    return 0;
}

void UART_CStr(const char *text)
{
    /* 便捷接口采用固定上限，显式丢弃“是否遇到终止符”的结果。 */
    (void)UART_CStrN(text, UART_CSTR_MAX_BYTES);
}

void UART_UInt(uint32_t value)
{
    /* uint32_t 最多 10 位十进制，逆序收集余数再反向输出，无静态查表。 */
    uint8_t digits[10];
    uint8_t count = 0u;

    if (value == 0u) {
        UART_Byte('0');
        return;
    }

    while (value != 0u) {
        digits[count++] = (uint8_t)('0' + (value % 10u));
        value /= 10u;
    }

    while (count != 0u)
        UART_Byte(digits[--count]);
}

void UART_Hex32(uint32_t value)
{
    int shift;

    /* 从高半字节到低半字节计算 ASCII，不访问可能位于忙碌 Flash 的查找表。 */
    for (shift = 28; shift >= 0; shift -= 4) {
        uint32_t digit = (value >> shift) & 0xFu;
        UART_Byte((uint8_t)(digit < 10u ? '0' + digit : 'A' + digit - 10u));
    }
}
