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

linux有个叫ModemManager总是手欠想给fpga烧录点奇奇怪怪的东西，建议关掉

sudo systemctl mask --now ModemManager.service

## 位流和固件输出

统一从本目录下的 `outputs/` 取构建产物。`build_fpga.tcl` 成功构建后自动导出
`GW1NR9_rv32_YYYYMMDD_HHMMSS.fs`，CMake 固件目标成功构建后自动导出
`helloworld_YYYYMMDD_HHMMSS.bin`。时间为北京时间，导出时保留历史文件；
同一秒重建会追加序号避免覆盖。CMake 目标无需重新构建时不会重复导出。

同次归档的匹配位流和固件使用同一时间后缀。独立构建按各自的完成时间命名，
使用前确认对应的软件和硬件接口版本。`outputs/` 中的生成物不纳入 Git。
