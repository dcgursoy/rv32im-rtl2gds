// Environment for running riscv-tests on the core of milestones M1 and M2, which has no CSRs.
//
// The stock header (riscv-test-env, env/p/riscv_test.h) sets up CSRs, enters the test with
// MRET and reports through ECALL, none of which exist yet. This one offers the macros the
// rv32ui and rv32um tests use and nothing more: it clears the registers, runs the test in
// place and writes the result to `tohost` itself. Results obtained with it are labelled as a
// modified environment (docs/verification.md). From M3 on the stock header is used.
//
// A trap would restart at address 0, where there is no program; the testbench's watchdog then
// ends the run as a failure. None of the tests run here expects a trap.

#ifndef RVP_RISCV_TEST_M1_H
#define RVP_RISCV_TEST_M1_H

#define TESTNUM gp
#define RVTEST_RV32U
#define RVTEST_RV64U

#define RVTEST_CODE_BEGIN                                                      \
        .section .text.init;                                                   \
        .globl _start;                                                         \
_start:                                                                        \
        .irp r, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23;   \
        li x\r, 0;                                                             \
        .endr;                                                                 \
        .irp r, 24,25,26,27,28,29,30,31;                                       \
        li x\r, 0;                                                             \
        .endr;

#define RVTEST_CODE_END unimp

#define RVTEST_PASS                                                            \
        fence;                                                                 \
        li   t0, 1;                                                            \
        la   t1, tohost;                                                       \
        sw   t0, 0(t1);                                                        \
9:      j    9b;

#define RVTEST_FAIL                                                            \
        fence;                                                                 \
        slli t0, TESTNUM, 1;                                                   \
        ori  t0, t0, 1;                                                        \
        la   t1, tohost;                                                       \
        sw   t0, 0(t1);                                                        \
9:      j    9b;

#define RVTEST_DATA_BEGIN                                                      \
        .pushsection .tohost,"aw",@progbits;                                   \
        .align 6; .global tohost; tohost: .word 0, 0;                          \
        .align 6; .global fromhost; fromhost: .word 0, 0;                      \
        .popsection;                                                           \
        .align 4; .global begin_signature; begin_signature:

#define RVTEST_DATA_END .align 4; .global end_signature; end_signature:

#endif
