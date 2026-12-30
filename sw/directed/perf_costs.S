# perf_costs.S: measures the pipeline costs of ARCHITECTURE.md 5.4.
#
# Each region starts with a marker `slti x0, x0, <id>` and ends at the next
# marker. The harness reports the cycles and the retired instructions of each
# region. With no bubble, each instruction retires one cycle after the
# previous one, so
#
#   stall cycles = cycles - instret
#
# and every stall cycle is a bubble. The runner (scripts/regress.py) checks
# the regions below with zero-wait memory:
#
#   region  sequence                        instret   expected stalls
#   1       32 independent ALU ops            33        0
#   2       16 taken branches                 17       32    2 per taken branch
#   3       16 JAL                            17       32    2 per jump
#   4       16 JALR (with an AUIPC each)      33       32    2 per jump
#   5       16 not-taken branches             17        0
#   6       16 load-use pairs                 33       16    1 per load-use
#   7       16 loads, consumer 2 later        49        0
#   8       16 MUL                            17       (measured, not checked)
#   9       16 DIV                            17       (measured, not checked)
#
# instret includes the marker that closes the region.

#include "directed.h"

#define MARK(id) slti x0, x0, id

RVTEST_RV32U
RVTEST_CODE_BEGIN

        la      s0, data
        li      a2, 1000
        li      a3, 7

        MARK(1)
        .rept 4
        addi    t0, zero, 1
        addi    t1, zero, 2
        addi    t2, zero, 3
        addi    t3, zero, 4
        addi    t4, zero, 5
        addi    t5, zero, 6
        addi    a4, zero, 7
        addi    a5, zero, 8
        .endr

        MARK(2)
        .rept 16
        beq     zero, zero, 1f
1:
        .endr

        MARK(3)
        .rept 16
        jal     zero, 1f
1:
        .endr

        MARK(4)
        .rept 16
        auipc   t0, 0
        jalr    zero, 8(t0)             # to the next instruction
        .endr

        MARK(5)
        .rept 16
        bne     zero, zero, fail
        .endr

        MARK(6)
        .rept 16
        lw      a0, 0(s0)
        addi    a1, a0, 1
        .endr

        MARK(7)
        .rept 16
        lw      a0, 0(s0)
        addi    t0, t0, 1
        addi    a1, a0, 1
        .endr

        MARK(8)
        .rept 16
        mul     a1, a2, a3
        .endr

        MARK(9)
        .rept 16
        div     a1, a2, a3
        .endr

        MARK(10)                        # closes region 9; region 10 is the tail

        CHECK(1, a1, 142)               # 1000 / 7
        lw      a0, 0(s0)
        addi    a0, a0, 1
        CHECK(2, a0, 43)

        TESTS_END

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
        .align 4
data:   .word   42
RVTEST_DATA_END
