# PSRAM CPU 事务邮箱

## 1. 功能概述

CPU 没有直接映射的 4 MiB PSRAM 窗口。本外设把一次软件请求转换成一条 **4 字节读/掩码写事务**，经过请求环、执行器和物理 BACK 通路，再把结果放进完成邮箱。

CPU 邮箱只允许一条请求在途。GPU 可以同时向事务环提交自己的工作，但应用的主程序与中断不能交错使用同一个 CPU 邮箱。

这里的地址是**当前逻辑 BACK die 内的字节偏移**。它不是 CPU 地址，也不固定对应物理 die0。FRONT/BACK 交换后，相同偏移指向新的 BACK。

## 2. 寄存器总表

基址 `PSRAM_QUEUE_BASE = 0x0300_2000`，使用对齐的 32 位寄存器访问。

| 偏移 | C 宏 | 访问 | RTL 复位值 | 用途 |
| --- | --- | --- | --- | --- |
| `0x00` | `PSRAM_QUEUE_MAGIC_REG` | R | `0x5052_5131` | 标识 `PRQ1` |
| `0x04` | `PSRAM_QUEUE_STATUS_REG` | R | `0x0000_0000` | 邮箱状态、粘滞错误、环占用 |
| `0x08` | `PSRAM_QUEUE_ADDRESS_REG` | RW | `0x0000_0000` | 本次请求的 BACK 字节偏移 |
| `0x0c` | `PSRAM_QUEUE_WRITE_REG` | RW | `0x0000_0000` | 写数据暂存 |
| `0x10` | `PSRAM_QUEUE_STROBE_REG` | RW | `0x0000_000f` | 四字节写使能 |
| `0x14` | `PSRAM_QUEUE_COMMAND_REG` | W1P | 读为 0 | 提交、写方向、释放完成、清错误 |
| `0x18` | `PSRAM_QUEUE_READ_REG` | R | `0x0000_0000` | 最近完成邮箱中的数据 |
| `0x1c` | `PSRAM_QUEUE_RESPONSE_REG` | R | `0x0000_0000` | 完成方向、完成码、tag |
| `0x20` | `PSRAM_QUEUE_LEVELS_REG` | R | `0x0000_0000` | 环占用和 PHY 就绪 |

## 3. 寄存器位定义

### 3.1 STATUS

| 位 | 定义 | 含义 |
| --- | --- | --- |
| 0 | `PSRAM_QUEUE_BUSY` | CPU 请求尚在途，直到完成回包才清零 |
| 1 | `PSRAM_QUEUE_RESPONSE_VALID` | 完成邮箱有效，须消费后显式释放 |
| 2 | `PSRAM_QUEUE_OVERFLOW` | 非法再次提交或事务环溢出，粘滞 |
| 3 | `PSRAM_QUEUE_TIMEOUT` | 物理执行超时状态，粘滞 |
| `[5:4]` | 保留 | 读 0 |
| `[9:6]` | TX_LEVEL | 请求环占用快照，右移 `PSRAM_QUEUE_TX_LEVEL_SHIFT` |
| `[13:10]` | RX_LEVEL | 完成环占用快照，右移 `PSRAM_QUEUE_RX_LEVEL_SHIFT` |
| `[21:14]` | RESPONSE_STATUS | 最近完成码，右移 `PSRAM_QUEUE_STATUS_SHIFT` |
| `[31:22]` | 保留 | 读 0 |

读 STATUS 不清任何位。BUSY 是整个 CPU 请求从邮箱到回包的状态，不等于“PHY 这一拍是否忙”。BUSY 清零后仍可能有尚未释放的 RESPONSE_VALID，不能只等 BUSY=0 就提交下一次。

### 3.2 ADDRESS / WRITE / STROBE

ADDRESS 的 `[21:0]` 是 die 内字节偏移，高位保留。一次固定访问连续 4 字节，因此库接受的起点为 `0x000000..0x3ffffc`。

