# 系统软件与 RTL：Flash、PSRAM 双缓冲和 GPU

本文从当前 `rv32top.v`、总线、启动代码和 C 库说明系统怎样协作。逐寄存器说明见 [MMIO 外设手册](../hostutil/include/README.md)，构建/板测结论见 [验证状态](VALIDATION_STATUS.md)。

## 1. 系统分工

| 存储/外设 | 当前职责 |
| --- | --- |
| 16 KiB UART 程序 BSRAM | IRQ入口、启动和常驻代码、`.data`装载镜像 |
| 16 KiB 数据 BSRAM | `.data/.bss`、栈、测试备份和诊断状态 |
| 外部8 MiB SPI Flash | `.rodata`、素材及应用安排的持久内容 |
| 两个2 KiB Flash窗口 | CPU能快速读写/取指的驻留页，另含执行标签 |
| 8 KiB GPU素材BSRAM | 6 KiB图块记录、2 KiB ASCII字模，CPU写入、GPU读取 |
| 两颗各4 MiB PSRAM die | 一颗为FRONT供HDMI读取，另一颗为BACK供CPU/GPU绘制 |

Flash窗口、GPU素材BSRAM和PSRAM帧缓冲是三种不同的存储。GPU不会直接从Flash绘制；CPU应先把有效、驻留的Flash素材复制到GPU_Font区，再向GPU提交完整素材地址。

## 2. CPU 地址与时钟

| CPU 字节地址 | 用途 |
| --- | --- |
| `0x0000_0000..0x0000_00ff` | IRQ入口，固定0x0 |
| `0x0000_0100..0x0000_3fff` | `_start`（0x100）、`.text`、`.data`装载镜像 |
| `0x0000_4000..0x0000_7fff` | 数据RAM，栈顶0x8000 |
| `0x0100_0000..0x0100_ffff` | UART页，当前使用首个总线字的三个字节 |
| `0x0300_0000..0x0300_0fff` | HDMI/PSRAM管理与CR0诊断 |
| `0x0300_1000..0x0300_1fff` | FRONT/BACK交换控制 |
| `0x0300_2000..0x0300_2fff` | CPU到BACK的4字节事务邮箱 |
| `0x0300_3000..0x0300_3fff` | FNT2素材控制页 |
| `0x0300_4000..0x0300_57ff` | 6 KiB图块记录 |
| `0x0300_5800..0x0300_5fff` | 2 KiB ASCII字模 |
| `0x0300_6000..0x0300_6fff` | Flash控制MMIO |
| `0x0300_f000..0x0300_ffff` | 三模式GPU控制 |
| `0x1000_0000..0x107f_ffff` | 8 MiB Flash数据区，仅驻留窗口可直接访问 |
| `0x1080_0000..0x187f_ffff` | 后续128 MiB扩容预留，当前不可访问 |

旧 `0x0200_0000` PSRAM直映射窗口不属于当前接口。总线中历史名字 `flash_*` 实际连接低地址UART程序RAM，外部Flash使用单独的 `spiflash_*`/`spiflashcfg_*`。

| 时钟 | 当前用途 |
| --- | --- |
| 50 MHz | 板载晶振输入 |
| 40 MHz | CPU、总线、MMIO、Flash控制器 |
| 80 MHz | PSRAM PHY、事务环、GPU绘制；PSRAM CK使用固定相位5 |
| 25.333 MHz | HDMI像素，640×480有效区，800×525总时序 |
| 126.667 MHz | TMDS串行化 |
| 10 MHz | 外部Flash SCK，SPI Mode 0 |

PSRAM PLL当前固定 `PSDA_SEL=5`、`DUTYDA_SEL=8`。PHASE/TIMING寄存器保留配置读回，但不会改变当前实际CK相位/PHY采样策略，不能将读回值当成运行时训练结果。

## 3. 下载、启动和当前 main 行为

1. JTAG加载含Flash控制器的配套位流。
2. 按RESET，UART以115200、8-N-1发送 `helloworld_版本.bin`，最多16 KiB；START后CPU从0x100运行。
3. `_start`先用裸汇编输出版本与欢迎语，只取指和访问UART，不依赖数据RAM/栈/Flash。
4. 设置gp/sp、复制`.data`、清`.bss`，再调用IRQ_Init和Flash_Init，预装前两个Flash常量窗口。
5. 等两颗PSRAM就绪后进入main，先做UART Flash自检，再决定是否运行BOB蘑菇动画。

`helloworld_flash_版本.bin` 是另一个输出，包含链接到Flash的常量，从芯片偏移0写入；它不能当UART程序下载。程序和常量之间相隔256 MiB，不能直接展平两个链接区作为UART镜像。

