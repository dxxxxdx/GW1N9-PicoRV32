# GW1N-9 PicoRV32 最小系统

程序通过 UART 下载到 FPGA 内部程序 BSRAM，按下 `START` 后 CPU 从地址
`0x0000_0000` 开始执行。系统还直接驱动 GW1NR-9C 的两个片内 x8 PSRAM die，
组成前台显示缓冲和后台绘制缓冲；没有使用官方 PSRAM IP。

当前内核启用的具体指令和关闭的扩展见 [INSTRUCTION_SET.md](INSTRUCTION_SET.md)。
当前 GPU/PSRAM 的软件调用、MMIO 和 RTL 数据通路见
[PSRAM_GPU_SOFTWARE_AND_RTL.md](docs/PSRAM_GPU_SOFTWARE_AND_RTL.md)。
一张可缩放、可点击源码入口的完整模块关系图见
[PROJECT_ARCHITECTURE.svg](docs/PROJECT_ARCHITECTURE.svg)。

## 当前硬件结构

```text
UART RX -> 裸字节程序加载器 -> 16 KiB 程序 BSRAM
                                      |
                                      v
                                 PicoRV32
                                      |
                           PicoRV32 native memory bus
                                      |
              +-----------------------+-----------------------+
              |                       |                       |
       16 KiB 数据 BSRAM          UART TX MMIO       PSRAM 事务 MMIO
                                                           |
                                              CPU --+      +-- 矩形 GPU
                                                    v      v
                                              请求环 -> 执行器 -> 完成环
                                                        |
                                                  单根 BACK burst
                                                        |
                                              switcher <- HDMI FRONT
                                                  |   |
                                               PHY0   PHY1
                                                               |
                                      128 B burst DMA -> async BSRAM FIFO
                                                               |
                                       RGB565 -> TMDS -> HDMI differential IO
```

第一颗 rPLL 将 50 MHz 板载晶振变成 40 MHz CPU/总线时钟、80 MHz PSRAM
PHY 时钟以及固定相位的 80 MHz PSRAM CK。当前实测相位通过窗口为 2..7，
PLL 直接固化窗口中点 5，不再提供软件调相或扫相训练。第二颗 rPLL 从 40 MHz 产生 126.667 MHz TMDS 串行时钟，
再经 `/5` 得到 25.333 MHz 像素时钟；640x480、800x525 总时序约为 60.3 Hz。

## 目录

```text
GW1NR9_rv32/
├── README.md
├── INSTRUCTION_SET.md       # 当前 RV32I 指令、伪指令和未启用扩展
├── docs/
│   ├── PSRAM_GPU_SOFTWARE_AND_RTL.md # 软件调用与硬件实现
│   └── PROJECT_ARCHITECTURE.svg      # 当前顶层的模块/数据流总图
├── rv32/
│   ├── picorv32/
│   │   └── picorv32.v       # PicoRV32 原始核心
│   ├── rv32top.v            # 当前 FPGA 顶层
│   ├── busMember/
│   │   ├── busManager.v     # 地址译码与 native bus 路由
│   │   ├── uartProgramMemory.v # 16 KiB UART 装载程序 BSRAM
│   │   ├── rv32RegisterRam.v   # 16 KiB 数据 BSRAM
│   │   ├── UARTRX.v         # 50 MHz / 115200 / 8-N-1 接收器
│   │   ├── UARTTX.v         # 50 MHz / 115200 / 8-N-1 发送器
│   │   └── UARTTX_MMIO.v    # PicoRV32 总线到 UART TX 的 MMIO 包装
│   ├── PSRAM/
│   │   ├── psramSubsystem.v # 子系统顶层、MMIO、CDC 与两颗 PHY
│   │   ├── psramSwitcher.v  # FRONT/BACK 映射与原子换页
│   │   ├── psramBackFabric.v # 请求环、执行器、完成环的结构连接
│   │   ├── psramCpuMMIO.v   # CPU 4 字节事务邮箱
│   │   ├── psramRequestIngress.v # CPU/GPU 帧入口与轮转选择
│   │   ├── psramTxRing.v    # 8 槽请求环，一块 1024x18 BSRAM
│   │   ├── psramTransactionEngine.v # 帧到物理 burst 的拆分执行
│   │   ├── psramRxRing.v    # 8 槽完成环，一块 1024x18 BSRAM
│   │   ├── psramResponseDispatcher.v # CPU/GPU 完成分发
│   │   └── psramPhy.v       # 单个 x8 die 的 CA/RWDS/DDR PHY
│   ├── GPU/
│   │   ├── rectangleGpu.v   # RGB565 矩形裁剪与帧事务生成
│   │   └── gpuFontMemory.v  # CPU/GPU 共用的 8 KiB 图块与 ASCII BSRAM
│   ├── HDMI/
│   │   ├── hdmiClock.v      # 126.667 MHz TMDS 与 25.333 MHz 像素时钟
│   │   ├── hdmiTmdsEncoder.v # 8-bit 视频/控制符号到 10-bit TMDS
│   │   ├── psramHdmiReader.v # front die DMA 与双时钟 BSRAM FIFO
│   │   └── hdmiTx.v         # 640x480 时序、OSER10 与差分输出
│   └── miscmodule/
│       └── ButtonDebounce.v # RESET/START/IRQ 低有效按键消抖
├── tools/
│   └── uart_loader_gui.py   # 图形化程序下载和串口监听工具
├── legacy/
│   └── tests/               # 历史 testbench，不属于当前回归
└── tb/                      # 当前模块与 PSRAM 引脚模型回归
```

