/**
 * @file FirmwareLog.h
 * 为完整日志行添加编译版本，便于串口上识别实际运行的 UART 固件。
 * 版本由 CMake 每次构建生成 FirmwareVersion.h；本模块不查询 FPGA 位流版本。
 * DATA_RAM 初始化后即可调用，Flash 初始化之前或忙碌期间也能使用。
 */
#ifndef GW1NR9_FIRMWARE_LOG_H
#define GW1NR9_FIRMWARE_LOG_H

/** 输出 [FW YYYYMMDD_HHMMSS] 和一个空格，不输出正文或换行。 */
void FirmwareLog_Prefix(void);
/**
 * C 环境就绪后可选用来重打版本和欢迎行，依赖 DATA_RAM 已初始化。
 * 最早的启动欢迎行由 start.S 裸汇编直接输出，不调用本函数。
 */
void FirmwareLog_Boot(void);

/**
 * 先输出版本前缀，再执行参数中的一组打印语句；一次调用应组成一整行。
 * 例如：FIRMWARE_LOG(UART_CStr(ramText); UART_Hex32(value); UART_CStr(ramCRLF));
 * 宏本身不补换行，也不屏蔽 IRQ；嵌套使用或中断同时打印仍可能交错。
 * 版本和欢迎文字在 DATA_RAM，正文也须由调用者保证在当前状态下可访问。
 */
#define FIRMWARE_LOG(...) do { \
    FirmwareLog_Prefix(); \
    __VA_ARGS__; \
} while (0)

#endif