空白Flash也能运行硬件自检。自检完成后缺少配套素材时，当前main打印 `DISPLAY SKIP NO ASSETS` 并停驻常驻程序区，**不会自动改跑无素材矩形演示**。有有效素材且硬件状态安全时，继续原蓝底、圆周移动、帽子变色的BOB动画。

当前固定Flash_IRQ的策略调整尚未编译/回归，以上是当前源码控制流程；已验证的具体版本另见状态文档。

## 4. Flash页、权限与中断

CPU地址始终等于 `FLASH_CPU_BASE + 芯片偏移`。LOAD只改变某个2 KiB页是否驻留，不重新编号8 MiB数据区。普通CPU写只改BSRAM并置脏，COMMIT才实际擦写Flash。

```text
LOAD：物理Flash → 2 KiB窗口
CPU store：修改窗口数据/执行位 → DIRTY
COMMIT：另一窗口立即失效 → 读物理另一半 → 擦4 KiB → 写16页 → 整扇区校验
```

另一窗口原来的脏修改不会在COMMIT时写回；硬件保留的是芯片内真实的另半扇区。CPU部分写先读取、合并所选字节和执行位，再完整写18位BSRAM单元，两个物理写之间留空拍。

未命中或控制器忙时，失败数据load先返回0，失败store被丢弃，然后触发Flash IRQ。不可执行取指返回自循环指令，不能执行被拒绝真实字节。IRQ完成换窗不会补改原load的结果，也不会自动重放store。

执行位存在BSRAM而非Flash本体：ENABLEEXE控制后续CPU写，LOAD_EXE控制整窗换入，均不追溯授权旧字节。32位取指需四个字节全部允许执行。

CH1接core bit4，为电平源。分发器现固定调用Flash.c中的 `Flash_IRQ`，默认未命中先用无效窗口，再轮换干净窗口；BUSY有限等待，两窗都脏时报告失败，不自动提交或丢弃。NX不自动授权，未恢复取指会屏蔽CH1以避免重复进入。应用通过事件记录和回调扩展策略。

同步Flash命令保护参数设置/提交/结果读取期间的CH1状态；其他中断或直接MMIO操作仍不能交错改共享命令寄存器。中断代码和日志所需数据应常驻UART程序区/DATA_RAM，不能依赖忙碌或未驻留的Flash常量。

详见 [Flash](../hostutil/include/Flash.md)、[IRQ](../hostutil/include/IRQ.md)、[FirmwareLog](../hostutil/include/FirmwareLog.md)。

## 5. 显示初始化和运行时换页

HDMI独占FRONT，CPU邮箱/GPU使用BACK。交换只变映射，不复制614400字节图像。复位FRONT=die1、BACK=die0；应在HDMI关闭时依次初始化两颗die，再开启显示。

下面是可供应用选用的无素材矩形初始化例程，不是当前main已经启用的兜底分支：

```c
#include "GPU.h"
#include "HDMI_PSRAM.h"
#include "SwapController.h"

int framebuffer_start(void)
{
    if (HDMI_PSRAM_MAGIC_REG != HDMI_PSRAM_MAGIC_EXPECTED ||
        GPU_MAGIC_REG != GPU_MAGIC_EXPECTED ||
        SWAP_CONTROLLER_MAGIC_REG != SWAP_CONTROLLER_MAGIC_EXPECTED)
        return 0;
    HDMI_PSRAM_CTRL_REG = 0u;
    HDMI_PSRAM_WaitReady();
    for (uint32_t die = 0; die < 2u; ++die) {
        if (!SwapController_SelectBackBeforeHDMI(die, 4000000u)) return 0;
        GPU_FillRectangle(0u, 0u, HDMI_WIDTH, HDMI_HEIGHT, 0x001fu);
        if (GPU_GetError() != GPU_ERROR_NONE) return 0;
    }
    HDMI_PSRAM_Enable();
    return 1;
}

int show_rectangle(void)
{
    GPU_FillRectangle(100u, 80u, 64u, 48u, 0x07e0u);
    if (GPU_GetError() != GPU_ERROR_NONE) return 0;
    return SwapController_SwapAtHDMIFrame(4000000u);
}
```

WaitReady和GPU阻塞绘制没有软件超时；Swap的预算是轮询次数，耗尽也不取消已提交交换。运行时应等真实帧末，启动时才使用软件帧末。

动画需分别保存每颗物理die的旧坐标。交换后新BACK是先前FRONT，不应只用一组全局“上一帧位置”来擦除两个缓冲。

## 6. 图块、ASCII与CPU邮箱

GPU_Font当前接口为FNT2，GPU读取端口已在顶层完整连接。8 KiB中前6 KiB放38条完整图块记录，余64字节不构成第39条；后2 KiB放128个ASCII字模。没有旧版1792字节字模区和256字节scratch。

