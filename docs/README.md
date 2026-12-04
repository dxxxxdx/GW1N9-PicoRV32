# 项目文档目录

这里说明当前系统如何连接、软件如何使用，以及已有验证能证明哪些行为。单个寄存器的位定义和调用示例集中在 [外设参考手册](../hostutil/include/README.md)，避免架构说明再维护一套不同的寄存器表。

| 文档/图 | 阅读目标 |
| --- | --- |
| [系统软件与 RTL 数据通路](PSRAM_GPU_SOFTWARE_AND_RTL.md) | UART 启动、Flash 常量/窗口、GPU 素材、PSRAM 双缓冲如何配合 |
| [项目总览图](PROJECT_ARCHITECTURE.svg) | 当前顶层、Flash 双窗口、BACK 事务环、FRONT HDMI 的实际连接；框内可点击源码 |
| [GPU 端口图](rectangle-gpu.svg) | rectangleGpu 的三种模式、已连接的素材端口和全部信号组 |
| [验证状态与构建记录](VALIDATION_STATUS.md) | 板测日志、带版本的 PnR 数字、尚未验证的驱动变更 |
| [MMIO 外设手册目录](../hostutil/include/README.md) | 7 个 MMIO 外设及 IRQ/日志配套说明，共66个寄存器宏 |

## 当前实现要点

- 常驻 UART 程序区16 KiB、数据 RAM16 KiB；IRQ 入口为 `0x0`，CPU 复位入口为 `0x100`。
- `_start` 首先裸汇编打印欢迎语和编译版本，再初始化 C 环境及 IRQ/Flash。
- `.rodata` 放在外部8 MiB Flash；两块2 KiB窗口共提供4 KiB驻留内容，控制页为 `0x0300_6000`。
- GPU_Font 已接通 GPU 读取端口，布局为6 KiB图块记录与2 KiB ASCII，没有旧版 scratch 区。
- rectangleGpu 支持纯色矩形、16×16独立调色板图块、8×16 ASCII，输出写往逻辑 BACK。
- FRONT/BACK 是两颗物理 PSRAM die 的角色，交换只改路由，不复制显存。
- CH1 固定分发到 `Flash_IRQ`；该软件策略调整尚未编译/回归，具体边界见验证状态记录。

## 读图约定

项目总览按功能分区，图中的“CPU”与“busManager”始终通过原生总线交互。程序 RAM、数据 RAM、外设控制页和 Flash 数据区都是路由目标；图中用分区承接箭头避免跨整页画大量总线分支。

颜色区分 CPU/MMIO、BACK 事务、FRONT 显示、控制和 Flash IRQ；箭头文字给出实际用途。GPU 详细图中的“入/出”均以 rectangleGpu 为参照。图中端口连接以源码为依据，不表示所有信号均同拍或无等待。

SVG 是可缩放矢量源文件，建议单独打开后缩放查看；链接使用仓库内相对路径。两图由 [update_diagrams.py](update_diagrams.py) 生成，更新结构/端口时修改脚本后运行 `python3 docs/update_diagrams.py`，再检查图中文字、箭头与链接。

## 更新与验证约定

资源利用率和 Fmax 必须注明属于哪次 FPGA 构建，不能把旧24/26 BSRAM版本当作当前含 Flash 的资源数据。板上自检通过、模型回归通过、内部 STA 通过是不同证据，各自边界见 [验证状态](VALIDATION_STATUS.md)。

本次只更新文档及图示，没有编译固件/位流，也没有执行硬件回归。
