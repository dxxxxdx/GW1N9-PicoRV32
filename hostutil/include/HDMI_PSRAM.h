/*
 * HDMI 帧缓冲与片内 PSRAM 软件接口。
 *
 * 芯片内有两颗物理 4 MiB PSRAM die。HDMI独占FRONT，CPU/GPU对BACK的
 * 访问由事务环调度。CPU没有4 MiB直接映射窗口；读写数据应使用
 * PSRAM_Queue.h，交换FRONT/BACK应使用SwapController.h。
 */
#ifndef GW1NR9_RV32_HDMI_PSRAM_H
#define GW1NR9_RV32_HDMI_PSRAM_H

#include <stdint.h>

/* 有效画面格式：单帧 640*480 RGB565，共 614400 字节。 */
#define HDMI_WIDTH                 640u
#define HDMI_HEIGHT                480u
#define HDMI_FRAME_BYTES           (HDMI_WIDTH * HDMI_HEIGHT * 2u)

/*
 * HDMI/PSRAM 配置页：0x0300_0000..0x0300_0fff。
 *
 * +0x00 TIMING     R/W 临时整拍定标：[3:0]读采样延时，[7:4]写发射延时。
 * +0x04 STATUS     R   同步到 CPU 时钟域的实时状态；各位定义见下方。
 * +0x08 CR0_CTRL   R/W bit0为诊断忙；写bit0=1触发一次CR0读取，bit1选择die。
 * +0x0c MAGIC      R   页面/版本魔数 0x48505341，即 ASCII "HPSA"。
 * +0x10 CR0_DATA   R   最近一次物理CR0读取的原始16位样本。
 * +0x14 PHASE      R/W 兼容旧诊断软件；当前固定位流只读回寄存值，不改变CK。
 * +0x18 REINIT     W   写bit0=1重启两颗PHY并重写CR0；须在空闲时使用。
 * +0x1c CTRL       R/W 位 0 控制 HDMI 取帧/输出；复位值为 0（关闭）。
 * +0x20 RWDS_LO    R   最近一次直读CR0的前24拍RWDS IDDR采样轨迹低32位。
 * +0x24 RWDS_HI    R   同一轨迹高16位；每拍两位，最新一拍在最低两位。
 * +0x28 TRACE_ID   R   0x52574431（"RWD1"），确认固件/位流诊断协议匹配。
 *
 * 所有寄存器均为32位；写TIMING/CTRL时必须使能最低字节通道。
 * 当前位流固定PLL相位5，不支持相位扫描；REINIT只重启PHY并重写CR0。
 */
#define HDMI_PSRAM_CFG_BASE        0x03000000u
#define HDMI_PSRAM_TIMING_REG      (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x00u))
#define HDMI_PSRAM_STATUS_REG      (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x04u))
#define HDMI_PSRAM_CR0_CTRL_REG    (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x08u))
#define HDMI_PSRAM_MAGIC_REG       (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x0cu))
#define HDMI_PSRAM_CR0_DATA_REG    (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x10u))
#define HDMI_PSRAM_PHASE_REG       (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x14u))
#define HDMI_PSRAM_REINIT_REG      (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x18u))
#define HDMI_PSRAM_CTRL_REG        (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x1cu))
#define HDMI_PSRAM_RWDS_LO_REG     (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x20u))
#define HDMI_PSRAM_RWDS_HI_REG     (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x24u))
#define HDMI_PSRAM_TRACE_ID_REG    (*(volatile uint32_t *)(HDMI_PSRAM_CFG_BASE + 0x28u))

#define HDMI_PSRAM_MAGIC_EXPECTED  0x48505341u /* ASCII "HPSA" */
#define HDMI_PSRAM_TRACE_ID_EXPECTED 0x52574431u /* ASCII "RWD1" */

/* HDMI_PSRAM_STATUS_REG 位定义；[31:6] 固定读回 0。 */
#define HDMI_PSRAM_INIT_DONE       (1u << 0) /* 两颗 die 均已完成 PHY 初始化 */
#define HDMI_PSRAM_PHY_BUSY        (1u << 1) /* PSRAM 桥/交换器通路正忙 */
#define HDMI_PSRAM_DIE0_READY      (1u << 2) /* 物理 die 0 已初始化 */
#define HDMI_PSRAM_DIE1_READY      (1u << 3) /* 物理 die 1 已初始化 */
#define HDMI_PSRAM_GPU_ACTIVE      (1u << 4) /* GPU 作业/突发正占用 BACK 通路 */
#define HDMI_PSRAM_HDMI_ACTIVE     (1u << 5) /* HDMI 突发正占用 FRONT 通路 */

/* HDMI_PSRAM_CTRL_REG 位定义。 */
#define HDMI_PSRAM_ENABLE          (1u << 0) /* 1：启用 HDMI 读帧与输出 */

/* 仅当两颗物理 die 都完成上电初始化后返回非零。 */
int HDMI_PSRAM_Ready(void);

/*
 * 忙等到 HDMI_PSRAM_Ready() 成立，并返回轮询循环次数。本函数故意不设超时；
 * 返回值只是循环次数，不是微秒数。
 */
uint32_t HDMI_PSRAM_WaitReady(void);

/* 开启 HDMI 帧缓冲读取；调用前应先初始化两颗物理 die 上的帧缓冲。 */
void HDMI_PSRAM_Enable(void);

/* 临时定标接口：设置写发射与读采样起点的整拍延迟档位。 */
void HDMI_PSRAM_SetTimingTaps(uint32_t writeTap, uint32_t readTap);
uint32_t HDMI_PSRAM_GetWriteTap(void);
uint32_t HDMI_PSRAM_GetReadTap(void);

/* 绕过事务环直接读取指定物理die的CR0，用于上电诊断。 */
uint32_t HDMI_PSRAM_ReadCR0(uint32_t die);

#endif /* GW1NR9_RV32_HDMI_PSRAM_H */