起点可以是奇数或不按 4 字节对齐。硬件会整理到对齐的 16 位物理传输，保护首尾不属于请求的字节；这与 CPU 直接做非对齐 `lw/sw` 不是同一件事。

WRITE 按小端对应地址：

| STROBE 位 | WRITE 数据位 | 目标字节 |
| --- | --- | --- |
| 0 | `[7:0]` | `ADDRESS+0` |
| 1 | `[15:8]` | `ADDRESS+1` |
| 2 | `[23:16]` | `ADDRESS+2` |
| 3 | `[31:24]` | `ADDRESS+3` |

STROBE 中 **1=写入，0=保留**。例如 `STROBE=0x5` 只写第 0、2 字节。高 28 位保留；全零掩码仍可提交一条写事务，但不改任何数据字节。

### 3.3 COMMAND

| 位 | 定义 | 写 1 的作用 |
| --- | --- | --- |
| 0 | `PSRAM_QUEUE_SUBMIT` | 拍下当前参数并提交一条请求 |
| 1 | `PSRAM_QUEUE_WRITE` | 本次 SUBMIT 选择写；为 0 选择读 |
| 2 | `PSRAM_QUEUE_CLEAR_RESPONSE` | 释放完成邮箱，清 RESPONSE_VALID |
| 3 | `PSRAM_QUEUE_CLEAR_ERRORS` | 清邮箱/环溢出与物理超时粘滞状态 |
| `[31:4]` | 保留 | 写 0 |

写 COMMAND 需要最低字节写使能，读取恒为 0。

提交成立的条件是：两颗 PHY 已就绪、BUSY=0、RESPONSE_VALID=0。否则置 OVERFLOW，原请求不会被覆盖。参数在 SUBMIT 时进入独立快照，之后改暂存寄存器不改变已经在途的那条事务。

**先释放完成，再单独提交下一次。** 不要把 `CLEAR_RESPONSE | SUBMIT` 合成一次写来替代这两个步骤：提交条件检查的是这一拍之前的邮箱状态，旧 RESPONSE_VALID 仍可能使提交被拒绝。

CLEAR_ERRORS 不释放完成邮箱，也不取消在途事务。跨域清除需要传播时间；持续存在或新发生的错误可以重新置位。

### 3.4 READ / RESPONSE

READ 保存完成邮箱的数据。只有读事务完成且状态为 OK 时，才能把它解释成有效读值；写完成或失败时读到的数不代表有效结果。

| RESPONSE 位 | 含义 |
| --- | --- |
| `[15:0]` | 本次完成的 16 位 tag，由硬件分配并随请求返回 |
| `[23:16]` | 完成状态码 |
| 24 | 1=写完成，0=读完成 |
| `[31:25]` | 读 0 |

读取数据或 RESPONSE 不会自动释放邮箱。必须先保存结果，再写 CLEAR_RESPONSE。

### 3.5 LEVELS

| 位 | 含义 |
| --- | --- |
| `[3:0]` | TX 环占用 |
| `[7:4]` | RX 环占用 |
| 8 | `PSRAM_QUEUE_INIT_DONE`，两颗 PHY 都已初始化 |
| `[31:9]` | 读 0 |

占用数是跨时钟域状态快照，适合诊断，不用作“下一次提交一定成功”的依据。提交仍看邮箱状态和初始化状态。

## 4. 完成状态码

| 宏 / 数值 | 含义 |
| --- | --- |
| `PSRAM_QUEUE_OK` / `0x00` | 请求成功完成 |
| `PSRAM_QUEUE_BAD_DESC` / `0x01` | 内部请求描述符不合法 |
| `PSRAM_QUEUE_PHY_TIMEOUT` / `0x02` | 物理执行超时 |
| `PSRAM_QUEUE_PHY_ERROR` / `0x03` | 物理执行异常 |
| `PSRAM_QUEUE_ABORTED` / `0x04` | 请求被硬件中止 |
| `PSRAM_QUEUE_BAD_ADDRESS` / `0xff` | C 库参数检查失败：越界或 Read32 输出指针为 NULL |