本机历史 PSRAM 上板快照和早期 UART 实验被 `.gitignore` 排除，不属于当前
可构建工程。构建位流只使用 `GW1NR9_rv32.gprj` 列出的 RTL 文件。

## Gowin 工程源文件

顶层模块选择 `rv32top`，只需添加：

```text
rv32/rv32top.v
rv32/picorv32/picorv32.v
rv32/busMember/busManager.v
rv32/PSRAM/psramSubsystem.v
rv32/PSRAM/psramSwitcher.v
rv32/PSRAM/psramBackFabric.v
rv32/PSRAM/psramCpuMMIO.v
rv32/PSRAM/psramRequestIngress.v
rv32/PSRAM/psramTxRing.v
rv32/PSRAM/psramTransactionEngine.v
rv32/PSRAM/psramRxRing.v
rv32/PSRAM/psramResponseDispatcher.v
rv32/PSRAM/psramPhy.v
rv32/GPU/rectangleGpu.v
rv32/GPU/gpuFontMemory.v
rv32/busMember/uartProgramMemory.v
rv32/busMember/rv32RegisterRam.v
rv32/busMember/UARTRX.v
rv32/busMember/UARTTX.v
rv32/busMember/UARTTX_MMIO.v
rv32/HDMI/hdmiClock.v
rv32/HDMI/hdmiTmdsEncoder.v
rv32/HDMI/psramHdmiReader.v
rv32/HDMI/hdmiTx.v
rv32/miscmodule/ButtonDebounce.v
```

顶层端口：

| 端口 | 方向 | 说明 |
|---|---|---|
| `clock50MHz` | 输入 | 50 MHz 主时钟 |
| `reset_n` | 输入 | 低有效物理按键，板上默认上拉 |
| `start` | 输入 | 低有效物理按键，确认下载完成并启动 CPU |
| `irq_n` | 输入 | 低有效物理按键，按下产生一拍脉冲，接 PicoRV32 的 irq bit 3（`IRQ_CH0`） |
| `uartRx` | 输入 | 115200 baud、8-N-1 |
| `uartTx` | 输出 | 115200 baud、8-N-1，空闲为高 |
| `trap` | 输出 | PicoRV32 非法指令、地址错误等陷阱指示 |
| `tmds_clk_p/n` | 输出 | HDMI/DVI TMDS 差分像素时钟 |
| `tmds_d_p/n[2:0]` | 输出 | HDMI/DVI TMDS 蓝、绿、红三个差分数据通道 |

引脚位置和 IO 电平标准在板级 CST 中配置。主时钟还应加入 SDC 时序约束：

```tcl
create_clock -name clock50MHz -period 20.000 \
    -waveform {0.000 10.000} [get_ports {clock50MHz}]
```

