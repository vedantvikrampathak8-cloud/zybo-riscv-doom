/* DDR layout (PS DDR as seen through the HP ports)
 *   0x1000_0000  doom.bin: code, constants, initial .data
 *   0x1020_0000  .data, .bss, heap (grows up)
 *   0x1200_0000  stack top (grows down) / WAD base                             */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY {
  IMG (rx)  : ORIGIN = 0x10000000, LENGTH = 2M
  RAM (rwx) : ORIGIN = 0x10200000, LENGTH = 30M
}
SECTIONS
{
  .text : {
    KEEP(*(.init.start))
    *(.text.hot .text.hot.*)
    *(.text .text.* .gnu.linkonce.t.*)
    . = ALIGN(16);
    *(.rodata .rodata.* .srodata .srodata.* .gnu.linkonce.r.*)
    KEEP(*(.init_array .init_array.*))
    . = ALIGN(16);
  } > IMG

  /* .data is stored once and copied by crt0, so the game can restart itself */
  .data : ALIGN(16) {
    __data_start = .;
    *(.data .data.* .gnu.linkonce.d.*)
    . = ALIGN(16);
    PROVIDE(__global_pointer$ = . + 0x800);
    *(.sdata .sdata.* .gnu.linkonce.s.*)
    . = ALIGN(16);
    /* one static TLS block for errno; .tdata is empty in this program */
    __tls_start = .;
    . += 64;
    __data_end = .;
  } > RAM AT > IMG
  .tbss (NOLOAD) : { *(.tbss .tbss.* .gnu.linkonce.tb.* .tcommon) } > RAM
  ASSERT(SIZEOF(.tbss) <= 64, "TLS block too small")
  __data_load = LOADADDR(.data);

  .bss (NOLOAD) : ALIGN(16) {
    __bss_start = .;
    *(.sbss .sbss.* .bss .bss.* COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } > RAM
  __heap_start = ALIGN(64);
  __heap_end   = ORIGIN(RAM) + LENGTH(RAM) - 256K;
  __stack_top  = ORIGIN(RAM) + LENGTH(RAM);
  /DISCARD/ : { *(.comment .note* .eh_frame*) }
}
