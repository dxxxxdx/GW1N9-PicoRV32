#include "UART.h"

static char buffer[300];

/* This fixture uses the real UART.c and PicoRV32. STACKADDR is 0x8000 and
 * small-data addressing is disabled, so no runtime initialization is needed. */
__attribute__((section(".text.start"), noreturn)) void _start(void)
{
    unsigned i;
    int ok;
    for (i = 0; i < sizeof buffer; ++i) buffer[i] = 'X';
    UART_CStr(buffer);                         /* Exactly 256, no terminator. */
    ok = UART_CStrN(buffer, 7u) == 0;           /* Exactly 7, no eighth read. */
    buffer[0] = 'O'; buffer[1] = 'K'; buffer[2] = 0;
    ok = UART_CStrN(buffer, 3u) == 1 && ok;     /* Exactly OK, then NUL. */
    ok = UART_CStrN(buffer, 0u) == 0 && ok;
    ok = UART_CStrN(0, 32u) == 0 && ok;
    UART_CStr(0);
    *(volatile uint32_t *)UART_TX_DATA_ADDR = ok ? 0x600dcafeu : 0xbad00001u;
    for (;;) { }
}
