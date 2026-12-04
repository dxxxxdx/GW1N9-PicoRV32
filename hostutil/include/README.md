# RV32 外设参考手册

这里按 MCU 参考手册的方式说明当前工程的外设：先看功能和操作顺序，再查寄存器表、位定义与程序示例。文档对应同目录的 C 库以及当前 RTL，不代表某个历史位流一定实现了全部接口。

## 1. 手册目录与地址分配

| 手册 | CPU 地址范围 | 用途 |
| --- | --- | --- |
| [UART](UART.md) | `0x0100_0000..0x0100_ffff` 中的首个字 | 串口发送，三个字节寄存器 |
| [HDMI_PSRAM](HDMI_PSRAM.md) | `0x0300_0000..0x0300_0fff` | PSRAM 初始化状态、CR0 诊断、HDMI 使能 |
| [SwapController](SwapController.md) | `0x0300_1000..0x0300_1fff` | FRONT/BACK 帧缓冲交换 |
| [PSRAM_Queue](PSRAM_Queue.md) | `0x0300_2000..0x0300_2fff` | CPU 到 BACK PSRAM 的事务邮箱 |
| [GPU_Font](GPU_Font.md) | 控制页 `0x0300_3000..0x0300_3fff`；数据区 `0x0300_4000..0x0300_5fff` | 图块、独立调色板和 ASCII 字模 |
| [Flash](Flash.md) | 控制页 `0x0300_6000..0x0300_6fff`；存储区 `0x1000_0000..0x107f_ffff` | 外部 Flash 的两个 2 KiB 窗口与擦写 |
| [GPU](GPU.md) | `0x0300_f000..0x0300_ffff` | 矩形、图块和 ASCII 绘制 |

这七项是有实际 MMIO 地址的外设。另有两份软件配套手册：

| 手册 | 性质 | 主要内容 |
| --- | --- | --- |
| [IRQ](IRQ.md) | PicoRV32 私有指令接口，没有中断控制器 MMIO 页 | 通道号、屏蔽、固定 Flash IRQ 入口、应用 handler |
| [FirmwareLog](FirmwareLog.md) | UART 上的软件日志层，没有独立寄存器 | 版本前缀、最早汇编输出、Flash 忙时的日志 |

## 2. 寄存器表的读法

| 记号 | 含义 | 软件操作 |
| --- | --- | --- |
| R | 只读 | 读取状态或常量；写入不作为有效配置 |
| RW | 可读写 | 写入配置，通常可读回保存值 |
| W | 只写 | 用规定值发命令；各章注明读回值 |
| W1C | 写 1 清除 | 清哪些位就直接写哪些位，不做普通读改写 |
| W1P | 写 1 触发动作 | 每次有效写产生一次操作，不需要再写 0 |
| 保留 | 不属于软件接口 | 写入时置 0，不依赖其读值或可能存在的地址镜像 |

“偏移”相对于该章的外设基址。除 UART 的三个 **8 位**寄存器，以及 GPU_Font 支持字节访问的数据区外，库使用对齐的 **32 位**寄存器访问。头文件中的 `volatile` 保证访问实际发生，不等于互斥锁或事务已完成。

复位值指 **RTL 外设复位**时的值；解除复位后，实时状态会随初始化和跨时钟同步变化。它也不同于 `Flash_Init()` 等库初始化之后的状态。BSRAM、PSRAM 和外部 Flash 的内容不因软件初始化或普通控制器复位自动清空。

## 3. 最容易混淆的三种地址

| 参数形式 | 示例 | 实际含义 |
| --- | --- | --- |
| 完整 CPU 地址 | `0x1000_2800` | CPU 总线上可以译码的地址 |
| 存储区内字节偏移 | `Flash_Load(0, 0x2800, 0)` | Flash 芯片内偏移，不再加 CPU 基址 |
| 槽位/通道编号 | `GPU_TileAddress(3)`、`IRQ_Enable(IRQ_CH1)` | 编号；不是地址，也不是位掩码 |

PSRAM 邮箱的偏移属于**当前逻辑 BACK die**；交换后，相同偏移指向另一颗物理 die。GPU 的素材源参数则是**完整的素材 MMIO 地址**，不能传 Flash 偏移或图块编号。

## 4. 显示相关外设如何配合

```text
HDMI_PSRAM：确认两颗 PSRAM 就绪，最后开启显示
       |
GPU_Font：将素材装入片内 BSRAM ──> GPU：绘制到逻辑 BACK
                                      |
PSRAM_Queue：CPU 读写逻辑 BACK          |
                                      v
SwapController：在帧边界交换 FRONT/BACK
                                      |
                                      v
HDMI：读取新的 FRONT
```

常用启动顺序：

1. 由启动代码准备 UART 程序区、数据 RAM 和中断。
2. 等 PSRAM 两颗 die 完成初始化。
3. 在 HDMI 关闭时，依次将两颗物理 die 选为 BACK，并初始化两份帧缓冲。
4. 需要图块或文字时，先装入 GPU_Font 素材区。
5. 开启 HDMI；每帧画 BACK，再请求真实帧边界交换。

## 5. 应答、完成和错误是三件事

- UART ENABLE 的总线应答：发送器接收了一个字节，停止位可能还未发完。
- PSRAM COMMAND 的总线应答：请求被提交，须等 `RESPONSE_VALID` 才拿到完成结果。
- GPU START 的总线应答：作业启动，须等 `BUSY=0` 再检查 `ERROR`。
- Swap CTRL 的总线应答：交换被请求，须等交换计数改变确认完成。
- Flash COMMAND 的总线应答：命令被接收或拒绝，须结合 `BUSY` 和 `RESULT` 判断。

有轮询预算的接口，其预算单位通常是**CPU 轮询次数**，不是毫秒；超时也不会自动取消硬件已经接受的事务。具体规则见各外设章节。

## 6. 常驻代码与数据约定

UART 装载的 `0x0000_0000..0x0000_3fff` 是常驻程序区：IRQ 入口在 `0x0`，`_start` 在 `0x100`。数据 RAM 为 `0x0000_4000..0x0000_7fff`，`.rodata` 链接到外部 Flash。

因此，中断和 Flash 忙时使用的字符串、表格及缓冲区必须放在可访问的数据 RAM，或用指令立即数构造。文档中的可写 `static char[]`、`GPU_Tile` 和字模数组是有意这样声明的。普通 `const` 或字符串字面量可能位于未驻留的 Flash 页。

当前源码中的固定 `Flash_IRQ` 策略变更尚未按本轮要求进行编译或回归；手册说明其源码行为，不把旧固件测试结果算作新驱动验证。本次仅新增文档，示例片段未另行编译，运行前应满足各节列出的初始化和单调用方条件。

## 7. 实现入口

- 库接口：各章同名 `.h/.c`。
- 地址译码：[busManager.v](../../rv32/busMember/busManager.v)。
- 外设连接与时钟：[rv32top.v](../../rv32/rv32top.v)。
- 程序与常量布局：[dxxdxLink.ld](../dxxdx_start_ld/dxxdxLink.ld)。
- 显示系统整体结构：[PSRAM_GPU_SOFTWARE_AND_RTL.md](../../docs/PSRAM_GPU_SOFTWARE_AND_RTL.md)。
