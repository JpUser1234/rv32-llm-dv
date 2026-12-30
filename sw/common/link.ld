/* Linker script for every program that runs on the core and on Spike.
 *
 * 1 MiB of RAM at 0x8000_0000 holds code, data and stack (ARCHITECTURE.md 5.2).
 * Execution starts at the reset PC, 0x8000_0000, which is the first byte of
 * .text.init. `tohost` lives in its own section in RAM; Spike finds it by
 * symbol name and the test runner reads its address from the ELF.
 */

OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
  RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 1M
}

SECTIONS
{
  .text.init : { *(.text.init) } > RAM
  .text      : { *(.text .text.*) } > RAM

  .rodata    : ALIGN(16) { *(.rodata .rodata.* .srodata .srodata.*) } > RAM

  .tohost    : ALIGN(64) { *(.tohost) } > RAM

  .data      : ALIGN(16) { *(.data .data.* .sdata .sdata.*) } > RAM

  .bss (NOLOAD) : ALIGN(16)
  {
    __bss_start = .;
    *(.sbss .sbss.* .bss .bss.* COMMON)
    __bss_end = .;
  } > RAM

  _end = ALIGN(16);

  /* The stack grows down from the top of RAM. */
  __stack_top = ORIGIN(RAM) + LENGTH(RAM);
}
