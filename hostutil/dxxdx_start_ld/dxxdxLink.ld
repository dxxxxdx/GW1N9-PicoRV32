OUTPUT_ARCH("riscv")
ENTRY(_start)

/*
 * GW1N-9 PicoRV32 memory map
 *
 * 0x0000_0000 - 0x0000_3fff: UART-loaded special memory, always resident
 * 0x0000_0000 - 0x0000_00ff: IRQ entry, padded (PROGADDR_IRQ, see vectors.S)
 * 0x0000_0100 - 0x0000_3fff: _start, .text and the .data load image
 * 0x0000_4000 - 0x0000_7fff: data BSRAM
 * 0x0300_0000 - 0x0300_0fff: HDMI/PSRAM config     (__hdmi_psram_cfg_base)
 * 0x0300_1000 - 0x0300_1fff: frame-swap controller (__swap_controller_base)
 * 0x0300_2000 - 0x0300_2fff: CPU PSRAM transaction mailbox
 * 0x0300_3000 - 0x0300_3fff: GPU font-memory writes
 * 0x0300_6000 - 0x0300_6fff: external SPI Flash controller
 * 0x0300_f000 - 0x0300_ffff: rectangle GPU MMIO    (__gpu_mmio_base)
 * 0x1000_0000 - 0x107f_ffff: external Flash, including all .rodata
 * 0x1080_0000 - 0x187f_ffff: reserved for Flash expansion, not allocated
 *
 * IRQ entry and code never depend on Flash residency. Read-only sections go
 * to Flash; IRQ handlers must use immediates or DATA_RAM for required data.
 * Initialized writable data remains in the UART image and is copied by _start.
 * PSRAM is not part of the CPU address space; software uses the transaction MMIO.
 */

__stack_size = 2K;
PROVIDE(_stack_size = __stack_size);

MEMORY
{
    PROGRAM_RAM (rx)  : ORIGIN = 0x00000000, LENGTH = 16K
    DATA_RAM    (rw)  : ORIGIN = 0x00004000, LENGTH = 16K
    HDMI_PSRAM_CFG (rw) : ORIGIN = 0x03000000, LENGTH = 4K
    SWAP_CONTROLLER (rw) : ORIGIN = 0x03001000, LENGTH = 4K
    PSRAM_QUEUE    (rw) : ORIGIN = 0x03002000, LENGTH = 4K
    GPU_FONT       (rw) : ORIGIN = 0x03003000, LENGTH = 4K
    SPI_FLASH_CFG  (rw) : ORIGIN = 0x03006000, LENGTH = 4K
    GPU_MMIO       (rw) : ORIGIN = 0x0300F000, LENGTH = 4K
    SPI_FLASH      (r)  : ORIGIN = 0x10000000, LENGTH = 8M
}

