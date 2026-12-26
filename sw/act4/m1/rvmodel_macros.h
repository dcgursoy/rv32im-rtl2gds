// What the architecture tests need to know about the testbench of rvp_core (tb/tb_top.sv),
// for a core without CSRs (milestones M1 and M2).
#ifndef _RVMODEL_MACROS_H
#define _RVMODEL_MACROS_H

#define RVMODEL_DATA_SECTION                        \
  .pushsection .tohost,"aw",@progbits              ;\
  .balign 16; .global tohost; tohost: .fill 4,4,0  ;\
  .popsection

// STANDARD_SM_SUPPORTED is left undefined on purpose: there are no CSRs, so the tests must
// not emit boot code or a trap handler.

// A word written to tohost ends the simulation: 1 is a pass, any other odd value a failure.
#define RVMODEL_HALT_PASS   \
  la t0, tohost            ;\
  li t1, 1                 ;\
  sw t1, 0(t0)             ;\
  1: j 1b                  ;\

#define RVMODEL_HALT_FAIL   \
  la t0, tohost            ;\
  li t1, 3                 ;\
  sw t1, 0(t0)             ;\
  1: j 1b                  ;\

// A byte written to the console address is printed.
#define RVMODEL_IO_WRITE_STR(_R1, _R2, _R3, _STR_PTR) \
  li   _R2, 0x10000000       ;\
1:                           ;\
  lbu  _R1, 0(_STR_PTR)      ;\
  beqz _R1, 2f               ;\
  sb   _R1, 0(_R2)           ;\
  addi _STR_PTR, _STR_PTR, 1 ;\
  j 1b                       ;\
2:

// Required by the environment, unused without interrupts.
#define RVMODEL_INTERRUPT_LATENCY 10
#define RVMODEL_TIMER_INT_SOON_DELAY 10000

#endif
