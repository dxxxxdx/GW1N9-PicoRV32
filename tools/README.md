# RV32 UART 程序下载器

运行：

```bash
python3 uart_loader_gui.py
```

操作顺序：

1. 按下并松开 FPGA 板上的 `RESET`。
2. 选择 USB 串口和不超过 16 KiB 的裸 `.bin` 文件。
3. 点击“下载并监听串口”。
4. 下载完成后按下板上的 `START`，程序输出会显示在窗口内。

工具固定使用 115200 baud、8-N-1、无流控，只依赖 Python 标准库和
Tkinter。下载目标是 FPGA 内部的易失性程序 RAM，并非 SPI Flash。

默认选择 `tools/outputs/` 中最新的 `helloworld_时间.bin`；
`helloworld_flash_时间.bin` 是外部常量镜像，不能通过这个 UART 下载器发送。
重新下载前需要再按一次板上的 RESET，清零硬件装载地址。

串口接收按批次刷新并限制日志长度，连续输出时也能操作窗口。
断开、重新下载和关闭窗口均异步释放串口；发送和等待发送完成都有超时。
若串口被占用，日志显示能查到的进程和 PID，请先关闭占用程序再重试。
工具不会自动结束其他程序。
窗口若超过 3 秒未处理事件，会将线程调用栈保存到
`tools/outputs/uart_loader_进程号_时间.log`；终端也会打印该文件的位置。

“下载完成”表示主机已发送完毕：当前硬件采用裸字节流，没有板端回读或确认。
如果按 START 没有任何输出，先确认已重新装入配套 FPGA 位流、已按 RESET、
串口及 UART 镜像选择正确，再重新下载。
启动欢迎行和版本在 _start 最前面由裸汇编输出，此时尚未初始化栈和数据 RAM，
也未调用 IRQ/Flash 初始化；可据此判断软核是否已进入程序并且 UART 可用。
每条日志都有 `[FW YYYYMMDD_HHMMSS]` 前缀，版本由构建自动生成，可据此
确认实际运行的 UART 固件。最早欢迎行由构建时生成的指令立即数输出，后续
自检及错误诊断文字放在 DATA_RAM。
Flash 硬件自检无需预烧任何常量或魔数，空白 Flash 只下载 UART 固件即可测试。
自检完成后若显示 `DISPLAY SKIP NO ASSETS`，仅表示没有可用屏幕素材，
十项硬件测试仍已执行；以此前的 `DONE p=... f=... r=...` 判断结果。

CH1 现固定分发给 Flash MMIO 库的 `Flash_IRQ`，不再使用可覆盖的 weak 处理器。
默认处理未命中换窗及忙等待，执行权限或脏窗口冲突由记录/应用回调处理；
自检临时关闭自动换窗并注册自己的事件观察回调，结束后恢复。
本次驱动调整尚未编译或回归，输出目录中的既有固件仍对应此前实现。

外部 Flash 使用 FPGA 的 MSPI 复用引脚（GW1NR-9C QN88P）：
SCK/MCLK=59、CS/MCS_N=60、MOSI/MO=61、MISO/MI=62。
约束在 `picorv32-1N9.cst`，构建脚本启用 `use_mspi_as_gpio`；
已交付位流的 `device.cfg` 为 `set MSPI regular_io = true`。
只跑自检可按“JTAG 加载配套 `.fs` → RESET → UART 下载 → START”运行。
屏幕动画另需外部素材，可先写入素材再重新 JTAG 加载 `.fs`。

下载器回归测试：`python3 tools/test_uart_loader.py`（从仓库根目录运行）。
使用伪终端验证二进制传输、接收、重复连接、拔出及占用处理，
用隐藏 Tk 窗口验证连续日志下的响应和异步断开，不访问实际板卡。

## 位流和固件输出

统一从本目录下的 `outputs/` 取构建产物。`build_fpga.tcl` 成功构建后自动导出
`GW1NR9_rv32_YYYYMMDD_HHMMSS.fs`，CMake 固件目标成功构建后自动导出
`helloworld_YYYYMMDD_HHMMSS.bin` 和配套的 `helloworld_flash_相同时间.bin`。
前者走 UART，单独即可运行完整 Flash 自检；后者是写到外部 Flash 偏移 0 的
可选屏幕素材，不能作为 UART 固件下载。
当前固件启动后先通过 UART 运行 Flash 测试，再继续原有屏幕动画；测试内容、
最后 4 KiB 扇区的备份恢复流程和结果编号见 `helloworld/FLASH_SELF_TEST.txt`。
时间为北京时间，导出时保留历史文件。每次调用固件构建都会生成新版本并导出，
日志中的版本与固件文件名时间一致；同一秒连续构建时等到下一秒，避免重名。

同次归档的匹配位流和固件使用同一时间后缀。独立构建按各自的完成时间命名，
使用前确认对应的软件和硬件接口版本。`outputs/` 中的生成物不纳入 Git。
连续部分写入修正需要更新 FPGA 位流；仅换 UART 固件无法修正旧位流中的逻辑。

`tools/build_fpga.sh` 处理本机高云运行库兼容并调用构建脚本。每次硬件构建也
保存对应的 FPGA 原始 `.bin/.binx` 和 `_reports/` 报告目录，不能与 RISC-V
程序的 `helloworld*.bin` 混用。
