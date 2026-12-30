# fwd_distance.S: operand forwarding at every producer-consumer distance.
#
#   distance 1   producer in MEM when the consumer is in EX (forwarded)
#   distance 2   producer in WB (forwarded)
#   distance 3   producer writes the register file while the consumer is in
#                ID (write-first read)
#   distance 4   plain register file read
#
# Each case writes a value that differs from the register's previous one, so
# a missing forward reads a stale value and fails its check.

#include "directed.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN

        # ---- rs1 at distances 1 to 4 ----
        addi    a0, zero, 11
        add     a1, a0, zero
        CHECK(1, a1, 11)

        addi    a0, zero, 12
        nop
        add     a1, a0, zero
        CHECK(2, a1, 12)

        addi    a0, zero, 13
        nop
        nop
        add     a1, a0, zero
        CHECK(3, a1, 13)

        addi    a0, zero, 14
        nop
        nop
        nop
        add     a1, a0, zero
        CHECK(4, a1, 14)

        # ---- rs2 at distances 1 to 4 ----
        addi    a0, zero, 21
        add     a1, zero, a0
        CHECK(5, a1, 21)

        addi    a0, zero, 22
        nop
        add     a1, zero, a0
        CHECK(6, a1, 22)

        addi    a0, zero, 23
        nop
        nop
        add     a1, zero, a0
        CHECK(7, a1, 23)

        addi    a0, zero, 24
        nop
        nop
        nop
        add     a1, zero, a0
        CHECK(8, a1, 24)

        # ---- both operands from the same producer ----
        addi    a0, zero, 31
        add     a1, a0, a0
        CHECK(9, a1, 62)

        addi    a0, zero, 32
        nop
        sub     a1, a0, a0
        CHECK(10, a1, 0)

        # ---- rs1 and rs2 from different stages at once ----
        addi    a0, zero, 40            # in WB when the add is in EX
        addi    a2, zero, 2             # in MEM
        add     a1, a0, a2
        CHECK(11, a1, 42)

        addi    a0, zero, 50            # distance 3: register file
        nop
        addi    a2, zero, 3             # distance 1: MEM
        sub     a1, a2, a0
        CHECK(12, a1, -47)

        # ---- two older writes of the same register: the younger wins ----
        addi    a0, zero, 61            # WB
        addi    a0, zero, 62            # MEM
        add     a1, a0, zero
        CHECK(13, a1, 62)

        addi    a0, zero, 63
        addi    a0, zero, 64
        add     a1, zero, a0            # same on rs2
        CHECK(14, a1, 64)

        addi    a0, zero, 65            # register file write (distance 3)
        addi    a0, zero, 66            # WB (distance 2)
        nop
        add     a1, zero, a0
        CHECK(15, a1, 66)

        # ---- x0 is never forwarded ----
        addi    zero, zero, 5           # discarded write to x0
        add     a1, zero, zero
        CHECK(16, a1, 0)

        addi    zero, zero, 6
        nop
        add     a1, zero, zero
        CHECK(17, a1, 0)

        lui     zero, 0x12345
        addi    a1, zero, 7
        CHECK(18, a1, 7)

        # ---- M unit results are forwarded like ALU results ----
        addi    a0, zero, 6
        addi    a2, zero, 7
        mul     a1, a0, a2              # operands from WB and MEM
        addi    a3, a1, 1               # product from MEM
        CHECK(19, a3, 43)

        addi    a0, zero, 100
        addi    a2, zero, 9
        div     a1, a0, a2              # 11
        rem     a3, a0, a2              # 1
        add     a4, a1, a3              # quotient from WB, remainder from MEM
        CHECK(20, a4, 12)

        # ---- forwarding into store address and store data ----
        la      s0, buf
        addi    a0, zero, 77
        sw      a0, 0(s0)               # data from MEM
        lw      a1, 0(s0)
        CHECK(21, a1, 77)

        addi    s1, s0, 8               # address from MEM
        sw      a0, 0(s1)
        lw      a1, 8(s0)
        CHECK(22, a1, 77)

        # ---- forwarding into branch operands ----
        li      TESTNUM, 23
        addi    a0, zero, 5             # WB
        addi    a1, zero, 5             # MEM
        bne     a0, a1, fail

        li      TESTNUM, 24
        addi    a0, zero, -1
        nop
        bge     a0, zero, fail          # -1 from WB

        # ---- operand capture: EX stalls while the producer sits in WB ----
        # The add waits for the load (one bubble). During that cycle the
        # producer of the other operand is in WB and then leaves, so its value
        # must be kept in the ID/EX register.
        li      a5, 1000
        sw      a5, 0(s0)
        li      a5, 2000
        sw      a5, 4(s0)
        addi    a0, zero, 51            # producer, in WB while the add stalls
        lw      a2, 0(s0)               # load, in MEM while the add stalls
        add     a1, a0, a2
        CHECK(25, a1, 1051)

        addi    a0, zero, 52
        lw      a2, 4(s0)
        add     a1, a2, a0              # same with the operands swapped
        CHECK(26, a1, 2052)

        TESTS_END

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
        .align 4
buf:    .space 16
RVTEST_DATA_END