## 地址空间

| CPU 字节地址 | 大小 | 当前用途 |
|---|---:|---|
| `0x0000_0000`–`0x0000_3fff` | 16 KiB | UART 装载的程序 BSRAM，只供 CPU 读取 |
| `0x0000_4000`–`0x0000_7fff` | 16 KiB | 数据 BSRAM |
| `0x0100_0000`–`0x0100_ffff` | 64 KiB | MMIO 窗口 |
| `0x0300_0000`–`0x0300_0fff` | 4 KiB | HDMI/PSRAM 状态、魔数和 HDMI 使能 |
| `0x0300_1000`–`0x0300_1fff` | 4 KiB | front/back SwapController |
| `0x0300_2000`–`0x0300_2fff` | 4 KiB | CPU 到 BACK PSRAM 的 4 字节事务邮箱 |
| `0x0300_3000`–`0x0300_3fff` | 4 KiB | 素材内存控制页，魔数 FNT2 |
| `0x0300_4000`–`0x0300_57ff` | 6 KiB | 16×16 图块记录，每张含独立调色板 |
| `0x0300_5800`–`0x0300_5fff` | 2 KiB | 128 个 8×16 ASCII 字模 |
| `0x0300_f000`–`0x0300_ffff` | 4 KiB | 矩形、图块、ASCII GPU MMIO |

PicoRV32 的复位入口是 `0x0000_0100`，IRQ 入口位于 `0x0000_0000`，初始栈顶
配置为 `0x0000_8000`。
程序区和数据区各为 `4096 x 32 bit`，两者都带有 Gowin
`syn_ramstyle="block_ram"` 推导属性。存储数组本身不会在复位时清零，以免
破坏 BSRAM 推导；软件不能读取尚未写入的数据 RAM。

PSRAM 两个物理 die 各为 4 MiB。HDMI 独占逻辑 FRONT；CPU 与矩形 GPU 通过
同一对 8 槽事务环访问逻辑 BACK。请求帧固定占 256 字节槽位，前 16 字节是
描述符，后面保存最多 128 字节载荷及逐字节写掩码。同拍 CPU/GPU 冲突采用
轮转选择；整帧提交后严格按环中顺序执行，不存在固定优先级或中途抢占。

CPU 不再拥有 `0x0200_0000` 直映射窗口。软件通过 `PSRAM_Queue_Read32()` 和
`PSRAM_Queue_Write32()` 提交一条 4 字节请求；CPU 邮箱只允许一条在途事务。
执行器把帧拆成 1..64 个 16-bit beat 的物理 burst，自动避开 PSRAM 的
128 字节回绕边界。读突发启动后不能反压，因此 HDMI DMA 只有在异步 FIFO 能容纳
完整 64-beat 突发时才发命令。PHY 上电写 CR0=`0x9FEC`，把器件的回绕长度也
明确设为 128 字节。HDMI 的 64-beat 事务天然按 128 字节对齐；GPU 从任意 X
开始时会先缩短第一笔事务，保证任何一笔写 burst 都不跨 128 字节物理边界。

向 `0x0300_1008` 写 bit 0 只记录交换请求。GPU 忙时 BACK 入口保持开放，允许
同一作业继续生成后续 burst，HDMI 仍重复刷新旧 FRONT；GPU 结束后入口关闭并
排空已提交事务，随后才通知 HDMI 在下一完整帧边界停住并原子换页。因此矩形
不会横跨两颗 die，等待较慢绘制时也不会让显示端半帧断流。没有 HDMI 时可在
同一次写入设置 bit 1，注入启动期软件帧边界。

## HDMI framebuffer

当前视频模式沿用 Tang Nano 9K 例程的 640x480 时序，像素格式为 RGB565。
一帧占 `640 * 480 * 2 = 614400` 字节，从 front die 偏移 `0` 开始存放。
HDMI DMA 每次从 PSRAM 连续读取 64 个 16-bit 像素（128 字节），通过一块
`512 x 16` 真双口 BSRAM 跨到像素时钟域；FIFO 断流时输出黑色并锁存
underflow 调试标志。FIFO 的可读/可写数量按“本拍更新后的本地指针”寄存，
避免队列见底时因计数滞后一拍而多读一个旧像素。

