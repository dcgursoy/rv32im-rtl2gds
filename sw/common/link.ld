/* Memory layout of the project's own test programs. TEXT_ORIGIN comes from the build:
   0x80000000 for FULL (its RESET_PC), 0x100 for TINY, whose RESET_PC is 0, where .vec0 is. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

SECTIONS
{
  . = 0;
  .vec0 : { KEEP(*(.vec0)) }
  . = TEXT_ORIGIN;
  .text : { *(.text.init) *(.text .text.*) }
  . = ALIGN(256);
  .data : { *(.data .data.*) *(.rodata .rodata.*) *(.sdata .sdata.*) }
  .bss : { *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON) }
  _end = .;
}
