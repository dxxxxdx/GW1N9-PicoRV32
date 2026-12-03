# PSRAM 事务环与 FRONT/BACK 双缓冲

## 物理组织

GW1NR-9C 内部的两颗 x8 PSRAM die 保持完全独立：每颗 4 MiB，各有一个
`psramPhy`。复位后的角色固定为：

```text
FRONT = die 1，HDMI 独占读取
BACK  = die 0，CPU/GPU 通过事务环访问
```

交换只翻转角色位，不复制内存。CPU 地址空间中已经没有 4 MiB PSRAM 直映射
窗口；CPU 只能通过 `0x0300_2000` 的事务邮箱访问当前 BACK。

## 时钟和 PHY

- CPU、普通 MMIO：40 MHz
- PSRAM 事务环、Switcher、两颗 PHY：80 MHz
- PSRAM CK：80 MHz，rPLL 相位固定为实测公共窗口 `2..7` 的中点 `5`；
  静态 `DUTYDA_SEL=8` 保持 50% 占空比。PHASE MMIO 目前仅兼容读写，
  不会改变 PLL 相位
- HDMI：25.333 MHz 像素时钟、126.667 MHz TMDS 串行时钟
- CR0：`0x9FEC`，128 字节回绕、latency 3、固定 2x latency、35 Ω 驱动
- 每颗 PHY 上电自行等待约 160 us，再写 CR0；软件不再训练相位

PHY 的命令端口一次处理 `1..64` 个连续 16 位 beat。写端每个 beat 同时带
`w_mask[1:0]`：位为 0 时写对应字节，为 1 时由 RWDS 屏蔽、保留原字节。读流
不能反压，命令发出前必须预留完整返回空间。

## BACK 数据流

```text
CPU 4-byte MMIO --+
                  +--> RequestIngress --> TX Ring --> TransactionEngine
GPU frame port ---+                                      |
                                                         v
                                                  单根 BACK burst
                                                         |
                                                     Switcher
                                                         |
                                                    当前 BACK PHY

CPU 32-bit mailbox <-- ResponseDispatcher <-- RX Ring <--+
GPU response/data  <--+
```

`psramSwitcher` 面向 BACK 只有一根 burst 总线，不知道 CPU/GPU 身份，也不包含
二者仲裁。CPU/GPU 的同拍冲突只在 `psramRequestIngress` 处理：使用轮转选择，一方
拿到槽位后独占填写完整帧，不能被另一方抢走。commit 后严格按 TX 环顺序执行。

TX/RX 各使用一块高云 `SDPX9B`，配置为 `1024 x 18`：

- 8 个槽位，每槽 128 个 18 位字；槽地址为 `{slot[2:0], offset[6:0]}`；
- 低 16 位保存描述符或数据；TX 载荷的高 2 位保存逐字节写掩码；
- 写侧 reserve 后只能写当前槽；完整 commit 前消费者看不到半帧；
- 环深度为 8。满时新描述符不被接受，不覆盖旧事务。

每个固定槽位对应 256 字节协议空间。word 0..7 是 16 字节描述符；当前版本
允许 1..128 个有效载荷字节。奇地址的 128 字节请求会覆盖 65 个对齐半字，
执行器会自动拆分，且每个物理 burst 都不会跨 128 字节回绕边界。

## 请求和完成描述符

请求头：

| word | 内容 |
|---:|---|
| 0 | `0x51`、版本 1、source、read/write |
| 1 | 16 位 tag |
| 2..3 | 22 位字节地址 |
| 4 | 精确字节数 `1..128` |
| 5 | flags |
| 6..7 | 保留 |

完成头使用 `0x52`，带原 tag、原地址、请求长度、实际返回长度、status 和错误
细节。执行器在开始 TX 事务前先 reserve 一个 RX 槽，因此不会出现“已经改写
PSRAM、却因完成环已满而永远收不到完成”的断层。每个已接受请求必有完成帧；
PHY 或填帧超时也会生成错误完成，并置位粘滞错误标志。

CPU 邮箱只允许一个 4 字节请求在途。偶地址映射成两个带掩码半字，奇地址映射
成三个半字；读回由 Dispatcher 重新拼成 32 位。GPU 端可以提交 1..128 字节
事务，并为每个 16 位载荷动态给出两位掩码，后续画字符时可以让突发中任意像素
或字节保持原样。

