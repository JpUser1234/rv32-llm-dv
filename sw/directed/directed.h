// directed.h: helpers shared by the directed tests in this directory.
//
// Every test runs on the core and on Spike, and the retirement streams are
// compared instruction by instruction (except traps.S, which halts on purpose).
// The CHECK macros add a second, self-checking layer: a failing check stores
// (n << 1) | 1 to tohost.

#include "riscv_test.h"

// Check number `n` passes when `reg` holds `value`. Clobbers t6 (x31).
// Place checks after the sequence under test so that they do not change the
// distances between producers and consumers.
#define CHECK(n, reg, value)                                            \
        li TESTNUM, n;                                                  \
        li t6, value;                                                   \
        bne reg, t6, fail;

// Ends the code: falls through to `pass` when no check failed.
#define TESTS_END                                                       \
        bne x0, TESTNUM, pass;                                          \
fail:                                                                   \
        RVTEST_FAIL;                                                    \
pass:                                                                   \
        RVTEST_PASS;
