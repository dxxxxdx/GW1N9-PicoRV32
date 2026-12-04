# 外部 SPI Flash 双窗口控制器

## 1. 功能概述

CPU 总线上保留一个 8 MiB Flash 地址区，CPU 地址与芯片偏移一一对应。但硬件只有两个各 2 KiB 的 BSRAM 驻留窗口，CPU 能直接读写的内容合计只有 4 KiB。

```text
CPU 0x1000_0000 + 偏移  ──> 地址命中检查 ──> 窗口0 / 窗口1 BSRAM
                                      未命中/忙/不可执行 ──> Flash IRQ

LOAD：芯片 ──SPI──> 指定窗口
普通 store：只修改窗口，置 DIRTY
COMMIT：以一个窗口为源，执行物理扇区擦除、编程和读回校验
```

这不是硬件透明 cache，也不是每次 load 都直接发 SPI。窗口位置由软件配置，当前 C 驱动的固定 `Flash_IRQ` 还提供默认的缺页换窗策略。

当前顶层系统时钟为 40 MHz，SPI 使用单线 Mode 0、SCK 10 MHz。复位后窗口均无效；`Flash_Init()` 读取 ID 并预装芯片偏移 `0x0000` 和 `0x0800`。

## 2. 地址与容量

| 区域 | CPU 地址/大小 | 含义 |
| --- | --- | --- |
| 控制页 | `0x0300_6000..0x0300_6fff` | 下列 MMIO 寄存器 |
| 当前 Flash | `0x1000_0000..0x107f_ffff`，8 MiB | 只有命中的有效窗口可直接访问 |
| 扩容预留 | `0x1080_0000..0x187f_ffff`，128 MiB | 当前不可访问，不会截低位映射到现有芯片 |
| 窗口 0/1 | 各 2048 字节 | 可独立驻留不相邻的芯片区域 |

```text
芯片偏移 = CPU 地址 - FLASH_CPU_BASE
FLASH_CPU_BASE = 0x1000_0000
FLASH_CAPACITY = 0x0080_0000
```

例如 `Flash_Load(0, 0x2800, 0)` 装入芯片 `[0x2800,0x2fff]`，CPU 随后访问的是 `0x1000_2800..0x1000_2fff`。窗口不是另一个固定的 4 KiB 地址别名。

## 3. 寄存器总表

基址 `FLASH_CFG_BASE=0x0300_6000`，均使用对齐的 32 位访问。表中是 RTL 复位值，不是 Flash_Init 完成后的值。

| 偏移 | C 宏 | 访问 | RTL 复位/固定值 | 含义 |
| --- | --- | --- | --- | --- |
| `0x00` | `FLASH_ID_REG` | R | `0x464c_5331` | 接口标识 `FLS1` |
| `0x04` | `FLASH_STATUS_REG` | R | `0` | 忙阶段、总忙、窗口有效/脏状态 |
| `0x08` | `FLASH_COMMAND_REG` | W | 读为 0 | 命令码，不是位掩码 |
| `0x0c` | `FLASH_WINDOW_REG` | RW | `0` | 后续命令选择窗口 0/1 |
| `0x10` | `FLASH_REQUEST0_REG` | RW | `0x0000_0000` | 窗口0下次请求偏移 |
| `0x14` | `FLASH_REQUEST1_REG` | RW | `0x0000_0800` | 窗口1下次请求偏移 |
| `0x18` | `FLASH_ACTIVE0_REG` | R | `0` | 窗口0当前驻留偏移，须配合 VALID |
| `0x1c` | `FLASH_ACTIVE1_REG` | R | `0` | 窗口1当前驻留偏移，须配合 VALID |
| `0x20` | `FLASH_WINDOWS_REG` | R | `0` | 两窗口 VALID 和 DIRTY |
| `0x24` | `FLASH_ENABLEEXE_REG` | RW | `0` | 后续 CPU 写入的执行标记 |
| `0x28` | `FLASH_FLAGS_REG` | R | `0` | 粘滞访问故障/命令事件 |
| `0x2c` | `FLASH_ACK_REG` | W1C | 读为 0 | 清除指定 FLAGS 位 |
| `0x30` | `FLASH_FAULT_ADDR_REG` | R | `0` | 锁存的完整 CPU 故障地址 |
| `0x34` | `FLASH_FAULT_INFO_REG` | R | `0` | 故障访问类型及写字节掩码 |
| `0x38` | `FLASH_FAULT_DATA_REG` | R | `0` | 故障访问的写数据 |
| `0x3c` | `FLASH_RESULT_REG` | R | `0` | 最近命令结果 |
| `0x40` | `FLASH_LOAD_EXE_REG` | RW | `0` | 后续 LOAD 整窗执行标记 |
| `0x44` | `FLASH_JEDEC_REG` | R | `0` | 最近 READ_ID 的低24位结果 |
| `0x48` | `FLASH_IRQ_ENABLE_REG` | RW | `0x0000_000f` | 低四个故障 IRQ 使能 |
| `0x4c` | `FLASH_CAPACITY_REG` | R | `0x0080_0000` | 当前硬件支持容量，单位字节 |

