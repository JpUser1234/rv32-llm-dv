# byte_lanes.S: byte enables, store data lanes and load extension.
#
# Stores of every size at every aligned offset, then loads of every size and
# signedness at every aligned offset, from words whose bytes have the top bit
# set and clear.

#include "directed.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN

        la      s0, buf

        # ---- SB at offsets 0 to 3 writes one byte each ----
        sw      zero, 0(s0)
        li      a0, 0x11
        sb      a0, 0(s0)
        li      a0, 0x22
        sb      a0, 1(s0)
        li      a0, 0x33
        sb      a0, 2(s0)
        li      a0, 0x44
        sb      a0, 3(s0)
        lw      a1, 0(s0)
        CHECK(1, a1, 0x44332211)

        li      a0, 0xffffff55          # only the low byte is stored
        sb      a0, 1(s0)
        lw      a1, 0(s0)
        CHECK(2, a1, 0x44335511)

        # ---- SH at offsets 0 and 2 ----
        sw      zero, 4(s0)
        li      a0, 0x1234
        sh      a0, 4(s0)
        li      a0, 0xffffabcd
        sh      a0, 6(s0)
        lw      a1, 4(s0)
        CHECK(3, a1, 0xabcd1234)

        li      a0, 0x5678
        sh      a0, 6(s0)               # offset 2 again, other half untouched
        lw      a1, 4(s0)
        CHECK(4, a1, 0x56781234)

        # ---- LB and LBU at offsets 0 to 3 of 0x80ff7f01 ----
        la      s1, words
        lb      a1, 0(s1)
        CHECK(5, a1, 0x01)
        lb      a1, 1(s1)
        CHECK(6, a1, 0x7f)
        lb      a1, 2(s1)
        CHECK(7, a1, -1)
        lb      a1, 3(s1)
        CHECK(8, a1, -128)
        lbu     a1, 0(s1)
        CHECK(9, a1, 0x01)
        lbu     a1, 1(s1)
        CHECK(10, a1, 0x7f)
        lbu     a1, 2(s1)
        CHECK(11, a1, 0xff)
        lbu     a1, 3(s1)
        CHECK(12, a1, 0x80)

        # ---- LH and LHU at offsets 0 and 2 of 0x7fff8000 and 0x8001ffff ----
        lh      a1, 4(s1)
        CHECK(13, a1, 0xffff8000)
        lh      a1, 6(s1)
        CHECK(14, a1, 0x7fff)
        lhu     a1, 4(s1)
        CHECK(15, a1, 0x8000)
        lhu     a1, 6(s1)
        CHECK(16, a1, 0x7fff)
        lh      a1, 8(s1)
        CHECK(17, a1, -1)
        lh      a1, 10(s1)
        CHECK(18, a1, 0xffff8001)
        lhu     a1, 10(s1)
        CHECK(19, a1, 0x8001)

        # ---- LW ----
        lw      a1, 0(s1)
        CHECK(20, a1, 0x80ff7f01)

        # ---- negative offsets ----
        addi    s2, s1, 8
        lb      a1, -5(s2)              # byte 3 of the first word
        CHECK(21, a1, -128)
        lhu     a1, -4(s2)
        CHECK(22, a1, 0x8000)

        # ---- store then load of the same word, back to back ----
        sw      zero, 8(s0)
        li      a0, 0x9a
        sb      a0, 10(s0)
        lbu     a1, 10(s0)
        CHECK(23, a1, 0x9a)
        lb      a1, 10(s0)
        CHECK(24, a1, 0xffffff9a)
        lw      a1, 8(s0)
        CHECK(25, a1, 0x009a0000)

        li      a0, 0xbeef
        sh      a0, 8(s0)
        lh      a1, 8(s0)
        CHECK(26, a1, 0xffffbeef)
        lw      a1, 8(s0)
        CHECK(27, a1, 0x009abeef)

        TESTS_END

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
        .align 4
words:  .word   0x80ff7f01
        .word   0x7fff8000
        .word   0x8001ffff
        .align 4
buf:    .space  16
RVTEST_DATA_END
