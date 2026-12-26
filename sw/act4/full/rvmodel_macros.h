// What the architecture tests need to know about rvp_full_top and its testbench (tb/tb_top.sv).
#ifndef _RVMODEL_MACROS_H
#define _RVMODEL_MACROS_H

#define RVMODEL_DATA_SECTION                        \
  .pushsection .tohost,"aw",@progbits              ;\
  .balign 16; .global tohost; tohost: .fill 4,4,0  ;\
  .popsection

// The standard machine-mode CSRs exist: the framework's own boot code and trap handler run.
#define STANDARD_SM_SUPPORTED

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

// No memory and no device here: a bus error (docs/spec.md section 4.4).
#define RVMODEL_ACCESS_FAULT_ADDRESS 0x40000000

// The timer block of rvp_full_top (docs/spec.md section 5.13). mtime counts clock cycles.
#define RVMODEL_MTIME_ADDRESS    0x0200BFF8
#define RVMODEL_MTIMECMP_ADDRESS 0x02004000
#define RVMODEL_MSIP_ADDRESS     0x02000000

// How often mip is polled for a change at its source, and how far ahead "soon" is in mtime.
#define RVMODEL_INTERRUPT_LATENCY    100
#define RVMODEL_TIMER_INT_SOON_DELAY 1000

// The external interrupt comes from the testbench, which raises and lowers irq_ext_i.
#define RVMODEL_SET_MEXT_INT(_R1, _R2) \
  li _R1, 0x800                       ;\
  li _R2, 0x10000004                  ;\
  sw _R1, 0(_R2)

#define RVMODEL_CLR_MEXT_INT(_R1, _R2) \
  li _R1, 0x800                       ;\
  li _R2, 0x10000008                  ;\
  sw _R1, 0(_R2)

#endif
