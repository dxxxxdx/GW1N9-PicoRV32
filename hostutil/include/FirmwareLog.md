# 固件版本与 UART 日志层

## 1. 接口性质

FirmwareLog 是 UART 之上的软件封装，**没有独立 MMIO 页、状态寄存器或中断**。它负责给完整日志行加编译版本前缀，实际发送由 [UART](UART.md) 的 DATA/ENABLE/IDLE 完成。

典型输出：

```text
[FW 20261204_132951] [FLASH] 3 PASS A1EE7F44
```

其中版本是 UART 固件的编译版本，不是 FPGA 位流版本、Flash JEDEC ID，也不是 FLS1/GPU1 等外设协议标识。

## 2. 版本从哪里来

每次固件构建运行 `cmake/firmware_version.cmake`，按北京时间生成：

| 文件/宏 | 作用 |
| --- | --- |
| `generated/FirmwareVersion.h` 中的 `FIRMWARE_VERSION` | C 日志使用的 `YYYYMMDD_HHMMSS` 字符串 |
| `generated/FirmwareBoot.inc` 中的 `BOOT_BANNER` | 最早汇编欢迎行所用的指令立即数宏 |
| `generated/FirmwareVersion.cmake` | 导出 UART/Flash 镜像时使用同一版本时间 |

文件位于具体的 CMake 构建目录中，不手工维护。重复构建会生成新版本；已有同秒导出时等待下一秒，避免覆盖旧文件。版本标识是构建时间，不是源码校验和。

## 3. 最早汇编输出与 C 日志的区别

### 3.1 `_start` 最前面的裸欢迎行

CPU 进入 `0x100` 后，先设置 UART 基址，再使用生成的 BOOT_BANNER 输出完整的版本与欢迎语：

```text
[FW YYYYMMDD_HHMMSS] Welcome to GW1NR9 RISC-V
```

这47个字节来自指令立即数，只取指、读 UART IDLE 和写 UART DATA/ENABLE。不使用栈、不读数据 RAM、不访问 Flash 或字符串表。整行交给发送器之后，才设置 gp/sp、复制 `.data`、清 `.bss`，再初始化 IRQ/Flash 并等待 PSRAM。

硬件仍通过 UART 握手输出，最后一个字节被接受并不等于其停止位已经发完。CPU 也必须已经从装载状态启动，裸欢迎行不是独立于软核运行的硬件串口自检。

### 3.2 C 运行环境就绪后的日志

`FirmwareLog_Prefix()` 和可选的 `FirmwareLog_Boot()` 读取 DATA_RAM 中的可写字符数组。因此它们可以在 Flash 忙时使用，但必须在 `.data/.bss` 初始化之后调用。

`FirmwareLog_Boot()` 是运行时主动重打欢迎行的接口，最早启动路径不再调用它。两种输出使用同一次构建的版本。

## 4. 接口说明

| 接口 | 行为 | 不会自动执行的动作 |
| --- | --- | --- |
| `FirmwareLog_Prefix()` | 输出 `[FW 版本] ` | 不输出正文，不换行 |
| `FirmwareLog_Boot()` | 输出带版本的完整欢迎行 | 不负责建立C环境，也不初始化外设 |
| `FIRMWARE_LOG(...)` | 先打印版本前缀，再执行参数中的语句 | 不补换行，不屏蔽中断，不格式化参数 |

三个接口都通过阻塞 UART 发送，没有软件发送超时或后台队列。宏参数可以包含多条打印语句；一次宏调用应组成一整行，避免同一行反复添加前缀。

FIRMWARE_LOG 不具有 printf 的格式串规则，例如 `%08x` 不会被 UART_CStr 自动替换；整数应显式调用 UART_Hex32/UART_UInt。

## 5. 使用示例

```c
#include "FirmwareLog.h"
#include "UART.h"

/* 可写数组由启动代码复制到DATA_RAM，避开外部Flash常量区。 */
static char text_status[] = "status=";
static char text_count[] = " count=";
static char newline[] = "\r\n";

void print_status(uint32_t status, uint32_t count)
{
    FIRMWARE_LOG(
        UART_CStr(text_status);
        UART_Hex32(status);
        UART_CStr(text_count);
        UART_UInt(count);
        UART_CStr(newline)
    );
}
```

输出为一行：

```text
[FW YYYYMMDD_HHMMSS] status=00000072 count=10
```

如果在 `.data` 初始化前需要诊断，应走 start.S 中的裸汇编路径，而不是调用这个 C 函数。

## 6. 与 Flash 的配合

版本前缀放在 RAM，不代表宏参数中所有字符串都会自动移进 RAM。例如：

```c
/* 此字面量通常链接进.rodata，可能位于Flash。 */
FIRMWARE_LOG(UART_CStr("message from Flash\r\n"));
```

只有 Flash 内容有效且源地址已驻留时，这种写法才有可靠文本来源。启动、换窗、擦写、故障 IRQ 等诊断应像前例一样使用可写 RAM 数组，并避免读取 Flash 中的查找表。

UART_CStr 的256字节上限限制扫描次数，不验证源内存是否驻留，也不保证获得正确字符串。Flash 未命中的 load 返回0，可能被误当成字符串结束符；Flash 空白则可能读到0xff。

## 7. 并发与常见现象

| 现象 | 说明/处理方式 |
| --- | --- |
| 一行出现多个版本前缀 | 同一行多次调用了FIRMWARE_LOG或手工Prefix |
| 日志连成一行 | 宏不补换行，正文末尾需显式输出CRLF |
| 主程序和IRQ文字交错 | 宏不是锁，不屏蔽中断；避免多个上下文同时打印 |
| 欢迎语能看到，之后停住 | 最早UART路径已运行，继续检查RAM、Flash初始化及后续流程 |
| 前缀正常但正文为空/异常 | 检查正文是否仍来自未驻留、空白或忙碌的Flash |
| 版本不是预期版本 | 确认UART下载文件、导出后缀与实际运行镜像；不要仅凭构建目录中最新文件判断 |

对需要精确关联二进制和日志的调试，使用已核对过的导出文件；后续构建会更新构建目录中的版本文件与 ELF，不能把两次构建的反汇编和镜像混用。

## 8. 源码依据

- [FirmwareLog.h](FirmwareLog.h)、[FirmwareLog.c](FirmwareLog.c)、[UART.c](UART.c)
- [firmware_version.cmake](../../cmake/firmware_version.cmake)
- [start.S](../dxxdx_start_ld/start.S)、[export_firmware.cmake](../../cmake/export_firmware.cmake)
- [返回外设目录](README.md)
