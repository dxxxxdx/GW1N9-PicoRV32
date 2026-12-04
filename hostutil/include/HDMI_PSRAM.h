/*
 * @file HDMI_PSRAM.h
 * HDMI 帧缓冲与片内 PSRAM 软件接口。
 *
 * 芯片内有两颗物理 4 MiB PSRAM die。HDMI独占FRONT，CPU/GPU对BACK的
 * 访问由事务环调度。CPU没有4 MiB直接映射窗口；读写数据应使用
 * PSRAM_Queue.h，交换FRONT/BACK应使用SwapController.h。
 * 启动顺序为：等待 PHY 就绪，在 HDMI 关闭时分别初始化两颗 die 的帧缓冲，
 * 最后 Enable；运行中的换页使用真实帧边界，避免显示未画完的 BACK。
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
 * +0x00 TIMING     R/W 历史定标值：[3:0]readTap，[7:4]writeTap；当前 PHY 不使用。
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

/** 读取两颗物理 die 的初始化状态，均完成时返回非零；不等待，也不代表事务通路空闲。 */
int HDMI_PSRAM_Ready(void);

/*
 * 忙等到 HDMI_PSRAM_Ready() 成立，并返回轮询循环次数。本函数故意不设超时；
 * 返回值只是循环次数，不是微秒数，uint32_t 溢出会回绕；就绪时立即调用返回0。
 */
uint32_t HDMI_PSRAM_WaitReady(void);

/**
 * 开启 HDMI 帧缓冲读取和输出，不清屏、不交换映射，也不等待第一帧显示完成。
 * 调用前应先初始化两颗物理 die 上的帧缓冲，确保首个 FRONT 已有有效图像。
 */
void HDMI_PSRAM_Enable(void);

/**
 * 写历史定标寄存器，writeTap/readTap 各保留低4位，写入后可由 getter 读回。
 * 当前 PHY 未使用这两个输入，修改它们不会改变实际采样、发射时序或固定 CK 相位。
 */
void HDMI_PSRAM_SetTimingTaps(uint32_t writeTap, uint32_t readTap);
/** 返回寄存器中保存的 writeTap（0..15），不是实际时序测量结果。 */
uint32_t HDMI_PSRAM_GetWriteTap(void);
/** 返回寄存器中保存的 readTap（0..15），不是实际时序测量结果。 */
uint32_t HDMI_PSRAM_GetReadTap(void);

/**
 * 等待前次诊断结束，提交指定物理 die 的直接 CR0 读，再阻塞等待本次结果。
 * @param die 只使用低1位，0/1为物理芯片编号，与逻辑 FRONT/BACK 无关。
 * @return 最近一次16位 CR0 样本，零扩展为uint32_t；没有额外成功/失败标志。
 * 两次忙等待均无软件超时。适合 PHY 初始化后、显示和绘制空闲时使用。
 * 诊断绕过 CPU/GPU 事务环，CR0 正确不能证明帧缓冲或事务环读写正确。
 */
uint32_t HDMI_PSRAM_ReadCR0(uint32_t die);

#endif /* GW1NR9_RV32_HDMI_PSRAM_H */