当前固件只运行 BOB 蘑菇动画。先把两颗 die 的帧缓冲填成 RGB565 蓝色
`0x001f`，绘制 16×16 蘑菇和其下方的白色 `BOB`，然后开启 HDMI。
蘑菇与名字一起沿半径 140 像素的圆周运动，256 步一圈，每次等待 HDMI 帧边界换页。

每帧 CPU 先通过素材 MMIO 读取蘑菇的调色板，修改 `palette[2]` 的帽子颜色，
再交给 GPU 绘制；像素索引数据只在启动时装载一次，白色和眼睛颜色保持不变。
帽子按红、黄、绿、青、蓝、紫循环变色。ASCII 前景为 RGXB5515 白色，背景透明。

软件分别记录每颗物理 die 上蘑菇和名字的旧位置。每次在当前 BACK 上用蓝色擦除
旧的 24×34 区域，再绘制新位置并交换，避免双缓冲中残留旧蘑菇和文字。
启动时的 CR0 诊断、CPU 邮箱读写自检、矩形读回自检、按键中断测试及绿色方块动画均已关闭；
保留接口版本检查、PSRAM 初始化等待和绘制/换页错误报告。

RGB565 的有效像素流量约为 `640 * 480 * 2 * 60.3 = 37.0 MB/s`。单个 x8
PSRAM die 在 80 MHz DDR 下的原始数据率为 160 MB/s；HDMI 独占 front die，
不会与 CPU/GPU 的 back die 流量仲裁。

## Rectangle GPU

GPU 页面从 `0x0300_f000` 开始：

| 偏移 | 访问 | 作用 |
|---:|---|---|
| `0x00` | R | magic `0x47505531`（`GPU1`） |
| `0x04` | R | bit 0 busy；bits 31:16 完成计数 |
| `0x08` | R/W | 矩形左上角 X |
| `0x0c` | R/W | 矩形左上角 Y |
| `0x10` | R/W | 宽度 |
| `0x14` | R/W | 高度 |
| `0x18` | R/W | RGB565 颜色 |
| `0x1c` | W | bit 0 start |
| `0x20` | R | `{height=480, width=640}` |

硬件会把矩形裁剪到 framebuffer，按 1280 字节 stride 逐行寻址，再把每行
拆成最多 64 个 RGB565 像素、且不跨 128 字节物理边界的帧事务。纯色数据先进入
TX 环，再由执行器转换成 PHY burst；这一版 GPU 本身不需要像素 BSRAM。bit 0
busy 有效期间，所有写寄存器访问都会被忽略，软件
必须等 idle 后再完整写入下一组参数。软件封装分别位于 `GPU.c`、`SwapController.c` 和
`HDMI_PSRAM.c`。

## 图块和 ASCII GPU

`MODE` 位于 GPU 页 `+0x24`，0 为普通矩形、1 为 16×16 图块、2 为 8×16 ASCII。
`SRC_ADDR` 位于 `+0x28`，接收源记录的完整 CPU MMIO 地址；`+0x2c/+0x30`
分别为 ASCII 前景/背景色，使用 RGXB5515：R[15:11]、G[10:6]、X[5]、B[4:0]，
X=0 透明，X=1 绘制。`+0x34 ERROR` 返回 0 成功、1 参数错误、2 填槽失败、3 执行响应错误。

图块区每张记录占 160 字节，前 32 字节是 16 项 RGB565 调色板，随后 128 字节是
4 bit 像素；索引 0 固定透明，其他索引使用这张图自己的颜色。6 KiB 可放 38 张。
ASCII 区每个字模占 16 字节，每行最高位在左。GPU 直接读取、转换并填槽，
原来的 256 字节工作区已移除。四块素材 BSRAM 的 CPU 访问优先于 GPU 读取。

