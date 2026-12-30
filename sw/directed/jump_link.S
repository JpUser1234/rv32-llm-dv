# jump_link.S: JAL and JALR targets and link values.

#include "directed.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN

        la      sp, __stack_top         # the nested calls below use the stack

        # ---- JAL links pc + 4; the link is used right at the target ----
        li      TESTNUM, 1
        la      t0, link1
        jal     ra, target1
link1:  j       fail
target1:
        bne     ra, t0, fail

        # ---- JALR jumps to rs1 + imm and links pc + 4 ----
        li      TESTNUM, 2
        la      t1, target2
        la      t0, link2
        jalr    ra, 0(t1)
link2:  j       fail
target2:
        bne     ra, t0, fail

        # ---- JALR clears bit 0 of the target ----
        li      TESTNUM, 3
        la      t1, target3
        addi    t1, t1, 1
        jalr    ra, 0(t1)
        j       fail
target3:

        li      TESTNUM, 4
        la      t1, target4
        addi    t1, t1, -2
        jalr    ra, 3(t1)               # rs1 + imm = target4 + 1, which is odd
        j       fail
target4:

        # ---- JALR with rd == rs1 jumps to the old value ----
        li      TESTNUM, 5
        la      ra, target5
        la      t0, link5
        jalr    ra, 0(ra)
link5:  j       fail
target5:
        bne     ra, t0, fail

        # ---- JALR with a negative offset ----
        li      TESTNUM, 6
        la      t1, target6 + 16
        jalr    zero, -16(t1)
        j       fail
target6:

        # ---- rd = x0 does not link ----
        li      TESTNUM, 7
        jal     zero, target7
        j       fail
target7:
        bnez    zero, fail

        # ---- target register produced by the previous instruction ----
        li      TESTNUM, 8
        la      t1, target8 - 8
        addi    t1, t1, 8               # forwarded from MEM into the JALR
        jalr    zero, 0(t1)
        j       fail
target8:

        # ---- nested calls and returns ----
        li      TESTNUM, 9
        li      a0, 0
        call    func_a                  # a0 += 1 + 10 + 100
        li      t6, 111
        bne     a0, t6, fail

        # ---- link value read by the first instructions at the target ----
        # After the two flushed slots the jump is already in WB when the
        # target is decoded, so the link comes through the write-first read.
        li      TESTNUM, 10
        la      t0, link10
        jal     a1, target10
link10: j       fail
target10:
        mv      a2, a1
        mv      a3, a1
        bne     a2, t0, fail
        bne     a3, t0, fail

        # ---- AUIPC ----
        li      TESTNUM, 11
1:      auipc   a1, 0
        la      t0, 1b
        bne     a1, t0, fail
2:      auipc   a1, 0x1
        la      t0, 2b
        sub     a1, a1, t0
        li      t6, 0x1000
        bne     a1, t6, fail

        TESTS_END

func_a:
        addi    sp, sp, -16
        sw      ra, 0(sp)
        addi    a0, a0, 1
        call    func_b
        lw      ra, 0(sp)
        addi    sp, sp, 16
        ret
func_b:
        addi    a0, a0, 10
        mv      t2, ra
        call    func_c
        mv      ra, t2
        ret
func_c:
        addi    a0, a0, 100
        ret

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
RVTEST_DATA_END