## 原子换页

SwapController 的动作分三阶段：

1. 软件写 `SWAP_REQUEST`，硬件只记录 pending。
2. 若 GPU 作业仍忙，BACK 入口继续开放，让它生成后续 burst；HDMI 继续刷新旧
   FRONT。GPU 结束后封住新 BACK 请求，排空已提交 TX/RX 事务。
3. BACK 完全 quiescent 后才向 HDMI 拉高交换请求。HDMI 完成本帧最后一个 burst
   后停发下一帧；两颗物理通路都 idle 时，Switcher 原子翻转 FRONT/BACK。

这样一个多 burst 矩形不会写到两颗 die，等待 GPU 时 HDMI 也不会半帧停流。
HDMI 尚未开启的启动阶段，可以把 `SWAP_REQUEST` 和软件帧结束位同时写入，依次
初始化两颗物理 die。

## MMIO 页面

| 页面 | 用途 |
|---|---|
| `0x0300_0000` | `HPSA` 魔数、CR0直读、RWDS轨迹、初始化/忙状态、HDMI enable |
| `0x0300_1000` | `SWP1` 魔数、FRONT/BACK、pending、交换计数 |
| `0x0300_2000` | `PRQ1` CPU 4 字节事务邮箱、TX/RX level、错误状态 |
| `0x0300_3000` | `FNT2` 素材控制页；8 KiB 数据位于 `0x0300_4000..0x0300_5fff` |
| `0x0300_f000` | `GPU1` 矩形、16×16 图块及 ASCII GPU |

软件接口分别在 `HDMI_PSRAM.h`、`SwapController.h`、`PSRAM_Queue.h`、
`GPU_Font.h` 和 `GPU.h`。调用示例与 Verilog 模块关系见
[`docs/PSRAM_GPU_SOFTWARE_AND_RTL.md`](../docs/PSRAM_GPU_SOFTWARE_AND_RTL.md)。
所有页面保留 ASCII 魔数，用于在烧错 bitstream 时尽快停止软件测试。

## HDMI 带宽

640x480 RGB565 的有效读取量约为 `37.0 MB/s`。FRONT die 在 80 MHz DDR 下
原始数据率为 `160 MB/s`，且它不和 BACK 的 CPU/GPU 事务仲裁。HDMI DMA 每次
读取 64 像素/128 字节，先确认 `512 x 16` 双时钟 BSRAM FIFO 能容纳整个突发，
再向 FRONT 发命令。

## 当前时序和资源

高云 V1.9.11.03、GW1NR-LV9QN88PC6/I5 的完整布局布线结果：

- 2026 年 12 月 3 日图块与 ASCII 扩容版（route 2）80 MHz PSRAM 域实际 Fmax：83.504 MHz，内部 setup/hold 负裕量端点 0；
- 40 MHz CPU 域实际 Fmax：40.951 MHz；
- BSRAM：24/26，其中 TX/RX 环各一块，HDMI FIFO 一块，素材四块；CLS 为 3885/4320；
- `build_fpga.tcl` 使用 timing-driven、timing placement 和 timing route 2。

STA 未约束封装内 PSRAM 的数据/RWDS 输入和 CK/CA 输出板级延迟，因此内部
setup/hold 全通过不能单独证明 PSRAM 物理收发时序正确。此前误设静态
`DUTYDA_SEL=13` 时，厂商仿真模型给出 CK 高/低 10.156/2.344 ns；
板上两颗 CR0 都读回 `0xDEAD`。仅改成 `DUTYDA_SEL=8` 后，同一模型给出
6.250/6.250 ns、上升沿 phase 5 不变；实板两颗 CR0 均读回 `0x9FEC`，
CPU 邮箱和 GPU 矩形读回测试通过，HDMI 显示正常。
`0x0300_0020/24` 保存最近
一次直读 CR0 的 24 拍 RWDS IDDR 双沿原始轨迹，`0x0300_0028` 必须读回
`0x52574431`（`RWD1`）才能确认固件与诊断位流匹配。

这个余量不大。继续扩展 GPU 时，应把跨模块 `ready/valid` 先寄存，并避免让远端
数据握手直接参与宽 watchdog 或状态机译码。