REQUEST0/1 为完整 32 位可写暂存值。WINDOW、ENABLEEXE、LOAD_EXE 仅使用 bit0；COMMAND、ACK、IRQ_ENABLE 的控制写也需要最低字节写使能。未列出的高位写 0。

## 4. 状态与窗口寄存器

### 4.1 STATUS

| 位 | 字段/宏 | 含义 |
| --- | --- | --- |
| 0 | `FLASH_BUSY_OTHER` | 命令处于准备、ID、清缓存等其他阶段 |
| 1 | `FLASH_BUSY_READ` | 读取/校验阶段，包括 COMMIT 的保留半区读取和校验 |
| 2 | `FLASH_BUSY_ERASE` | 擦除阶段 |
| 3 | `FLASH_BUSY_PROGRAM` | 页编程阶段 |
| 4 | `FLASH_BUSY` | 有命令在进行 |
| 5 / 6 | VALID0 / VALID1 | 两窗口有效 |
| 7 / 8 | DIRTY0 / DIRTY1 | 两窗口被修改 |
| `[31:9]` | 保留 | 读 0 |

低四位描述当前阶段，不是整条命令是否已经经过这些阶段的历史记录。需要观察全过程时，软件可将多次状态读数 OR 累积。**整个控制器 BUSY 时，两窗口的 CPU 数据访问都按忙故障处理**，不是只有目标窗口不能访问；控制 MMIO 仍可读写。

### 4.2 WINDOW / REQUEST / ACTIVE / WINDOWS

- WINDOW 选择下一条 LOAD、CLEAR、COMMIT、DISCARD 的窗口编号。
- REQUESTi 指定下一次 LOAD/CLEAR 的芯片偏移，必须按 `0x800` 对齐且小于容量。
- 只写 REQUEST 不会移动当前窗口，不会把旧数据改名成新地址。
- ACTIVEi 是实际驻留地址，只有 VALIDi=1 才可据此访问。
- WINDOWS `[1:0]` 为 VALID0/1，`[3:2]` 为 DIRTY0/1，高位读 0。

```text
命中窗口 i = VALIDi && 对齐到2 KiB后的芯片偏移 == ACTIVEi
```

两个有效窗口不能映射同一页。脏窗口不能被 LOAD/CLEAR 隐式覆盖；软件必须先明确提交或丢弃修改。

## 5. COMMAND：命令码与操作过程

COMMAND 写入的是下面的**完整数值**，不是可以 OR 组合的功能位。控制器忙、CPU 窗口访问未结束或窗口条件不满足时会拒绝命令。

| 数值 / 宏 | 前置条件 | 成功后的主要结果 |
| --- | --- | --- |
| `1 / FLASH_CMD_LOAD` | REQUEST 对齐且在容量内；目标不脏；不与另一有效窗口重叠 | 读完整2 KiB，ACTIVE 更新，VALID=1、DIRTY=0 |
| `2 / FLASH_CMD_COMMIT` | 选中窗口有效 | 擦写并校验所在4 KiB扇区，源窗口清脏，另一窗口失效 |
| `3 / FLASH_CMD_DISCARD` | 控制器空闲 | 选中窗口 VALID=0、DIRTY=0，不写芯片 |
| `4 / FLASH_CMD_CLEAR` | 与 LOAD 相同的地址/脏/重叠检查 | 缓存填0xff，ACTIVE更新，VALID=1、DIRTY=1，执行标记清0 |
| `5 / FLASH_CMD_READ_ID` | 控制器空闲 | 发送0x9f并读取3字节，更新 JEDEC |

