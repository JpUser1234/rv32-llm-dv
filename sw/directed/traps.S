# traps.S: one trapping instruction per build (ARCHITECTURE.md 5.6).
#
# Built once per kind with -DTRAP_<kind>; the test is named traps_<kind>.
# The instruction at `expected_trap` must retire with rvfi.trap = 1 and halt
# the core. Older instructions retire normally, nothing younger retires, and
# the trapping instruction writes no register and no memory.
#
# The runner passes +expect_trap_pc=<address of expected_trap>. These programs
# do not use the Spike trace (ARCHITECTURE.md 6.4). If the instruction does
# not trap, the program runs into the pass code and writes tohost, which the
# harness counts as a failure.

#include "directed.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN

        # Older instructions, some of them still in the pipeline at the trap.
        la      s0, buf
        li      a0, 0x1234
        sw      a0, 0(s0)
        lw      a1, 0(s0)
        addi    a2, a1, 1
        li      a3, 0x5555
        la      t1, aligned_target

        # Instructions on a wrong path never trap: they are flushed before EX.
        j       1f
        .word   0x00000000              # illegal, but never executed
1:
        .word   0x00001363              # bne zero, zero, .+6: not taken, so its
                                        # misaligned target does not matter

#if defined(TRAP_illegal)
expected_trap:
        .word   0x00000000              # all zeros is defined to be illegal
#elif defined(TRAP_illegal_op)
expected_trap:
        .word   0x40002033              # slt with funct7 = 0100000: no such instruction
#elif defined(TRAP_csr)
expected_trap:
        .word   0x30002573              # csrrs a0, mstatus, zero: there are no CSRs
#elif defined(TRAP_fence_i)
expected_trap:
        .word   0x0000100f              # fence.i: Zifencei is not implemented
#elif defined(TRAP_ecall)
expected_trap:
        ecall
#elif defined(TRAP_ebreak)
expected_trap:
        ebreak
#elif defined(TRAP_load_misaligned)
expected_trap:
        lw      a3, 1(s0)
#elif defined(TRAP_load_half_misaligned)
expected_trap:
        lh      a3, 3(s0)
#elif defined(TRAP_store_misaligned)
expected_trap:
        sw      a0, 2(s0)
#elif defined(TRAP_store_half_misaligned)
expected_trap:
        sh      a0, 1(s0)
#elif defined(TRAP_jal_misaligned)
expected_trap:
        .word   0x006000ef              # jal ra, .+6: target not 4-byte aligned
#elif defined(TRAP_branch_misaligned)
expected_trap:
        .word   0x00000363              # beq zero, zero, .+6: taken, misaligned target
#elif defined(TRAP_jalr_misaligned)
expected_trap:
        jalr    ra, 3(t1)               # (t1 + 3) & ~1 = aligned_target + 2
#else
#error "build with -DTRAP_<kind>"
#endif

        # The shadow of the trap: none of this may retire or reach memory.
        sw      a3, 4(s0)
        addi    a4, zero, 1
        j       pass
aligned_target:
        nop
        nop
        j       pass

pass:
        RVTEST_PASS

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
        .align 4
buf:    .space 16
RVTEST_DATA_END
