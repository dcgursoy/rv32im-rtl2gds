/* Memory layout of programs for the TINY system (docs/spec.md section 10.2): code in the flash,
   data in the RAM. The first 64 bytes of the RAM are left to the handlers of the random programs.

   By default the initialised data is part of the memory image, and the testbench puts it into the
   RAM before the program starts. With COPY_DATA=1 it is stored in the flash behind the code, and
   the program copies it (_data_load, _data, _data_end), as it has to on a board. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

SECTIONS
{
  . = 0;
  .vec0 : { KEEP(*(.vec0)) }
  . = 0x100;
  .text : { *(.text.init) *(.text .text.*) *(.rom .rom.*) }
  . = ALIGN(4);
  _text_end = .;

  . = 0x01000040;
  .data : AT(COPY_DATA ? _text_end : 0x01000040) { *(.data .data.*) *(.rodata .rodata.*) *(.sdata .sdata.*) . = ALIGN(4); }
  _data_load = LOADADDR(.data);
  _data = ADDR(.data);
  _data_end = _data + SIZEOF(.data);
  .bss (NOLOAD) : { _bss = .; *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON) . = ALIGN(4); _bss_end = .; }
  _end = .;
}
