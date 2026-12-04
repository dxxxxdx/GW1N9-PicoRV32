/* 逻辑 FRONT/BACK 的角色管理，不复制帧内容；所有等待都以完成计数变化为准。 */
#include "SwapController.h"

/* STATUS 的 FRONT/BACK 位直接保存对应的物理 die 编号。 */
uint32_t SwapController_GetBackDie(void)
{
    return (SWAP_CONTROLLER_STATUS_REG & SWAP_STATUS_BACK_DIE) != 0u;
}

uint32_t SwapController_GetFrontDie(void)
{
    /* STATUS 的 FRONT 位编码物理 die，不是“前台已就绪”布尔标志。 */
    return (SWAP_CONTROLLER_STATUS_REG & SWAP_STATUS_FRONT_DIE) != 0u;
}

uint32_t SwapController_GetCount(void)
{
    /* 右移后得到零扩展的16位计数，复位清零并自然回绕。 */
    return SWAP_CONTROLLER_STATUS_REG >> SWAP_STATUS_COUNT_SHIFT;
}

/* 位 0 经跨时钟同步后，在 80 MHz PSRAM 时钟域中变成一个请求脉冲。 */
void SwapController_Request(void)
{
    SWAP_CONTROLLER_CTRL_REG = SWAP_REQUEST;
}

/* 一次写入同时产生交换请求脉冲和软件模拟的帧结束脉冲。 */
void SwapController_BootRequest(void)
{
    SWAP_CONTROLLER_CTRL_REG = SWAP_REQUEST | SWAP_SOFT_FRAME_DONE;
}

/* 交换计数发生变化，才是软件可见的“映射已经正式切换”提交点。
 * timeout 只限制本函数做多少次 STATUS 读取，不向硬件发送取消命令。 */
static int wait_for_swap(uint32_t before, uint32_t timeout)
{
    for (uint32_t i = 0u; i < timeout; ++i)
        if (SwapController_GetCount() != before)
            return 1;
    return 0;
}

int SwapController_SwapBeforeHDMI(uint32_t timeout)
{
    /* 先快照计数再发请求，避免快速完成的交换在第一次轮询之前被错过。 */
    uint32_t before = SwapController_GetCount();
    SwapController_BootRequest();
    return wait_for_swap(before, timeout);
}

int SwapController_SwapAtHDMIFrame(uint32_t timeout)
{
    /* 与启动交换不同，不注入软件帧末，必须等 HDMI 自己到达真实帧边界。 */
    uint32_t before = SwapController_GetCount();
    SwapController_Request();
    return wait_for_swap(before, timeout);
}

int SwapController_SelectBackBeforeHDMI(uint32_t die, uint32_t timeout)
{
    /* 两颗 die 只需一位编号；目标已经是 BACK 时，不发多余交换请求。 */
    die &= 1u;
    if (SwapController_GetBackDie() == die)
        return 1;
    if (!SwapController_SwapBeforeHDMI(timeout))
        return 0;
    /* 计数改变后再核对目标映射，不能只凭请求已提交就返回成功。 */
    return SwapController_GetBackDie() == die;
}
