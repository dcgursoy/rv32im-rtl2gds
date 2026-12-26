/* Memory layout of the compiled programs. TEXT_ORIGIN as in sw/common/link.ld. The stack grows
   down from the end of the 4 MiB bank the program is in, the heap up from _end. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

SECTIONS
{
  . = 0;
  .vec0 : { KEEP(*(.vec0)) }
  . = TEXT_ORIGIN;
  .text : { *(.text.init) *(.text .text.*) }
  .rodata : ALIGN(16) { *(.rodata .rodata.*) *(.srodata .srodata.*) }
  .init_array : ALIGN(4) { *(.init_array .init_array.*) *(.fini_array .fini_array.*) }
  .data : ALIGN(16) { *(.data .data.*) *(.sdata .sdata.*) }
  .bss : ALIGN(16) { __bss_start = .; *(.sbss .sbss.*) *(.bss .bss.*) *(COMMON) . = ALIGN(4); __bss_end = .; }
  . = ALIGN(16);
  _end = .;
  __stack_top = (TEXT_ORIGIN & 0x80000000) + 0x400000;
}
