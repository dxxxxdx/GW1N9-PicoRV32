/* 版本标识属于 UART 固件，编译时固定；串口输出时无需访问 Flash 或版本 MMIO。 */
#include "FirmwareLog.h"
#include "FirmwareVersion.h"
#include "UART.h"

#ifndef FIRMWARE_VERSION
#error "Firmware build must generate FIRMWARE_VERSION before compiling logs"
#endif

/* 不使用 const，避免链接器把启动和诊断文字放进外部 Flash。 */
static char version_prefix[] = "[FW " FIRMWARE_VERSION "] ";
static char welcome[] = "Welcome to GW1NR9 RISC-V\r\n";

void FirmwareLog_Prefix(void)
{
    /* 只负责前缀，允许同一行拼接十进制/十六进制等字段而不重复版本号。 */
    UART_CStr(version_prefix);
}

void FirmwareLog_Boot(void)
{
    /* 欢迎串已由启动代码复制到 DATA_RAM，不依赖外部素材是否存在。 */
    FIRMWARE_LOG(UART_CStr(welcome));
}
