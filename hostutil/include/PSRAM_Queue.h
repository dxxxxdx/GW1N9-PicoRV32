/*
 * CPU 到逻辑 BACK PSRAM 的单事务 MMIO 邮箱。
 *
 * CPU 不再直接映射4 MiB内存；每次 lw/sw 语义被翻译为一张
 * 4字节请求帧，进TX环、经物理BACK通路执行，再从RX环回一张完成帧。
 * 邮箱只允许一条CPU请求在途；GPU仍可以在环中排队。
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
 * +0x18 READ      R   最近一条读完成的32位数据。
 * +0x1c RESPONSE  R   bit24表示写完成，[23:16]状态，[15:0]tag。
 * +0x20 LEVELS    R   [3:0] TX占用，[7:4] RX占用，bit8两颗PHY均就绪。
 *
 * 一次只能有一条CPU请求在途；busy或完成未释放时再次SUBMIT会置溢出位，
 * 不会覆盖原请求。库函数按“等空闲、提交、等完成、释放”顺序使用该邮箱。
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

#define PSRAM_QUEUE_OK            0x00u
#define PSRAM_QUEUE_BAD_DESC      0x01u
#define PSRAM_QUEUE_PHY_TIMEOUT   0x02u
#define PSRAM_QUEUE_PHY_ERROR     0x03u
#define PSRAM_QUEUE_ABORTED       0x04u
#define PSRAM_QUEUE_BAD_ADDRESS   0xffu

/* 阻塞发起一次4字节读取；返回完成帧状态。地址可以是奇数。 */
uint32_t PSRAM_Queue_Read32(uint32_t byteOffset, uint32_t *value);

/*
 * 阻塞发起一次4字节掩码写；byteStrobe bit 0..3对应value的
 * 低到高四个字节。0保留PSRAM原字节，1写入新字节。
 */
uint32_t PSRAM_Queue_Write32(uint32_t byteOffset, uint32_t value,
                             uint32_t byteStrobe);

/* 清除环溢出和物理超时粘滞位，不丢弃已提交事务。 */
void PSRAM_Queue_ClearErrors(void);

#endif
