# uart.S: byte stores to the UART at 0x1000_0000 (ARCHITECTURE.md 5.2).
#
# Prints one line. The runner checks the text in the log; the Spike trace
# checks the address and data of every store.

#include "directed.h"

#define UART    0x10000000
#define MSG_LEN 23

RVTEST_RV32U
RVTEST_CODE_BEGIN

        li      s0, UART
        la      s1, msg
        li      s2, 0                   # characters sent
1:      lbu     a0, 0(s1)
        beqz    a0, 2f
        sb      a0, 0(s0)
        addi    s1, s1, 1
        addi    s2, s2, 1
        j       1b
2:
        CHECK(1, s2, MSG_LEN)

        TESTS_END

RVTEST_CODE_END

        .data
RVTEST_DATA_BEGIN
msg:    .string "hello from rv32-llm-dv\n"
        .if (. - msg - 1) != MSG_LEN
        .error "MSG_LEN does not match the message"
        .endif
RVTEST_DATA_END
