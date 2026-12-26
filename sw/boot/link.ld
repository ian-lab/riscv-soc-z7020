OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
    RAM (rwx) : ORIGIN = 0x00000000, LENGTH = 64K
    /* A3: DDR 窗口。CoreMark 实验组把 .ddr_data(NOLOAD) 落到这里，
       代码/栈仍在 RAM(BRAM)，取指保持 1 拍。 */
    DDR (rw)  : ORIGIN = 0x40000000, LENGTH = 256M
}

SECTIONS
{
    .text : {
        *(.text.init)
        *(.text*)
    } > RAM

    .rodata : { *(.rodata*) *(.srodata*) } > RAM
    .data   : { *(.data*)   *(.sdata*)  } > RAM
    .bss    : {
        __bss_start = .;
        *(.bss*) *(.sbss*) *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > RAM

    . = ALIGN(16);
    _end       = .;
    _stack_top = ORIGIN(RAM) + LENGTH(RAM);

    /* A3: 数据段落到 DDR 物理窗口 0x4000_2000 起（SoC 地址）。
       起始偏移 0x2000 是有意选的：避开 DDR 低 256B 的预填图案、
       就绪魔数(0x4000_00F0) 与 A2 结果寄存器(0x4000_0030/34)。
       (NOLOAD) 保证 objcopy -O binary 不把它写进 BRAM 的 prog.hex。 */
    .ddr_data 0x40002000 (NOLOAD) : {
        __ddr_data_start = .;
        *(.ddr_data)
        . = ALIGN(4);
        __ddr_data_end = .;
    } > DDR
}
