# load_use.S: loads followed by consumers of every kind.
#
# A load's consumer waits in EX until the load reaches WB, one bubble with
# zero-wait memory (ARCHITECTURE.md 5.4). This covers the consumer as ALU
# operand, store data, store address, load address, branch operand, jump
# target and M unit operand, at distances 1 to 3.
#
# Before each load, the destination register holds a value that differs from
# the one loaded. A consumer that does not wait then reads the stale value,
# from WB or from the register file, and its check fails.

#include "directed.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN

        la      s0, data

        # ---- ALU consumer, rs1 and rs2, distances 1 to 3 ----
        lw      a0, 0(s0)
        addi    a1, a0, 1
        CHECK(1, a1, 0x11223345)

        lw      a0, 4(s0)
        add     a1, zero, a0
        CHECK(2, a1, 0x80000000)

        lw      a0, 0(s0)
        nop
        addi    a1, a0, 2
        CHECK(3, a1, 0x11223346)

        lw      a0, 4(s0)
        nop
        nop
        add     a1, zero, a0
        CHECK(4, a1, 0x80000000)

        # ---- both operands from loads ----
        lw      a0, 0(s0)
        lw      a2, 8(s0)
        add     a1, a0, a2              # a0 from WB, a2 waits for its load
        CHECK(5, a1, 0x11223349)

        # ---- store data operand ----
        la      s1, buf
        li      a0, -1                  # stale value, in WB when the store is in EX
        lw      a0, 0(s0)
        sw      a0, 0(s1)               # data waits for the load
        lw      a1, 0(s1)
        CHECK(6, a1, 0x11223344)

        li      a0, -1
        lw      a0, 0(s0)
        sh      a0, 6(s1)               # halfword store data from a load
        lhu     a1, 6(s1)
        CHECK(7, a1, 0x3344)

        # ---- store address operand ----
        li      a2, 0x5a5a
        lw      a0, 12(s0)              # pointer to buf + 4
        sw      a2, 0(a0)
        lw      a1, 4(s1)
        CHECK(8, a1, 0x5a5a)

        # ---- load address from a load (pointer chasing) ----
        mv      a0, s0                  # stale pointer, to a word other than 0x5a5a
        lw      a0, 12(s0)
        lw      a1, 0(a0)
        CHECK(9, a1, 0x5a5a)

        # ---- branch operands from a load ----
        li      TESTNUM, 10
        li      a2, 0x11223344
        lw      a0, 0(s0)
        bne     a0, a2, fail

        li      TESTNUM, 11
        lw      a0, 4(s0)
        bge     a0, zero, fail          # 0x80000000 is negative

        # ---- jump target from a load ----
        li      TESTNUM, 12
        lw      a0, 16(s0)              # address of jump_target
        jalr    ra, 0(a0)
        j       fail
jump_target:

        # ---- M unit operands from a load ----
        li      a2, 3
        lw      a0, 8(s0)               # 5
        mul     a1, a0, a2
        CHECK(13, a1, 15)

        lw      a0, 0(s0)
        div     a1, a0, a2
        CHECK(14, a1, 0x05b61116)

        # ---- loads into x0 are discarded ----
        lw      zero, 0(s0)
        addi    a1, zero, 1
        CHECK(15, a1, 1)

        # ---- sign- and zero-extended loads feeding an ALU op ----
        lb      a0, 7(s0)               # 0x80 -> -128
        addi    a1, a0, 0
        CHECK(16, a1, -128)

        lbu     a0, 7(s0)
        addi    a1, a0, 0
        CHECK(17, a1, 0x80)

        # ---- a load-use stall between two independent loads ----
        lw      a0, 0(s0)
        addi    a3, a0, 0
        lw      a4, 8(s0)
        add     a1, a3, a4
        CHECK(18, a1, 0x11223349)

        TESTS_END

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
        .align 4
data:   .word   0x11223344
        .word   0x80000000
        .word   5
        .word   buf + 4
        .word   jump_target
        .align 4
buf:    .space  16
RVTEST_DATA_END