`0xff` 由库直接返回，不是发出请求后收到的完成码。硬件失败的回包也需要释放，不能只处理成功情况。

## 5. 操作流程

1. 核对 MAGIC；等 LEVELS.INIT_DONE=1。
2. 等 BUSY=0 且 RESPONSE_VALID=0。
3. 配置 ADDRESS；写请求另配 WRITE、STROBE。
4. 向 COMMAND 写 SUBMIT，写事务同时置 WRITE。
5. 等 RESPONSE_VALID=1，保存 RESPONSE 和需要的 READ 数据。
6. 写 CLEAR_RESPONSE，允许下一条请求。

### 使用 C 库

```c
#include "PSRAM_Queue.h"

int mailbox_example(uint32_t *readback)
{
    if (readback == 0 ||
        PSRAM_QUEUE_MAGIC_REG != PSRAM_QUEUE_MAGIC_EXPECTED)
        return 0;

    uint32_t status = PSRAM_Queue_Write32(0x1001u, 0x12345678u, 0x0fu);
    if (status != PSRAM_QUEUE_OK) return 0;
    status = PSRAM_Queue_Read32(0x1001u, readback);
    return status == PSRAM_QUEUE_OK;
}
```

例中起点为奇数，但寄存器本身仍是对齐的 32 位访问。

### 手工读寄存器流程

```c
/* 前提：已核对接口，且没有其他调用方占用邮箱；这里是无超时阻塞示例。 */
while (!(PSRAM_QUEUE_LEVELS_REG & PSRAM_QUEUE_INIT_DONE)) { }
while (PSRAM_QUEUE_STATUS_REG &
       (PSRAM_QUEUE_BUSY | PSRAM_QUEUE_RESPONSE_VALID)) { }

PSRAM_QUEUE_ADDRESS_REG = 0x1000u;
PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_SUBMIT;
while (!(PSRAM_QUEUE_STATUS_REG & PSRAM_QUEUE_RESPONSE_VALID)) { }
uint32_t response = PSRAM_QUEUE_RESPONSE_REG;
uint32_t value = PSRAM_QUEUE_READ_REG;
PSRAM_QUEUE_COMMAND_REG = PSRAM_QUEUE_CLEAR_RESPONSE;
uint32_t completion = (response >> 16) & 0xffu;
/* 只有 completion==PSRAM_QUEUE_OK 时使用 value。 */
```

## 6. C 库约定与常见问题

`PSRAM_Queue_Read32` 和 `PSRAM_Queue_Write32` 会等待就绪/空闲、提交、等待回包并释放邮箱，均**没有软件超时**。Read32 在硬件失败时也会把邮箱数据写入输出变量，调用方必须检查返回码。Write32 不额外做读回比较。

`PSRAM_Queue_ClearErrors()` 只清粘滞错误，不取消请求。三个库函数不自动核对 MAGIC，也不提供多调用方互斥锁。

| 现象 | 说明/排查方向 |
| --- | --- |
| 下一次读写一直等待 | 检查是否遗留未消费的 RESPONSE_VALID，库不会替手工请求释放旧结果 |
| SUBMIT 后只见 OVERFLOW | 检查 PHY 就绪、BUSY 和旧回包是否已释放 |
| 返回数据为 0 | 0 本身可能是合法值，先检查完成码 |
| 软件轮询超时 | 已提交事务不会自动取消，恢复前须重新确认硬件和邮箱状态 |
| CR0 读对但数据不对 | CR0 诊断绕过事务环，应继续检查本页回包和地址/掩码 |

本外设当前没有接入 CPU 的独立完成 IRQ，使用轮询接口。Flash 的 CH1 中断不负责 PSRAM 邮箱。

## 7. 源码依据

- [PSRAM_Queue.h](PSRAM_Queue.h)、[PSRAM_Queue.c](PSRAM_Queue.c)
- [psramCpuMMIO.v](../../rv32/PSRAM/psramCpuMMIO.v)
- [psramFrameFormat.vh](../../rv32/PSRAM/psramFrameFormat.vh)
- [返回外设目录](README.md)
