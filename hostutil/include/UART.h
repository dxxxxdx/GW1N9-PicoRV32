/**
 * @file UART.h
 * 轮询式 UART 发送接口，当前板上为 115200 baud、8-N-1。
 * 所有函数都阻塞等待 TX 可接受下一字节，没有软件超时或发送队列。
 * 返回表示最后一字节已交给硬件，不保证其停止位已经在串口线上发送完毕。
 * 本库只提供 TX；UART 程序下载的 RX 装载器是独立硬件通路。
 * 多个调用方共用 DATA/ENABLE，主程序和 IRQ 同时打印会交错，须由调用者串行化。
 */

#ifndef GW1NR9_RV32_UART_H
#define GW1NR9_RV32_UART_H

#include <stdint.h>

/* 三项均按 uint8_t 访问，同属一个总线字，字节地址不可当作三个 32 位寄存器。
 * +0 DATA：RW，待发送字节；+1 ENABLE：W，写非零请求发送，读为 0；
 * +2 IDLE：R，1=可接受下一字节，0=发送器忙。ENABLE 忙时总线会等待。 */
#define UART_TX_DATA_ADDR       0x01000000u
#define UART_TX_ENABLE_ADDR     0x01000001u
#define UART_TX_IDLE_ADDR       0x01000002u

#define UART_TX_DATA_REG        (*(volatile uint8_t *)UART_TX_DATA_ADDR)
#define UART_TX_ENABLE_REG      (*(volatile uint8_t *)UART_TX_ENABLE_ADDR)
#define UART_TX_IDLE_REG        (*(volatile uint8_t *)UART_TX_IDLE_ADDR)

/**
 * 发送恰好 len 字节，包括其中的 0x00，不把数据解释成 C 字符串。
 * @param data 源缓冲区；NULL 时直接返回。
 * @param len 字节数，uint8_t 限制为 0..255；0 不产生任何输出。
 */
void UART_String(const uint8_t *data, uint8_t len);

/* 默认 C 字符串扫描上限；数字输出不会读取字符串或 Flash 常量表。 */
#define UART_CSTR_MAX_BYTES 256u
/**
 * 最多读取 maxBytes 字节，遇 NUL 停止；NUL 占读取预算，但不发送。
 * @return 1=在上限内遇到 NUL；0=NULL、上限为 0 或到达上限仍无 NUL。
 * 无终止符时最多发送 maxBytes 字节，不再继续扫描；返回 0 不撤回已发送内容。
 * 该上限只限制读指针前进次数，调用者仍须保证这段源内存可访问。
 */
int UART_CStrN(const char *text, uint32_t maxBytes);
/** 以 256 字节上限输出 C 字符串，忽略截断结果；需要判断截断时用 CStrN。 */
void UART_CStr(const char *text);
/** 输出无前导零的 uint32_t 十进制数；0 输出一个字符 '0'，不自动换行。 */
void UART_UInt(uint32_t value);
/** 固定输出 8 位大写十六进制，保留前导零，不添加 0x 或换行。 */
void UART_Hex32(uint32_t value);

#endif /* GW1NR9_RV32_UART_H */
