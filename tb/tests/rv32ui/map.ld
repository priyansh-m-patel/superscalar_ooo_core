ENTRY(_start)
SECTIONS {
  .text 0 : { *(.text*) }
  .data 0x1000 : { *(.rodata*) *(.data*) *(.sdata*) }
  .bss : { *(.bss*) *(.sbss*) *(COMMON) }
  ASSERT(SIZEOF(.text) <= 4096, "test exceeds instruction memory")
  ASSERT(. <= 16384, "test exceeds data memory")
}
