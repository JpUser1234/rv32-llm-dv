# crt0.S: start-up code for C programs (ARCHITECTURE.md 5.2).
#
# Clears every register, sets the stack pointer to the top of RAM, clears
# .bss, calls main, and reports main's return value through tohost: 0 stores
# 1 (pass), n stores (n << 1) | 1 (failure in check n). Then it spins, as the
# protocol asks. There are no CSRs, so there is nothing else to set up.
#
# The register file has no reset, and Spike starts with zeros: without the
# clearing, main's prologue saves registers that differ between the two
# (docs/bugs/002).

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    .irp n, 1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, \
            21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    li    x\n, 0
    .endr
    la    sp, __stack_top

    la    t0, __bss_start          # both are 4-byte aligned (link.ld)
    la    t1, __bss_end
1:  bgeu  t0, t1, 2f
    sw    zero, 0(t0)
    addi  t0, t0, 4
    j     1b

2:  call  main

    slli  a0, a0, 1
    ori   a0, a0, 1
    la    t0, tohost
    sw    a0, 0(t0)
3:  j     3b

    .section .tohost, "aw", @progbits
    .balign 64
    .globl tohost
tohost:
    .dword 0
    .balign 64
    .globl fromhost
fromhost:
    .dword 0