### 5.1 LOAD

接受时目标窗口先失效；读取完整数据后再原子更新 ACTIVE/VALID。新字节的执行标记取自命令提交时的 LOAD_EXE。失败或超时时不要把 ACTIVE 的旧数值当成已完成的新映射。

### 5.2 CLEAR

CLEAR 只准备一个空白的可写缓存，不擦除芯片。它把窗口内数据全部设为 `0xff`，标记为脏且不可执行，不使用 LOAD_EXE 的授权值。后续普通 store 可以填写待编程镜像。

### 5.3 COMMIT

1. 锁存选中窗口的 ACTIVE 作为提交位置。
2. **另一窗口立即失效并清脏**，其原修改不参与写回。
3. 从物理 Flash 读取同一4 KiB扇区的另一半，使用已失效 BSRAM 临时保存。
4. 对整个4 KiB扇区执行擦除。
5. 将源窗口与保留半区组成的4 KiB内容分为16页，每页256字节，逐页编程。
6. 读回比较整个扇区；成功后源窗口清脏。

保留半区来自**物理芯片原数据**，不是另一窗口里刚被丢弃的脏修改。整个流程仍只有两块窗口 BSRAM。提交成功后，临时缓冲不会自动恢复为有效窗口，需要软件再次 LOAD。

硬件允许提交一个有效但不脏的窗口，仍会执行擦写；需要减少擦写时由软件先检查 DIRTY。提交不是掉电原子事务，返回失败也不等于物理扇区未被修改。

### 5.4 DISCARD 与 READ_ID

DISCARD 丢弃缓存修改，不恢复旧映射、不读芯片；对已经无效的窗口也可以执行。它立即完成，不产生普通状态机完成的 DONE 标志。

READ_ID 与窗口内容无关。当前 `Flash_Init()` 只接受 JEDEC `0x00ef4017`；更换芯片时需同时评估容量、SPI 命令和地址协议，不能只改 ID 比较。

## 6. RESULT、FLAGS 与 ACK

### 6.1 RESULT：命令结果

| 数值 | 含义 |
| --- | --- |
| 0 | 命令成功/当前无命令错误；判断完成仍须结合 BUSY |
| 1 | 提交时忙或与 CPU 窗口事务冲突 |
| 2 | 命令码、地址或窗口状态不合法 |
| 3 | 硬件命令计时超限 |
| 4 | 写使能后未读到 WEL=1 |
| 5 | 写后整扇区读回比较不一致 |

正常判断顺序是：等 BUSY 清零，再确认 RESULT=0。超时可能先记录 RESULT=3，而硬件仍在等待 SPI/WIP 安全结束，不能据此立即开始另一条命令。

### 6.2 FLAGS / ACK

| 位 | 宏 | 意义 |
| --- | --- | --- |
| 0 | `FLASH_FAULT_MISS` | 访问未驻留或超出容量的地址 |
| 1 | `FLASH_FAULT_BUSY` | 控制器忙时访问窗口 |
| 2 | `FLASH_FAULT_EXEC` | 命中数据的执行标记不允许取指 |
| 3 | `FLASH_FAULT_COMMAND` | 非法命令、超时、WEL或校验失败等命令故障 |
| 4 | `FLASH_DONE` | 命令状态机的完成事件 |
| `[31:5]` | 保留 | 读 0 |

FLAGS 读取不清零。ACK 的低五位为 W1C：写 1 清对应位，写 0 保留。应直接写清除掩码：

```c
Flash_Acknowledge(FLASH_FAULT_MISS | FLASH_DONE);
```

不要用普通 RW 寄存器的读改写习惯去“保存”旧值。硬件同拍新事件优先于 ACK，但标志是按位合并的状态，不是事件队列。DONE 不保证成功，也不是所有拒绝/失败路径都会置 DONE，不能只等 DONE 而不看 BUSY/RESULT。

### 6.3 故障现场

