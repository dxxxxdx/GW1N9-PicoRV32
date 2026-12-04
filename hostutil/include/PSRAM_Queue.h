/*
 * @file PSRAM_Queue.h
 * CPU 到逻辑 BACK PSRAM 的单事务 MMIO 邮箱。
 *
 * CPU 不再直接映射4 MiB内存；每次 lw/sw 语义被翻译为一张
 * 4字节请求帧，进TX环、经物理BACK通路执行，再从RX环回一张完成帧。
 * 邮箱只允许一条CPU请求在途；GPU仍可以在环中排队。byteOffset 是当前逻辑
 * BACK 内的字节偏移（0..4 MiB-4），不是 CPU 地址或固定物理 die 地址。
 * 软件换 FRONT/BACK 后，相同偏移会指向新的 BACK；库本身不请求换页。
 * 所有读写均阻塞、无软件超时，不可在主程序与中断中交错使用同一个邮箱。
 */
#ifndef GW1NR9_RV32_PSRAM_QUEUE_H
#define GW1NR9_RV32_PSRAM_QUEUE_H

#include <stdint.h>

/*
 * CPU事务页：0x0300_2000..0x0300_2fff。
 *
 * +0x00 MAGIC     R   0x50525131，即ASCII "PRQ1"。
 * +0x04 STATUS    R   bit0请求在途；bit1完成邮箱有效；bit2入口/邮箱溢出；
 *                      bit3物理执行超时；[9:6] TX占用；[13:10] RX占用；
 *                      [21:14]最近完成状态。
 * +0x08 ADDRESS   R/W 当前BACK die内的22位字节偏移。
 * +0x0c WRITE     R/W 写请求的32位数据。
 * +0x10 STROBE    R/W bit0..3分别控制WRITE的四个字节，1写、0保留。
 * +0x14 COMMAND   W   bit0提交；bit1选择写；bit2释放完成邮箱；bit3清错误。
 * +0x18 READ      R   最近完成邮箱中的32位数据；只在读成功时解释为有效数据。
 * +0x1c RESPONSE  R   bit24表示写完成，[23:16]状态，[15:0]tag。
 * +0x20 LEVELS    R   [3:0] TX占用，[7:4] RX占用，bit8两颗PHY均就绪。
 *
 * 一次只能有一条CPU请求在途；busy或完成未释放时再次SUBMIT会置溢出位，
 * 不会覆盖原请求。库函数按“等两颗PHY就绪及邮箱空闲、提交、等完成、释放”
 * 顺序使用。MMIO 写入应答仅表示参数/命令已接收，不能代替 PSRAM 完成回包。
 * 不要混用未消费的手工请求与阻塞接口：阻塞接口不会替调用者释放已有完成邮箱。
 */

#define PSRAM_QUEUE_BASE          0x03002000u
#define PSRAM_QUEUE_MAGIC_REG     (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x00u))
#define PSRAM_QUEUE_STATUS_REG    (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x04u))
#define PSRAM_QUEUE_ADDRESS_REG   (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x08u))
#define PSRAM_QUEUE_WRITE_REG     (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x0cu))
#define PSRAM_QUEUE_STROBE_REG    (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x10u))
#define PSRAM_QUEUE_COMMAND_REG   (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x14u))
#define PSRAM_QUEUE_READ_REG      (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x18u))
#define PSRAM_QUEUE_RESPONSE_REG  (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x1cu))
#define PSRAM_QUEUE_LEVELS_REG    (*(volatile uint32_t *)(PSRAM_QUEUE_BASE + 0x20u))

#define PSRAM_QUEUE_MAGIC_EXPECTED 0x50525131u /* ASCII "PRQ1" */
#define PSRAM_QUEUE_BACK_BYTES     0x00400000u

/* STATUS。response status位于[21:14]，RX/TX占用数分别在[13:10]/[9:6]。 */
#define PSRAM_QUEUE_BUSY          (1u << 0)
#define PSRAM_QUEUE_RESPONSE_VALID (1u << 1)
#define PSRAM_QUEUE_OVERFLOW      (1u << 2)
#define PSRAM_QUEUE_TIMEOUT       (1u << 3)
#define PSRAM_QUEUE_TX_LEVEL_SHIFT 6u
#define PSRAM_QUEUE_RX_LEVEL_SHIFT 10u
#define PSRAM_QUEUE_STATUS_SHIFT  14u

/* COMMAND写入位。 */
#define PSRAM_QUEUE_SUBMIT        (1u << 0)
#define PSRAM_QUEUE_WRITE         (1u << 1)
#define PSRAM_QUEUE_CLEAR_RESPONSE (1u << 2)
#define PSRAM_QUEUE_CLEAR_ERRORS  (1u << 3)

/* LEVELS的bit 8表示两颗PHY都已初始化。 */
#define PSRAM_QUEUE_INIT_DONE     (1u << 8)

/* RESPONSE：[24]写完成，[23:16]状态，[15:0]内部tag。 */
#define PSRAM_QUEUE_RESPONSE_WRITE (1u << 24)
#define PSRAM_QUEUE_RESPONSE_STATUS_SHIFT 16u

/* 前五项来自完成帧；BAD_ADDRESS 是本库的参数检查失败，不发出硬件请求。 */
#define PSRAM_QUEUE_OK            0x00u
#define PSRAM_QUEUE_BAD_DESC      0x01u /* 请求描述符不符合硬件协议。 */
#define PSRAM_QUEUE_PHY_TIMEOUT   0x02u /* 物理事务等待超时。 */
#define PSRAM_QUEUE_PHY_ERROR     0x03u /* 物理通路返回异常。 */
#define PSRAM_QUEUE_ABORTED       0x04u /* 事务被硬件中止。 */
#define PSRAM_QUEUE_BAD_ADDRESS   0xffu /* 偏移越界，或 Read32 的输出指针为NULL。 */

/**
 * 阻塞读取连续4字节，按小端组成 uint32_t，地址允许奇数或不按4字节对齐。
 * @param byteOffset 当前 BACK die 内的字节偏移，最大 PSRAM_QUEUE_BACK_BYTES-4。
 * @param value 非NULL输出指针；仅返回 PSRAM_QUEUE_OK 时 *value 才可作有效读值。
 * @return 完成帧的8位状态，0为成功；非法偏移/NULL返回 BAD_ADDRESS 且不改 *value。
 * 硬件失败的回包也会消费并释放邮箱，不能凭数据为0判断成功与否。
 */
uint32_t PSRAM_Queue_Read32(uint32_t byteOffset, uint32_t *value);

/**
 * 阻塞提交4字节掩码写并等待完成，byteOffset 的范围和对齐规则与 Read32 相同。
 * @param value 按小端写入的数据，低字节对应 byteOffset。
 * @param byteStrobe 只使用低4位：bit0..3对应value低到高四字节，1写入、0保留。
 *                    全零掩码仍提交事务，不修改任何字节。
 * @return 完成帧状态，PSRAM_QUEUE_OK 为成功；偏移越界返回 BAD_ADDRESS。
 * 本函数不附加读回比较，返回成功表示硬件完成了请求。
 */
uint32_t PSRAM_Queue_Write32(uint32_t byteOffset, uint32_t value,
                             uint32_t byteStrobe);

/**
 * 请求清除环/邮箱溢出及物理超时粘滞位；不取消在途事务，也不释放有效完成邮箱。
 * 清除跨时钟域传播，调用后状态可能尚未更新；新故障仍可再次置位。
 */
void PSRAM_Queue_ClearErrors(void);

#endif
