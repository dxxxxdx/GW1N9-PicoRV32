    .section .text.start, "ax", @progbits
    .globl _start
    .type _start, @function
    .extern main
    .option norvc
    .option nopic
    .balign 4

/* UART TX byte registers. */
    .equ UART_TX_DATA,   0x01000000
    .equ UART_TX_ENABLE, 0x01000001
    .equ UART_TX_IDLE,   0x01000002

/* PSRAM status register: bit0 = initDone. */
    .equ PSRAM_STATUS,   0x03000004

/* 裸发送一个立即数字节：仅使用 t0/t2/t3/ra，不访问栈或数据 RAM。 */
    .macro BOOT_BYTE value
    li      t2, \value
    jal     ra, .Lboot_emit
    .endm

#include "FirmwareBoot.inc"

_start:
    /* CPU 从 0x100 进入后先输出完整版本和欢迎行，再建立 C 运行环境。
     * BOOT_BANNER 由构建工具从完整字符串生成，版本与后续 C 日志一致。
     * 此时只取指、轮询 UART 和写 TX 寄存器，不读 .data/.bss/.rodata。 */
    li      t0, UART_TX_DATA
    BOOT_BANNER

    .globl __boot_banner_end
__boot_banner_end:
    /* Establish the RISC-V ABI registers before entering C code. */
    .option push
    .option norelax
    la      gp, __global_pointer$
    la      sp, __stack_top
    .option pop

    /* Copy initialized data from its program-image address to DATA_RAM. */
    la      t0, __data_load_start
    la      t1, __data_start
    la      t2, __data_end

.Lcopy_data:
    beq     t1, t2, .Lclear_bss_begin
    lw      t3, 0(t0)
    sw      t3, 0(t1)
    addi    t0, t0, 4
    addi    t1, t1, 4
    j       .Lcopy_data

    /* Zero all statically allocated, uninitialized objects. */
.Lclear_bss_begin:
    la      t0, __bss_start
    la      t1, __bss_end

.Lclear_bss:
    beq     t0, t1, .Lwait_psram
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       .Lclear_bss

    /*
     * 等两路 PSRAM PHY 上电完成：cpuReset_n 放开后先等待 160us(tRPU 150us)
     * 再写一次 CR0 才算初始化好。这期间读状态寄存器是安全的；CPU事务邮箱
     * 尚未开放提交，所以在这里等掉，main里的第一次队列访问不会看起来像死机。
     *
     * 欢迎行已经在最早的汇编阶段输出。这里仍显式等待，避免依赖日志长度
     * 或 SPI 初始化耗时。
     */
.Lwait_psram:
    /* IRQ machinery and Flash boot windows use only always-resident code/data. */
    call    IRQ_Init
    call    Flash_Init
    bnez    a0, .Lflash_ready
#ifdef FLASH_SELFTEST_FIRMWARE
    call    FlashSelfTest_BootFailure
#else
    li      t0, UART_TX_DATA
    BOOT_BYTE 70
#endif
    j       .Lhang
.Lflash_ready:
    /* PSRAM CK 相位已在 PLL 中固定为实测窗口中心档位 5。 */
    li      t0, PSRAM_STATUS
.Lpsram_poll:
    lw      t1, 0(t0)
    andi    t1, t1, 1
    beqz    t1, .Lpsram_poll

.Lenter_main:
    li      a0, 0
    li      a1, 0
    jal     ra, main

    /* main is not expected to return. */
.Lhang:
    j       .Lhang

/* t0 = UART base, t2 = byte. No stack, RAM or Flash data is required. */
.Lboot_emit:
    lbu     t3, UART_TX_IDLE - UART_TX_DATA(t0)
    beqz    t3, .Lboot_emit
    sb      t2, UART_TX_DATA - UART_TX_DATA(t0)
    li      t3, 1
    sb      t3, UART_TX_ENABLE - UART_TX_DATA(t0)
    ret

    .size _start, . - _start
