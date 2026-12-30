// riscv_test.h: a CSR-free test environment for riscv-tests (ARCHITECTURE.md 7).
//
// The standard "p" environment of riscv-tests installs a trap vector and sets
// up PMP and the privilege mode through CSRs. This core has no CSRs, so these
// macros only clear the registers at start and report through tohost:
//
//   pass:    store 1 to tohost
//   fail:    store (TESTNUM << 1) | 1 to tohost
//
// then spin. The same ELF runs on the core and on Spike, whose HTIF stops at
// the first store to tohost.

#ifndef RV32_LLM_DV_RISCV_TEST_H
#define RV32_LLM_DV_RISCV_TEST_H

// Register that holds the number of the check in progress.
#define TESTNUM gp

// rv32ui and rv32um sources select their variant with these macros.
#define RVTEST_RV32U .macro init; .endm
#define RVTEST_RV64U RVTEST_RV32U

#ifndef EXTRA_DATA
#define EXTRA_DATA
#endif

#define INIT_XREG                                                       \
  li x1, 0;  li x2, 0;  li x3, 0;  li x4, 0;  li x5, 0;  li x6, 0;      \
  li x7, 0;  li x8, 0;  li x9, 0;  li x10, 0; li x11, 0; li x12, 0;     \
  li x13, 0; li x14, 0; li x15, 0; li x16, 0; li x17, 0; li x18, 0;     \
  li x19, 0; li x20, 0; li x21, 0; li x22, 0; li x23, 0; li x24, 0;     \
  li x25, 0; li x26, 0; li x27, 0; li x28, 0; li x29, 0; li x30, 0;     \
  li x31, 0;

#define RVTEST_CODE_BEGIN                                               \
        .section .text.init;                                            \
        .align  6;                                                      \
        .globl _start;                                                  \
_start:                                                                 \
        INIT_XREG;                                                      \
        init;

#define RVTEST_CODE_END                                                 \
1:      j 1b;

#define RVTEST_PASS                                                     \
        fence;                                                          \
        li TESTNUM, 1;                                                  \
        la t0, tohost;                                                  \
        sw TESTNUM, 0(t0);                                              \
1:      j 1b;

// A failure with TESTNUM = 0 would read as a pass, so it spins instead and
// the harness times out.
#define RVTEST_FAIL                                                     \
        fence;                                                          \
1:      beqz TESTNUM, 1b;                                               \
        sll TESTNUM, TESTNUM, 1;                                        \
        or TESTNUM, TESTNUM, 1;                                         \
        la t0, tohost;                                                  \
        sw TESTNUM, 0(t0);                                              \
1:      j 1b;

#define RVTEST_DATA_BEGIN                                               \
        EXTRA_DATA                                                      \
        .pushsection .tohost,"aw",@progbits;                            \
        .align 6; .global tohost; tohost: .dword 0; .size tohost, 8;    \
        .align 6; .global fromhost; fromhost: .dword 0; .size fromhost, 8; \
        .popsection;                                                    \
        .align 4; .global begin_signature; begin_signature:

#define RVTEST_DATA_END                                                 \
        .align 4; .global end_signature; end_signature:

#endif
