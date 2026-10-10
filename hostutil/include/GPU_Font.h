/* CPU动态更新、GPU可读写的字模/工作BSRAM。 */
#ifndef GW1NR9_RV32_GPU_FONT_H
#define GW1NR9_RV32_GPU_FONT_H

#include <stdint.h>

/*
 * 字模页：0x0300_3000..0x0300_3fff。
 *
 * +0x00 MAGIC   R   0x464e5431，即ASCII "FNT1"。
 * +0x04 STATUS  R   bit0 GPU同步读回有效；bit1 CPU跨时钟操作正忙。
 * +0x08 BYTES   R   CPU可见字模区大小，固定1792字节。
 * +0x0c SCRATCH R   GPU专用尾部工作区大小，固定256字节。
 * +0x100..+0x7ff R/W CPU可见字模数据；支持32位读和逐字节写使能。
 * +0x800..+0x8ff     同一块BSRAM的GPU scratch，故意不映射给CPU。
 *
 * 硬件侧CPU请求优先占用RAM端口；空闲时GPU可访问全部1024个16位字。
 */

#define GPU_FONT_BASE             0x03003000u
#define GPU_FONT_MAGIC_REG        (*(volatile uint32_t *)(GPU_FONT_BASE + 0x00u))
#define GPU_FONT_STATUS_REG       (*(volatile uint32_t *)(GPU_FONT_BASE + 0x04u))
#define GPU_FONT_BYTES_REG        (*(volatile uint32_t *)(GPU_FONT_BASE + 0x08u))
#define GPU_FONT_SCRATCH_REG      (*(volatile uint32_t *)(GPU_FONT_BASE + 0x0cu))
#define GPU_FONT_DATA_BASE        (GPU_FONT_BASE + 0x100u)

#define GPU_FONT_MAGIC_EXPECTED   0x464e5431u /* ASCII "FNT1" */
#define GPU_FONT_BYTES            1792u
#define GPU_FONT_SCRATCH_BYTES    256u
#define GPU_FONT_STATUS_READ_VALID (1u << 0)
#define GPU_FONT_STATUS_CPU_WRITE  (1u << 1)

/* byteOffset必须4字节对齐且落在0..1788，成功返回1。 */
int GPU_Font_Write32(uint32_t byteOffset, uint32_t value);

/* 读回一个已对齐的32位字；地址非法返回0。 */
int GPU_Font_Read32(uint32_t byteOffset, uint32_t *value);

/* 用CPU的sw连续更新字模，参数单位为32位字。 */
int GPU_Font_LoadWords(uint32_t byteOffset, const uint32_t *words,
                       uint32_t wordCount);

#endif