FAULT_ADDR 保存总线对齐后的**完整 CPU 地址**；FAULT_DATA 保存原32位写数据。FAULT_INFO：

| 位 | 宏/字段 | 含义 |
| --- | --- | --- |
| 0 | `FLASH_ACCESS_INSTRUCTION` | 1=取指，0=数据访问 |
| 1 | `FLASH_ACCESS_WRITE` | 1=store，0=load/取指 |
| `[5:2]` | 写字节掩码 | 右移 `FLASH_ACCESS_STROBE_SHIFT` 后的低4位 |
| `[31:6]` | 保留 | 读 0 |

硬件在先前 `FLAGS[3:0]` 均为0时锁存下一次访问故障现场。多个故障合并时没有多个地址可读；命令错误本身也不会更新访问地址。仅有 COMMAND 标志或此前故障未清时，FAULT_* 可能是旧现场，不能脱离 FLAGS 解读。

## 7. CPU 访问与执行权限

### 7.1 故障的总线语义

| 访问 | 正常 | 未命中/忙/拒绝时 |
| --- | --- | --- |
| 数据 load | 读取命中窗口的数据 | 本次先返回0，之后请求IRQ |
| 数据 store | 改BSRAM数据和执行位，置脏 | 完成总线握手但丢弃写入，之后请求IRQ |
| 取指 | 所有相关字节允许执行时返回指令 | 返回 `jal x0,0` 自循环并请求IRQ，不返回受保护真实指令 |

故障 IRQ 在 CPU 侧响应完成后请求，遵循 core 的屏蔽及指令边界规则。换窗不会补改已经完成的 load 目标寄存器，也不会自动重放丢弃的 store；数据访问由软件在处理结束后重新发起。合法数据本来就可能为0，不能只用“读到0”判断是否有故障。

### 7.2 ENABLEEXE 与 LOAD_EXE

- ENABLEEXE 只控制**后续 CPU store 所选字节**的执行标记。
- LOAD_EXE 控制**下一次 LOAD 整窗换入字节**的执行标记。
- 32 位取指需要四个字节的标记都允许执行；16位物理单元的两位标记须为 `11`。
- 部分写保留未选中字节的数据和执行位，不给相邻字节顺带授权。
- 只把 ENABLEEXE 从0改为1，不会追溯授权已有字节；需在该策略下明确重写对应内容。
- 执行位只存于窗口 BSRAM，不写进外部 Flash 数据。换出后重装按 LOAD_EXE 重新赋值，不是持久存储的页权限。

## 8. 中断连接与标准驱动

硬件故障线接 core bit4，即 `IRQ_CH1`。分发器固定调用 `Flash_IRQ()` 强符号，没有 `IRQ_Ch1_Handler` weak 替换。IRQ_ENABLE 只使用低四个故障位；**DONE 当前不能作为 CPU IRQ 源**。

两层使能要区分：FLASH_IRQ_ENABLE_REG 选择外设原因，`IRQ_Enable(IRQ_CH1)` 放开 core 通道。屏蔽不会清 FLAGS；库初始化后故障源默认使能，CH1 放开。

### 8.1 默认 IRQ 服务策略

1. 保存 FLAGS/FAULT_*/STATUS/RESULT，再 ACK 已采集的入口事件。
2. 命令错误优先记录为失败；NX 不自动授权。
3. 默认自动换窗开启，访问仍忙时有限等待当前命令结束。
4. 重新检查目标页是否已经驻留；否则优先选无效窗口，再轮换干净窗口装入对齐的2 KiB页。
5. 两窗都脏则报告无可用干净窗口，不自动 COMMIT 或 DISCARD。
6. 调用应用事件回调，保存最后完成的服务记录。
7. 未恢复的取指故障屏蔽 CH1，CPU 保持硬件自循环，等待应用明确恢复，避免反复 IRQ 重入。

自动 LOAD 默认不可执行。应用可显式改变后续自动 LOAD 的策略，但这不会授权已经驻留的 NX 字节。

