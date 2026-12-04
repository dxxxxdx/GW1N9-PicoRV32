ENTRY(_start)
SECTIONS
{
    . = 0x100;
    .text : { *(.text.start) *(.text*) }
    .rodata : { *(.rodata*) }
    . = 0x4000;
    .bss (NOLOAD) : { *(.bss*) *(COMMON) }
}
