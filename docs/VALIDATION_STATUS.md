# 验证状态与构建记录

本文件按版本记录证据。它不把“源码已经写好”“旧版测试通过”和“当前源码已经重新验证”当成同一件事。

## 1. 当前结论

| 范围 | 已有证据 | 结论边界 |
| --- | --- | --- |
| Flash 连续 SW/SB/SH 修正 | 用户回传 FW `20261204_124020` 十项自检全部通过，第3项为 `A1EE7F44` | 证明该次板上测试序列通过；不据此断言原低位损坏的物理根因已经确证 |
| Flash 读写、故障 IRQ、执行标签、扇区恢复 | 同一日志为 `DONE p=10 f=0 r=1` | 自检采用当时的测试专用 IRQ 处理逻辑 |
| 最早裸汇编欢迎行 | FW `20261204_132951` 真实 PicoRV32 启动专测及完整 Flash 回归 | 专测禁止首行结束前的非 UART 数据访问；该版本最早输出尚无已记录的实板回传 |
| 固定 `Flash_IRQ`、自动换窗、回调与同步命令保护 | 当前 Flash.c / IRQ.c / FlashSelfTest.c 源码 | 按要求尚未编译或回归；不能沿用上述旧自检的通过结论 |
| GPU/PSRAM/HDMI 原有数据路径 | 既有模块、CPU库和双 die 引脚模型回归记录 | 模型不覆盖模拟采样、电压温度及完整板级 I/O 时序；当前有素材动画仍需对应显示验证 |
| 当前含Flash硬件资源与内部时序 | FPGA 构建 `20261204_123332` 的归档报告 | 下列数字只属于该次 PnR，不是对所有后续构建的承诺 |

## 2. 用户回传的实板日志

以下为用户提供的 FW `20261204_124020` 日志，**不是本次文档更新重新运行的结果**：

```text
[FW 20261204_124020] Welcome to GW1NR9 RISC-V
[FW 20261204_124020] [FLASH] BEGIN 007FF000
[FW 20261204_124020] [FLASH] 1 PASS 00EF4017
[FW 20261204_124020] [FLASH] 2 PASS 6D2B79F5
[FW 20261204_124020] [FLASH] 3 PASS A1EE7F44
[FW 20261204_124020] [FLASH] 4 PASS 00000001
[FW 20261204_124020] [FLASH] 5 PASS 00000001
[FW 20261204_124020] [FLASH] 6 PASS 00000072
[FW 20261204_124020] [FLASH] 7 PASS 0000002A
[FW 20261204_124020] [FLASH] 8 PASS 0000015F
[FW 20261204_124020] [FLASH] 9 PASS A55AC33C
[FW 20261204_124020] [FLASH] 10 PASS 6D2B79F5
[FW 20261204_124020] [FLASH] DONE p=10 f=0 r=1
[FW 20261204_124020] [FLASH] DISPLAY SKIP NO ASSETS
```

其中 p/f 为通过/失败项数，r=1表示未留下自检的物理修改。测试1..10的定义见 [FLASH_SELF_TEST.txt](../helloworld/FLASH_SELF_TEST.txt)。缺少素材没有使这些硬件测试失败，但也没有验证屏幕动画。

该次固件进入常驻循环，是 main 对“缺少屏幕素材”的现有处理，并不是 LOAD 或 COMMIT 尚未完成。当前源码仍没有自动改跑无素材矩形演示的分支。

归档 manifest 在交付时写的 `hardware_tested=false` 属于当时状态；上面的用户板测是之后收到的证据。本文件记录后续结果，不篡改既有归档。

## 3. FPGA 构建记录

原始硬件导出为 `GW1NR9_rv32_20261204_123332.fs`，与 FW `20261204_124020` 配套归档时使用 `GW1NR9_rv32_20261204_124020.fs` 文件名；两者位流内容相同。

| 项目 | 该次报告数值 |
| --- | --- |
| Logic | 6996 / 8640 |
| Register | 4597 / 6771 |
| CLS | 4097 / 4320 |
| BSRAM | **26 / 26** |
| rPLL | 2 / 2 |
| Setup violated endpoints | 0 |
| Hold violated endpoints | 0 |

| 时钟 | 约束频率 | 该次 Actual Fmax |
| --- | --- | --- |
| systemClk40 | 40.000 MHz | 40.069 MHz |
| psramClk80 | 80.000 MHz | 80.400 MHz |
| hdmiSerial126 | 126.667 MHz | 338.649 MHz |
| hdmiPixel25 | 25.333 MHz | 28.297 MHz |

来源为 `tools/outputs/GW1NR9_rv32_20261204_123332_reports/pnr/` 中的资源报告、`.tr` 与 STA HTML。这些是本机按约定保留的构建产物，目录被 Git 忽略，克隆仓库后未必存在。

截至2026-12-04文档核对，该归档列出的33个硬件/工程文件（RTL、GPRJ、CST、SDC和 `build_fpga.tcl`）与当前文件指纹一致；软件和 testbench 后续有变化。本次没有重新综合、布局布线或跑 STA。Actual Fmax 是该次内部时序估计，不是把实际时钟设为该值的建议，也不等同于外部 PSRAM/SPI 板级时序保证。

旧文档中的 BSRAM24/26、CLS3885/4320、CPU40.951MHz、PSRAM83.504MHz属于加入当前Flash窗口之前的历史版本，不再用作当前顶层资源摘要。

## 4. 现有验证入口

以下列出已有脚本和覆盖面，**本次没有执行这些命令**：

| 入口 | 主要覆盖 |
| --- | --- |
| [tb/run_current.sh](../tb/run_current.sh) | 地址路由、UART、PSRAM PHY/事务环、GPU素材、HDMI与交换路径 |
| [tb/run_flash.sh](../tb/run_flash.sh) | 官方BSRAM模型、窗口/掩码/权限、真实CPU IRQ、编译固件与裸欢迎行 |
| [tb/run_gpu_library.sh](../tb/run_gpu_library.sh) | 主机模拟MMIO区上的GPU/素材C库参数和布局检查 |
| [tb/test_uart_loader.py](../tb/test_uart_loader.py) | UART下载GUI的伪终端传输、会话与界面响应检查 |
| [tools/build_fpga.sh](../tools/build_fpga.sh) | 当前工程构建、内部时序门禁、位流与匹配报告归档 |

当前自检通过应用回调继续观察固定 Flash_IRQ 的事件，但诊断期间关闭默认自动换窗。因此，即使未来旧自检重跑通过，也不自动证明默认缺页替换、两窗都脏、NX未恢复屏蔽和回调恢复等所有新策略都已覆盖。

## 5. 更新本文件时应保留的区分

新记录应写清固件版本、配套位流/原始构建、实际运行的验证入口与结果。只有时间后缀更晚的文件，不足以证明它已经验证；同样不能用旧报告证明改过RTL的新位流时序通过。

早期时钟/CR0排查经验可以作为背景，但不能替代当前构建证据。PSRAM/SPI外部时序、供电和器件行为仍需实板验证，内部STA和数字模型各有自己的覆盖边界。

[返回文档目录](README.md)
