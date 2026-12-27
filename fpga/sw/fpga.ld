/* Memory layout of the FPGA programs. The block RAM comes with the program in it. Its first 96 KiB hold
   the image and are not written to by the C runtime; variables, heap and stack are in the last 32 KiB. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
  image (rx) : ORIGIN = 0x80000000, LENGTH = 96K
  ram   (rw) : ORIGIN = 0x80018000, LENGTH = 32K
}

SECTIONS
{
  .text : { *(.text.init) *(.text .text.*) } > image
  .rodata : ALIGN(16) { *(.rodata .rodata.*) *(.srodata .srodata.*) } > image
  .init_array : ALIGN(4) { *(.init_array .init_array.*) *(.fini_array .fini_array.*) } > image
  .data : ALIGN(16) { _data = .; *(.data .data.*) *(.sdata .sdata.*) . = ALIGN(16); _data_end = .; } > ram AT > image
  _data_load = LOADADDR(.data);
  _image_end = LOADADDR(.data) + SIZEOF(.data);
  .bss (NOLOAD) : ALIGN(16) { _bss = .; *(.sbss .sbss.*) *(.bss .bss.*) *(COMMON) . = ALIGN(16); _bss_end = .; } > ram
  _end = .;
  __stack_top = ORIGIN(ram) + LENGTH(ram);
}