同步的 Load/Clear/Commit/Discard/Wait 会在参数设置、提交和结果读取期间保护 CH1，并恢复原使能状态；其他 handler 或直接 MMIO 操作仍须由应用串行化。IRQ 换窗保存并恢复 WINDOW、REQUEST0/1、LOAD_EXE 暂存配置，实际 ACTIVE/VALID 映射则保留换窗结果。

### 8.2 软件事件结果

| `event.action` | 数值 | 含义 |
| --- | --- | --- |
| `FLASH_IRQ_NO_ACTION` | `0x00` | 仅完成事件等，无访问恢复动作 |
| `FLASH_IRQ_READY` | `0x01` | 等待结束后目标已驻留 |
| `FLASH_IRQ_REFILLED` | `0x02` | 已换入页，数据访问仍须重试 |
| `FLASH_IRQ_OBSERVED` | `0x03` | 自动换窗已关闭，只观察/通知 |
| `FLASH_IRQ_CALLBACK_HANDLED` | `0x04` | 回调声明已恢复故障 |
| `FLASH_IRQ_BAD_ADDRESS` | `0x80` | CPU地址不在当前容量内 |
| `FLASH_IRQ_NO_CLEAN_WINDOW` | `0x81` | 两窗均无可替换的干净空间 |
| `FLASH_IRQ_EXEC_DENIED` | `0x82` | 执行权限未恢复 |
| `FLASH_IRQ_WAIT_TIMEOUT` | `0x83` | 软件等待超限，硬件可能仍忙 |
| `FLASH_IRQ_COMMAND_FAILED` | `0x84` | 等待/换入命令失败 |

`Flash_GetIRQEvent()` 返回最后完成的一份 `FlashIRQEvent`，包括序号、原因、地址、访问类型、写数据、入口状态、命令结果、处理动作、选择窗口和是否因取指故障屏蔽IRQ。window 为0/1，未选中为 `FLASH_IRQ_NO_WINDOW=0xffffffff`。它不是事件队列，新的记录会覆盖旧记录；读取不清记录。

回调发生在最终记录发布前。回调返回非零只能表示**已经真正修复**，不是普通通知确认；仅统计/记录时返回0。回调中的 event 指针不可保留，也不能递归调用 Flash_IRQ。

## 9. C 库接口

| 接口 | 主要约定 |
| --- | --- |
| `Flash_Init()` | 标准 start.S 已调用；核对FLS1、8 MiB、EF4017，预装前两页，重置IRQ策略/记录并放开CH1 |
| `Flash_Wait(pollLimit)` | 有限忙轮询，空闲后检查RESULT；预算不是毫秒，不清FLAGS、不取消硬件 |
| `Flash_Load(window, offset, executable)` | window=0/1，offset为对齐2 KiB的芯片偏移；成功1，失败0 |
| `Flash_Clear(window, offset)` | 填空白缓存，成功1，失败0 |
| `Flash_Commit(window)` | 擦写/校验，成功1，失败0；另一窗口立即失效 |
| `Flash_Discard(window)` | 明确丢弃缓存修改，成功1，失败0 |
| `Flash_SetWriteExecutable(enabled)` | 设置后续CPU写策略 |
| `Flash_Flags()` / `Flash_Acknowledge(mask)` | 读粘滞位 / 显式清除掩码 |
| `Flash_SetIRQAutoRefill(enabled)` | 开关自动换窗，返回旧设置；关后仍记录、ACK、通知回调 |
| `Flash_SetIRQLoadExecutable(executable)` | 设置后续自动LOAD执行位，返回旧设置 |
| `Flash_SetIRQCallback(callback)` | 设置/移除回调，返回旧回调 |
| `Flash_GetIRQEvent(event)` | 一致读取最后记录，成功1，NULL或无记录为0 |

同步命令的默认软件预算为4000000次轮询；硬件另有自己的计时器。二者都不是“超时即立即取消”。库 Init 失败时 CH1 保持屏蔽；重复运行 Init 也会清应用回调和软件IRQ记录，不应当作普通换页函数使用。

## 10. 使用示例

### 10.1 主动装入再读取

```c
#include "Flash.h"

int read_first_word_of_page(uint32_t chip_offset, uint32_t *value)
{
    if (value == 0) return 0;
    /* 目标须对齐2 KiB且窗口0没有未处理的脏数据；函数内部保护CH1。 */
    if (!Flash_Load(0u, chip_offset, 0)) return 0;
    *value = *(volatile uint32_t *)(uintptr_t)(FLASH_CPU_BASE + chip_offset);
    return 1;
}
```