每张16×16图块160字节：32字节RGB565调色板和128字节4 bit像素索引。高半字节在左；索引0固定透明。ASCII为8×16、一行1字节、bit7在左，前景/背景为RGXB5515，bit5控制透明，最终转换成RGB565。

```c
#include "GPU.h"
#include "GPU_Font.h"

int show_assets(const GPU_Tile *tile, const uint8_t glyph[16])
{
    uint32_t tile_address = GPU_TileAddress(0u);
    uint32_t glyph_address = GPU_ASCIIAddress('A');
    GPU_WaitIdle();
    if (!GPU_Font_LoadTile(tile_address, tile) ||
        !GPU_Font_LoadASCII(glyph_address, glyph)) return 0;
    if (!GPU_DrawTile(60u, 20u, tile_address)) return 0;
    return GPU_DrawASCII(80u, 20u, glyph_address,
                         GPU_RGXB_RED, GPU_RGXB_TRANSPARENT);
}
```

源数组须在可访问内存中。源在Flash时先安排驻留或分块复制，装载函数不会重试失败源load。写素材前等GPU空闲，避免新旧内容混合。

GPU的源参数是完整CPU素材地址；GPU_Font的Words/Bytes接口则使用相对 `GPU_FONT_DATA_BASE` 的字节偏移，不能混用。Async只说明提交，BUSY清零后仍须检查ERROR；忙时参数/START虽然应答，但会被忽略。

CPU少量读写使用 `PSRAM_Queue_Read32/Write32`，参数为当前BACK内的字节偏移，固定访问4字节，允许奇起点、最大起点 `0x3ffffc`。写掩码1写0保留；完成后需释放邮箱，C库会处理完整流程。库无软件超时，不能与未消费的手工请求混用。

CR0直接诊断绕过事务环，读对CR0不能证明邮箱或帧缓冲路径已经正确。详细流程见 [GPU](../hostutil/include/GPU.md)、[GPU_Font](../hostutil/include/GPU_Font.md)、[PSRAM_Queue](../hostutil/include/PSRAM_Queue.md)、[SwapController](../hostutil/include/SwapController.md)。

## 7. RTL 数据流和时钟域

```text
CPU40MHz MMIO → psramCpuMMIO → 请求CDC ─┐
                                       ├→ RequestIngress → TX ring → Engine → Switcher → BACK PHY
rectangleGpu 80MHz绘制 → 描述符/像素 ───┘                         |
         ↑                                                      v
gpuFontMemory → 调色板/源字 → 像素             CPU/GPU ← Dispatcher ← RX ring

FRONT PHY → psramHdmiReader → async FIFO → hdmiTx/TMDS → 显示器
                 ↑                                    |
                 └──────── 换页请求 / 帧末屏障 ─────────┘
```

CPU/GPU同时申请BACK时轮转仲裁。TX/RX环各8槽，每槽128个18位单元；先预留、填完整头/载荷，commit后才可见。执行器先预留完成空间，按序拆成最多128字节的物理突发，且不跨PSRAM的128字节回绕边界。

GPU在40MHz侧锁存一条作业，通过toggle握手交到80MHz绘制侧。后者裁剪、按1280字节行距生成地址；图块先读独立调色板，像素经源字/输出像素寄存器直接填事务环，不展开整幅中转图像。

每笔GPU突发依次经过描述符握手、写载荷、TX提交和RX完成回包，检查方向/tag/状态后才继续。`gpu_w_mask`的1表示抑制写，与CPU邮箱STROBE的1表示写不同；透明像素使用抑制掩码。

换页先等GPU作业完成，再封住新BACK请求并排空事务，随后让HDMI在完整帧边界停住，最后等待物理通路空闲并翻转角色。HDMI的FRONT读不经过CPU/GPU事务环；读突发开始后不能反压，须提前预留FIFO空间。

HDMI使用512×16跨时钟BSRAM FIFO连接80MHz读帧域与25.333MHz像素域，再经TMDS编码、OSER10和差分输出。图示详见 [总览SVG](PROJECT_ARCHITECTURE.svg) 与 [GPU端口SVG](rectangle-gpu.svg)。

## 8. 构建与验证入口

固件目标为CMake的 `firmware`，硬件入口为 `tools/build_fpga.sh`。构建产物按北京时间归档到 `tools/outputs/`，位流与匹配报告保留同次PnR来源；软件镜像与Flash常量分开导出。

寄存器手册、启动说明不代替验证。当前26/26 BSRAM资源数据、已收到的十项Flash板测、裸汇编启动专测，以及新固定IRQ策略尚未验证的边界，都集中维护在 [VALIDATION_STATUS.md](VALIDATION_STATUS.md)。本次文档更新没有编译固件/位流，也没有执行回归。

[返回文档目录](README.md)
