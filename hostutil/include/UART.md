# UART 串口发送外设

## 1. 功能概述

UART 提供轮询式字节发送，当前板上格式为 **115200 baud、8 个数据位、无校验、1 个停止位**。波特率由 RTL 参数和系统时钟决定，没有软件波特率寄存器。

CPU 只能通过本页发送数据。下载程序所用的 UART RX 是另一个硬件装载通路，不存在本库可读取的 RX 数据寄存器或接收中断。

## 2. 地址与寄存器总表

基址：`0x0100_0000`。三个寄存器是同一个总线字中的三个字节，库按 `uint8_t` 访问。

| 偏移 / CPU 地址 | C 宏 | 位宽 | 访问 | 复位/空闲值 | 含义 |
| --- | --- | --- | --- | --- | --- |
| `+0x00` / `0x0100_0000` | `UART_TX_DATA_REG` | 8 | RW | `0x00` | 下次发送的数据暂存 |
| `+0x01` / `0x0100_0001` | `UART_TX_ENABLE_REG` | 8 | W | 读为 `0x00` | 写非零请求发送一次 |
| `+0x02` / `0x0100_0002` | `UART_TX_IDLE_REG` | 8 | R | 复位期间 0，释放后空闲为 1 | 是否能接受新字节 |

对基址做一次 32 位读取时：

| 位 | 含义 |
| --- | --- |
| `[7:0]` | DATA 暂存值 |
| `[15:8]` | ENABLE，恒读 0 |
| `[16]` | IDLE |
| `[31:17]` | 读为 0 |

### DATA：发送数据

写 DATA 只更新暂存字节，**不会开始发送**。读回的是暂存值，不是接收数据，也不是已发送字节计数。

### ENABLE：发送触发

写入任意非零字节触发一次发送；写 0 无动作。它不是保持型使能位，不需要“写 1 后再写 0”。

如果发送器正在忙，ENABLE 写会延长总线等待，直到硬件能接收字节。普通 DATA 写和状态读不会因此一直等待。

### IDLE：发送器空闲

- `1`：前一字节连同停止位已经发送完，可以接收下一字节。
- `0`：当前字节仍在发送，或外设仍处于复位。
- 读取不清除任何状态。

## 3. 基本发送流程

1. 轮询 IDLE，等待其为 1。
2. 将待发送字节写入 DATA。
3. 向 ENABLE 写非零值。
4. 需要等待串口线完全排空时，再轮询一次 IDLE。

```c
#include "UART.h"

void send_byte_and_drain(uint8_t byte)
{
    while (UART_TX_IDLE_REG == 0u) { }
    UART_TX_DATA_REG = byte;
    UART_TX_ENABLE_REG = 1u;
    while (UART_TX_IDLE_REG == 0u) { }
}
```

这些轮询没有软件超时。库的各发送函数在最后一个字节**被硬件接受**后即可返回，不自动做最后一步排空等待。

硬件也允许同一个对齐的半字/字写同时提供 DATA 和 ENABLE：本次新 DATA 会直接送入发送器。通常直接使用头文件的字节接口即可，不能把 `+1` 当成对齐的 32 位寄存器地址。

## 4. C 库接口

| 接口 | 参数与用途 | 返回/边界 |
| --- | --- | --- |
| `UART_String(data, len)` | 按显式长度发送二进制；0 字节也会发送 | `len` 是 `uint8_t`，范围 0..255；NULL 或零长度无输出 |
| `UART_CStrN(text, maxBytes)` | 在读取上限内输出 C 字符串 | 遇 NUL 返回 1；NULL、零上限或未遇 NUL 返回 0 |
| `UART_CStr(text)` | 便捷字符串接口 | 上限 `UART_CSTR_MAX_BYTES=256`，忽略是否被截断 |
| `UART_UInt(value)` | 输出无前导零的无符号十进制 | 0 输出 `0`，不自动换行 |
| `UART_Hex32(value)` | 输出固定 8 位大写十六进制 | 含前导零，不加 `0x`，不自动换行 |

`UART_CStrN` 的上限计入终止符的读取位置，但 NUL 不发送。例如 `maxBytes=4` 时：

| 缓冲区前四字节 | 输出 | 返回 |
| --- | --- | --- |
| `A B C 0` | `ABC` | 1 |
| `A B C D` | `ABCD` | 0 |

返回 0 不会撤回已发送的字节。长度上限也不能替代源缓冲区的有效性检查：源数据在忙碌或未映射的 Flash 中时，仍然无法正确读取。

## 5. 日志示例

```c
#include "UART.h"
#include "FirmwareLog.h"

/* 可写数组位于 DATA_RAM，Flash 忙时也可读取。 */
static char message[] = "counter=";
static char newline[] = "\r\n";

void print_counter(uint32_t counter)
{
    FIRMWARE_LOG(
        UART_CStr(message);
        UART_UInt(counter);
        UART_CStr(newline)
    );
}
```

版本前缀属于 [FirmwareLog 软件层](FirmwareLog.md)，不由 UART 寄存器生成。

## 6. 常见现象

| 现象 | 应检查的事项 |
| --- | --- |
| 写 DATA 没有输出 | 还需要写 ENABLE |
| 函数返回后最后一个字符仍在发送 | 接收握手与线缆排空不同，需要再等 IDLE |
| 连续打印占用 CPU | 当前是阻塞轮询发送，没有 DMA 或后台发送队列 |
| 字符串为空、提前结束或内容异常 | 确认源内存可访问；Flash 未驻留的 load 会返回 0 |
| 主程序与中断文字混在一起 | DATA/ENABLE 是共享资源，库没有日志锁；避免同时打印 |

## 7. 源码依据

- [UART.h](UART.h)、[UART.c](UART.c)
- [UARTTX_MMIO.v](../../rv32/busMember/UARTTX_MMIO.v)
- [UARTTX.v](../../rv32/busMember/UARTTX.v)
- [返回外设目录](README.md)
