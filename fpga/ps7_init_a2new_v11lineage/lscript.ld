_STACK_SIZE = 0x6000;

_HEAP_SIZE  = 0x2000;

MEMORY {

    ocm (a): org = 0x00000000, len = 0x00040000

}

SECTIONS {

    .text : {

        *(.vectors.reset)

        *(.vectors.*)

        *(.text.init)

        *(.text)

        *(.text.*)

    } > ocm = 0

    .rodata : { *(.rodata) *(.rodata.*) } > ocm = 0

    .data : { *(.data) *(.data.*) } > ocm = 0

    .sdata2 : { *(.sdata2) } > ocm = 0

    .sdata : { *(.sdata) } > ocm = 0

    .sbss : { *(.sbss) *(.sbss.*) } > ocm = 0

    .bss : {

        . = ALIGN(8);

        *(.bss) *(.bss.*) *(COMMON)

        . = ALIGN(8);

    } > ocm = 0

    .heap (NOLOAD) : {

        . = ALIGN(8);

        . += _HEAP_SIZE;

    } > ocm = 0

    .stack (NOLOAD) : {

        . = ALIGN(8);

        _sp = .;

        . += _STACK_SIZE;

    } > ocm = 0

    _end = .;

}

/* 注：本 binutils（Linaro 2.29）不支持 /DISCARD/ 关键字，故省略。
   .comment/.ARM.exidx 等段保留在 elf 中不影响 JTAG dow 加载运行。 */