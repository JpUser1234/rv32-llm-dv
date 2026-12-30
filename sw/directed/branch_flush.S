# branch_flush.S: branch conditions and the flush of the wrong path.
#
# Branches are predicted not taken and resolved in EX; a taken branch flushes
# the two younger instructions in IF and ID (ARCHITECTURE.md 5.4). Every taken
# case below is followed by instructions that would change a0 or memory if
# they were not flushed.

#include "directed.h"

#define TAKEN(n, inst, ra, rb)                                          \
        li      TESTNUM, n;                                             \
        li      a0, 0;                                                  \
        inst    ra, rb, 1f;                                             \
        addi    a0, a0, 1;                                              \
        addi    a0, a0, 2;                                              \
1:      bnez    a0, fail;

#define NOT_TAKEN(n, inst, ra, rb)                                      \
        li      TESTNUM, n;                                             \
        li      a0, 0;                                                  \
        inst    ra, rb, fail;                                           \
        addi    a0, a0, 1;                                              \
        addi    a0, a0, 2;                                              \
        li      t6, 3;                                                  \
        bne     a0, t6, fail;

RVTEST_RV32U
RVTEST_CODE_BEGIN

        li      s2, 1
        li      s3, -1                  # 0xffffffff: smallest signed, largest unsigned
        li      s4, 0x7fffffff
        li      s5, 0x80000000

        # ---- every condition, taken and not taken ----
        TAKEN    ( 1, beq,  s2, s2)
        NOT_TAKEN( 2, beq,  s2, s3)
        TAKEN    ( 3, bne,  s2, s3)
        NOT_TAKEN( 4, bne,  s3, s3)

        TAKEN    ( 5, blt,  s3, s2)         # -1 < 1
        NOT_TAKEN( 6, blt,  s2, s3)
        NOT_TAKEN( 7, blt,  s2, s2)
        TAKEN    ( 8, blt,  s5, s4)         # INT_MIN < INT_MAX

        TAKEN    ( 9, bge,  s2, s3)         # 1 >= -1
        TAKEN    (10, bge,  s2, s2)
        NOT_TAKEN(11, bge,  s3, s2)

        TAKEN    (12, bltu, s2, s3)         # 1 < 0xffffffff
        NOT_TAKEN(13, bltu, s3, s2)
        NOT_TAKEN(14, bltu, s2, s2)
        TAKEN    (15, bltu, s4, s5)         # 0x7fffffff < 0x80000000

        TAKEN    (16, bgeu, s3, s2)
        TAKEN    (17, bgeu, s2, s2)
        NOT_TAKEN(18, bgeu, s2, s3)

        # ---- a backward branch: a loop that runs five times ----
        li      TESTNUM, 19
        li      a0, 0
        li      a1, 5
2:      addi    a0, a0, 1
        bne     a0, a1, 2b
        li      t6, 5
        bne     a0, t6, fail

        # ---- taken branch to the next instruction ----
        li      TESTNUM, 20
        li      a0, 0
        beq     zero, zero, 3f
3:      addi    a0, a0, 1               # runs exactly once
        li      t6, 1
        bne     a0, t6, fail

        # ---- a taken branch whose target is another taken branch ----
        li      TESTNUM, 21
        li      a0, 0
        beq     zero, zero, 4f
        addi    a0, a0, 1
4:      bne     s2, zero, 5f
        addi    a0, a0, 1
        addi    a0, a0, 1
5:      bnez    a0, fail

        # ---- a store in the shadow of a taken branch never writes ----
        li      TESTNUM, 22
        la      s0, buf
        sw      zero, 0(s0)
        li      a3, 0x55
        j       6f
        sw      a3, 0(s0)
        sw      a3, 4(s0)
6:      lw      a1, 0(s0)
        bnez    a1, fail
        lw      a1, 4(s0)
        bnez    a1, fail

        # ---- a load and a divide in the shadow have no effect ----
        li      TESTNUM, 23
        li      a1, 7
        li      a2, 0
        beq     zero, zero, 7f
        lw      a1, 0(s0)
        div     a1, a1, a2
7:      li      t6, 7
        bne     a1, t6, fail

        # ---- branch on a value produced in the previous cycle ----
        li      TESTNUM, 24
        li      a0, 0
        addi    a1, zero, 9
        beq     a1, zero, fail
        bne     a1, zero, 8f
        j       fail
8:

        TESTS_END

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
        .align 4
buf:    .space 16
RVTEST_DATA_END