SECTIONS
{
    /*
     * Low-memory region, pinned to the base of PROGRAM_RAM.  It holds the IRQ
     * entry (PROGADDR_IRQ) and is padded up to _start, so that _start lands on
     * 0x00000100 = PROGADDR_RESET.  If the entry ever outgrows the window the
     * assignment below moves the location counter backwards and the link
     * fails, which is exactly the guard we want.
     */
    .vectors ORIGIN(PROGRAM_RAM) :
    {
        . = ALIGN(4);
        __vector_base = .;
        KEEP(*(.text.vectors .text.vectors.*))
        . = ORIGIN(PROGRAM_RAM) + 0x100;
        __vector_end = .;
    } > PROGRAM_RAM

    /*
     * start.S must place _start in .text.start.  It follows the IRQ window and
     * therefore sits at ORIGIN(PROGRAM_RAM) + 0x100.
     */
    .start :
    {
        . = ALIGN(4);
        __text_start = .;
        KEEP(*(.text.start .text.start.*))
    } > PROGRAM_RAM

    .text :
    {
        . = ALIGN(4);
        *(.text .text.*)
        *(.gnu.linkonce.t.*)

        . = ALIGN(4);
        __text_end = .;
    } > PROGRAM_RAM

    .rodata ORIGIN(SPI_FLASH) :
    {
        . = ALIGN(4);
        __rodata_start = .;

        *(.rodata .rodata.*)
        *(.srodata .srodata.*)
        *(.gnu.linkonce.r.*)
        *(.sdata2 .sdata2.*)
        *(.eh_frame .eh_frame.*)

        . = ALIGN(4);
        __rodata_end = .;
    } > SPI_FLASH

    /*
     * .data lives in DATA_RAM. Its load image follows .text in the UART special
     * memory, independent of Flash, and is copied by the reset code.
     */
    .data :
    {
        . = ALIGN(4);
        __data_start = .;
        _data_vma = .;

        *(.data .data.*)
        *(.gnu.linkonce.d.*)

        . = ALIGN(8);
        PROVIDE(__global_pointer$ = . + 0x800);
        *(.sdata .sdata.*)
        *(.gnu.linkonce.s.*)

        . = ALIGN(4);
        __data_end = .;
        _edata = .;
    } > DATA_RAM AT > PROGRAM_RAM

    __data_load_start = LOADADDR(.data);
    __data_load_end = LOADADDR(.data) + SIZEOF(.data);
    _data_lma = __data_load_start;
    PROVIDE(_sidata = __data_load_start);
    PROVIDE(_sdata = __data_start);

    .bss (NOLOAD) :
    {
        . = ALIGN(4);
        __bss_start = .;
        _sbss = .;

        *(.sbss .sbss.*)
        *(.gnu.linkonce.sb.*)
        *(.bss .bss.*)
        *(.gnu.linkonce.b.*)
        *(COMMON)

        . = ALIGN(4);
        __bss_end = .;
        _ebss = .;
    } > DATA_RAM

    . = ALIGN(8);
    __static_end = .;

    .stack ORIGIN(DATA_RAM) + LENGTH(DATA_RAM) - __stack_size (NOLOAD) :
    {
        . = ALIGN(16);
        __stack_bottom = .;

        . += __stack_size;

        __stack_top = .;
    } > DATA_RAM

    /* Independent MMIO pages; no data sections are placed in these regions. */
    __hdmi_psram_cfg_base = ORIGIN(HDMI_PSRAM_CFG);
    __swap_controller_base = ORIGIN(SWAP_CONTROLLER);
    __psram_queue_base = ORIGIN(PSRAM_QUEUE);
    __gpu_font_base = ORIGIN(GPU_FONT);
    __gpu_mmio_base = ORIGIN(GPU_MMIO);
    __spi_flash_cfg_base = ORIGIN(SPI_FLASH_CFG);
    __spi_flash_base = ORIGIN(SPI_FLASH);
    __spi_flash_size = LENGTH(SPI_FLASH);
    __spi_flash_reserved_end = 0x18800000;
    __uart_special_base = ORIGIN(PROGRAM_RAM);
    __uart_special_end = ORIGIN(PROGRAM_RAM) + LENGTH(PROGRAM_RAM);

    /DISCARD/ :
    {
        *(.comment)
        *(.note .note.*)
    }

    ASSERT(DEFINED(_start), "entry symbol _start is not defined")
    ASSERT(DEFINED(_irq_entry) && DEFINED(_irq_entry_end),
           "the IRQ entry is missing (is vectors.S linked?)")
    ASSERT(_irq_entry == ORIGIN(PROGRAM_RAM),
           "the IRQ entry must be located at 0x00000000 (PROGADDR_IRQ)")
    ASSERT(_irq_entry_end <= ORIGIN(PROGRAM_RAM) + 0x100,
           "the IRQ entry does not fit in the 0x100 bytes below _start")
    ASSERT(SIZEOF(.vectors) == 0x100,
           "the low-memory region must be 0x100 bytes long")
    ASSERT(_start == ORIGIN(PROGRAM_RAM) + 0x100,
           "_start must be located at 0x00000100 (PROGADDR_RESET)")
    ASSERT(__data_load_end <= __uart_special_end,
           "UART special memory overflow: code or data load image exceeds 16 KiB")
    ASSERT(__rodata_start >= ORIGIN(SPI_FLASH) &&
           __rodata_end <= ORIGIN(SPI_FLASH) + LENGTH(SPI_FLASH),
           "read-only data must reside in the external Flash region")
    ASSERT(__static_end <= __stack_bottom,
           "DATA_RAM overflow: static data overlaps the stack")
    ASSERT(__stack_top == ORIGIN(DATA_RAM) + LENGTH(DATA_RAM),
           "stack does not end at the top of DATA_RAM")
}
