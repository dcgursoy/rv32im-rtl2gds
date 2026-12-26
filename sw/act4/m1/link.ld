/* Memory layout of the architecture tests on rvp_core: everything in one RAM bank of the
   testbench. RAM_ORIGIN is FULL's RESET_PC; scripts/act4.py sets it to 0 for TINY. */
PROVIDE(RAM_ORIGIN = 0x80000000);
PROVIDE(__stack_size = 0x1000);

OUTPUT_ARCH("riscv")
ENTRY(rvtest_entry_point)

SECTIONS
{
  . = RAM_ORIGIN;
  .text.init : { *(.text.init) }
  .text.rvtest : { *(.text.rvtest .text.rvtest.*) }
  . = ALIGN(0x4000);
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) }
  .data : { *(.data .data.* .sdata .sdata.*) }
  . = ALIGN(16);
  .bss : { __bss_start = .; *(.sbss .sbss.* .bss .bss.* COMMON) . = ALIGN(16); __bss_end = .; }
  __stack_bottom = .;
  . += __stack_size;
  __stack_top = .;
  . = ALIGN(0x1000);
  .text.rvmodel : { *(.text.rvmodel .text.rvmodel.*) *(.text .text.*) }
  . = ALIGN(16);
  .tohost : { *(.tohost) }
  _end = .;
  ASSERT(_end - RAM_ORIGIN <= 0x400000, "test is larger than a RAM bank of the testbench")
}