例中参数是芯片偏移，不能传 `0x1000_2800`；应传 `0x2800`。应用仍须保证没有其他调用方并发改变窗口。

### 10.2 用2 KiB镜像提交一次编程

此例明确改写调用者指定的位置，`image` 必须是可访问 DATA_RAM 中的512个字；它不是单字节补丁接口。

```c
int program_window0(uint32_t chip_offset, const uint32_t image[512])
{
    int ok = 0;
    if (image == 0 || chip_offset >= FLASH_CAPACITY ||
        (chip_offset & (FLASH_WINDOW_BYTES - 1u))) return 0;

    int old_auto = Flash_SetIRQAutoRefill(0);
    uint32_t old_exe = FLASH_ENABLEEXE_REG;
    /* COMMIT会丢弃窗口1，示例拒绝丢弃它尚未提交的修改。 */
    if (FLASH_WINDOWS_REG & (1u << 3)) goto finish;
    if (!Flash_Clear(0u, chip_offset)) goto finish;

    Flash_SetWriteExecutable(0);
    volatile uint32_t *destination =
        (volatile uint32_t *)(uintptr_t)(FLASH_CPU_BASE + chip_offset);
    for (uint32_t i = 0; i < 512u; ++i) destination[i] = image[i];
    ok = Flash_Commit(0u);
finish:
    Flash_SetWriteExecutable(old_exe != 0u);
    Flash_SetIRQAutoRefill(old_auto);
    return ok;
}
```

窗口0原本是脏窗口时，CLEAR 会失败，需要应用先决定提交还是丢弃。函数返回失败时，应结合 STATUS、RESULT 和物理扇区恢复策略处理，不能认为写入已回滚。

### 10.3 注册只观察的事件回调

```c
static volatile uint32_t last_action;
static volatile uint32_t last_address;

static int observe_flash(const FlashIRQEvent *event)
{
    last_action = event->action;
    last_address = event->address;
    return 0; /* 只观察，不声称已经修复NX等故障。 */
}

void flash_application_setup(void)
{
    /* Flash_Init完成后注册，否则Init会清除回调。 */
    Flash_SetIRQCallback(observe_flash);
    Flash_SetIRQAutoRefill(1);
}
```

## 11. 常见现象

| 现象 | 说明/排查方向 |
| --- | --- |
| 映射了8 MiB却只能直接访问4 KiB | 两个2 KiB窗口是唯一驻留数据，其他地址走故障IRQ |
| 改 REQUEST 后旧内容还在 | 还没提交LOAD/CLEAR，ACTIVE未改变 |
| CLEAR 后芯片原数据没变 | CLEAR只改缓存，需明确COMMIT |
| COMMIT后另一窗口无法访问 | 按设计立即失效，需要重新LOAD |
| ENABLEEXE=1后原指令仍NX | 策略只影响后续写入，不批量授权旧内容 |
| IRQ后原来的变量仍为0 | 失败load已完成，换窗不追溯修改变量，须软件重读 |
| FLAGS看不到刚处理的故障 | 标准IRQ已快照并ACK，读Flash_GetIRQEvent查看记录 |
| 两窗都脏而不能自动换页 | 驱动保护未提交修改，应用决定提交/丢弃，不会替你选一个丢失 |
| 不可执行访问后CPU停在原位置 | 默认不授权，未恢复取指会自循环并屏蔽CH1，检查事件并用明确策略恢复 |

## 12. 源码依据与版本说明

- [Flash.h](Flash.h)、[Flash.c](Flash.c)、[IRQ.c](IRQ.c)
- [flashController.v](../../rv32/Flash/flashController.v)
- [flashWindowRam.v](../../rv32/Flash/flashWindowRam.v)、[flashSpi.v](../../rv32/Flash/flashSpi.v)
- [busManager.v](../../rv32/busMember/busManager.v)
- 固定 Flash_IRQ 的当前软件策略按要求尚未进行本轮编译/回归；本章是源码规格说明。
- [返回外设目录](README.md)
