OUTPUT_ARCH("riscv")
ENTRY(_start)
SECTIONS {
  . = 0x10000000;
  .text.init : { *(.text.init) }
  . = ALIGN(0x1000);
  .tohost : { *(.tohost) }
  . = ALIGN(0x1000);
  .text : { *(.text) }
  . = ALIGN(0x1000);
  .data : { *(.data) }
  .bss : { *(.bss) }
  _end = .;
  . = 0x10040000; .near : { *(.near) }
  . = 0x10140000; .far : { *(.far) }
}
