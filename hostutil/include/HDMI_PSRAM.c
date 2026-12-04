/* HDMI/PSRAM 管理页的轻量封装，不直接读写帧缓冲，也不更改 FRONT/BACK 角色。 */
#include "HDMI_PSRAM.h"

/* 控制器内部的 INIT_DONE 等于 die0-ready 与 die1-ready 的逻辑与。 */
int HDMI_PSRAM_Ready(void)
{
    return (HDMI_PSRAM_STATUS_REG & HDMI_PSRAM_INIT_DONE) != 0u;
}

/* 上电阶段使用的阻塞等待；如果板级连线或时钟异常，本函数会有意停在这里。 */
uint32_t HDMI_PSRAM_WaitReady(void)
{
    uint32_t spin = 0u;
    while (!HDMI_PSRAM_Ready())
        ++spin;
    return spin;
}

/* 复位后 HDMI 默认关闭，留给软件先初始化两份帧缓冲。 */
void HDMI_PSRAM_Enable(void)
{
    HDMI_PSRAM_CTRL_REG = HDMI_PSRAM_ENABLE;
}

void HDMI_PSRAM_SetTimingTaps(uint32_t writeTap, uint32_t readTap)
{
    /* 保留旧软件的寄存器布局；当前 PHY 不消费这些值，不能把写入当作时序训练。 */
    HDMI_PSRAM_TIMING_REG = ((writeTap & 15u) << 4) | (readTap & 15u);
}

uint32_t HDMI_PSRAM_GetWriteTap(void)
{
    /* 写档位在高半字节，读回的是配置寄存器而非物理测量值。 */
    return (HDMI_PSRAM_TIMING_REG >> 4) & 15u;
}

uint32_t HDMI_PSRAM_GetReadTap(void)
{
    /* 读档位在低半字节；与固定 PLL 相位5是两个独立概念。 */
    return HDMI_PSRAM_TIMING_REG & 15u;
}

uint32_t HDMI_PSRAM_ReadCR0(uint32_t die)
{
    /* 诊断接口只有一个在途槽，先等空闲，避免新请求被硬件忽略。 */
    while ((HDMI_PSRAM_CR0_CTRL_REG & 1u) != 0u) {
    }
    HDMI_PSRAM_CR0_CTRL_REG = 1u | ((die & 1u) << 1);
    /* busy 清零时结果已跨域锁存到 CPU 侧；无软件超时，也不检查样本是否合理。 */
    while ((HDMI_PSRAM_CR0_CTRL_REG & 1u) != 0u) {
    }
    return HDMI_PSRAM_CR0_DATA_REG & 0xffffu;
}