C 库提供 `GPU_Font_LoadTile()`、`GPU_Font_LoadASCII()`、`GPU_DrawTile()` 和
`GPU_DrawASCII()` 及绘制函数的 Async 版本。完整参数说明在 `GPU.h`、`GPU_Font.h`，
调用示例见 [软件与 RTL 文档](docs/PSRAM_GPU_SOFTWARE_AND_RTL.md)。
`helloworld/main.c` 装载一个蘑菇图块及 B、O 字模，通过 CPU 读改写素材调色板实现循环变色。

2026 年 12 月 3 日扩容版的 route 2 结果为 BSRAM 24/26、CLS 3885/4320，
PSRAM 域 Fmax 83.504 MHz、CPU 域 40.951 MHz，内部 setup/hold 违例均为 0。
本版已经通过引脚模型仿真与固件编译，尚未进行实板验证。

## UART TX MMIO

三个寄存器位于同一个 32 位总线字的不同字节通道：

| CPU 地址 | 访问 | 作用 |
|---|---|---|
| `0x0100_0000` | 写 | 暂存待发送数据 |
| `0x0100_0001` | 写 | 写非零值触发发送 |
| `0x0100_0002` | 读 | `1` 表示空闲，`0` 表示忙 |

如果 UART 正忙，对发送使能字节的写访问会保持 `mem_ready=0`，CPU 自动停在
该总线事务上；上一帧完整停止位发送完后，访问才完成。

## 下载和启动

下载器接收的是原始 `.bin` 字节流，没有包头、长度字段和结束字符。物理
`START` 按键相当于“文件已经发完”的确认信号。镜像最大为 16384 字节；串口
帧错误或继续发送第 16385 字节会进入错误状态，必须复位后重传。

从仓库根目录启动 GUI：

```bash
python3 tools/uart_loader_gui.py
```

上板顺序：

1. 按下并松开 `RESET`，等待复位释放消抖完成。
2. 在 GUI 中选择 `/dev/ttyACM*` 或 `/dev/ttyUSB*` 和 `.bin` 文件。
3. 点击“下载并监听串口”。
4. GUI 提示下载完成后，按下并松开 `START`。
5. CPU 的 UART 输出会直接显示在 GUI 日志框中。

`RESET` 按下后约两级同步器延迟便会停止 CPU；松开必须稳定约 50 ms 才释放。
复位会清除装载长度、错误状态和 `programLoaded`，所以复位后必须重新下载。

## 自检仿真

在本目录运行当前 CPU/GPU/HDMI/PSRAM 回归（需要 Icarus Verilog）：

```bash
bash tb/run_current.sh
```

要包含 PLL 占空比回归，给脚本传入安装版 Gowin
`simlib/gw1n/prim_sim.v` 路径。测试清单与模型限制见
[tb/README.md](tb/README.md) 和
[PSRAM_PIN_MODEL.md](tb/PSRAM_PIN_MODEL.md)。历史
`hi` 整机测试已移入 `legacy/tests/`，不能拿它代表当前 GPU/HDMI 功能。
综合后还应检查时序报告；内部零违例不等于片内 PSRAM I/O 时序已完整约束。

## 外部 Flash 与 UART 特殊程序区

外部 8 MiB Flash 映射到 `0x1000_0000..0x107f_ffff`，控制 MMIO 位于
`0x0300_6000`，由两个独立 2 KiB BSRAM 窗口加速。窗口未命中或忙时，数据
读取返回零并请求 Flash IRQ（bit 4）；标志必须由软件显式清除。接口和擦写
行为见 [Flash 控制器设计](legacy/FLASH_PLAN.md) 与
[软件寄存器定义](hostutil/include/Flash.h)。

UART 装载的低地址 16 KiB 保留为始终驻留的特殊程序存储器，IRQ 入口永久
位于 `0x0000_0000`。`.rodata` 常量已移至 Flash；构建会分别输出 UART
`helloworld_时间.bin` 与外部 Flash `helloworld_flash_相同时间.bin`，后者写
到外部芯片偏移 0。启动时先装入前 4 KiB 常量窗口，再进入 main。

使用 `tools/build_fpga.sh` 构建硬件，位流和匹配布线/时序报告一起归档到
`tools/outputs/`；运行 `tb/run_flash.sh` 验证新控制器及真实 PicoRV32 中断路径。
