# Tool self-test: the smallest program that needs the pinned compiler, the multilib choice,
# and a reference model to all work. Built twice by run.sh: for FULL (RV32IM, uses MUL) and
# for TINY (RV32E, WITH_M undefined). Ends through HTIF: writes 1 to tohost for pass.

        .section .text.init
        .globl  _start
_start:
        li      a0, 6
        li      a1, 7
#ifdef WITH_M
        mul     a2, a0, a1
#else
        slli    a2, a0, 3               # 6*8
        sub     a2, a2, a0              # 6*7
#endif
        csrr    a3, mhartid             # needs Zicsr in -march
        add     a2, a2, a3              # mhartid is 0
        li      a4, 42
        bne     a2, a4, fail
        li      a0, 1                   # tohost = 1: pass
        j       finish
fail:
        li      a0, 3                   # tohost = 3: fail, exit code 1
finish:
        la      t0, tohost
        sw      a0, 0(t0)
        sw      zero, 4(t0)
1:      j       1b

        .section .tohost, "aw", @progbits
        .balign 64
        .globl  tohost
tohost: .dword  0
        .globl  fromhost
fromhost: .dword 0
