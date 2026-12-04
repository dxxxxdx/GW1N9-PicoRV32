    .option norvc
    .section .text
    .globl _start
_irq:
    li t0,0x03006000
    lw t1,0x28(t0)
    lw t2,0x28(t0)
    bne t1,t2,fail
    andi t2,t1,4
    beqz t2,ack
    li t2,1
    bne s2,t2,fail
    sw t2,0x24(t0)
    li t2,0x00190913
    sw t2,0(s0)
ack:
    sw t1,0x2c(t0)
    addi s6,s6,1
    .word 0x0000850b
    andi a0,a0,16
    beqz a0,fail
    .word 0x0400000b
    .org 0x100
_start:
    li s6,0
    li s2,0
    li a0,-17
    .word 0x0605000b
    li s0,0x10000000
    li s1,0xdeadbeef
    lw s1,0(s0)
    bnez s1,fail
    li t0,1
wait_irq:
    bltu s6,t0,wait_irq
    bne s6,t0,fail
    li s4,0x03006000
    sw zero,0x10(s4)
    sw zero,0x0c(s4)
    li t0,1
    sw t0,0x40(s4)
    sw t0,0x08(s4)
wait_load:
    lw t1,4(s4)
    andi t1,t1,16
    bnez t1,wait_load
    jalr ra,0(s0)
    li t0,1
    bne s2,t0,fail
    sw zero,0x24(s4)
    li t0,0x13
    sb t0,0(s0)
    jalr ra,0(s0)
    li t0,2
    bne s2,t0,fail
    bne s6,t0,fail
    li t0,0x01000000
    li t1,0x600dcafe
    sw t1,0(t0)
1:  j 1b
fail:
    li t0,0x01000000
    li t1,0xbad0bad0
    sw t1,0(t0)
2:  j 2b
