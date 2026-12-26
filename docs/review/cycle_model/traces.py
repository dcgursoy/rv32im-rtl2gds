# Short cycle listings used as evidence in the review findings.
import sys
import rvp_model as M
from directed import NOP, MTVEC, image_of

def show(sim, t0, t1):
    for ln in sim.lines[t0:t1 + 1]:
        print('  ' + ln)

def sec6_wrong_path_redirect(dlat):
    print('== section 6 claim "a squashed instruction raises no redirect": load with a bus error, then JALR through x5')
    print('   x5 has never been written (model: 0xDEADBEEC stands for the unknown value); dmem response after %d cycle(s)' % dlat)
    S = 0x40
    prog = {S: dict(k='load', rd=1, rs1=0, imm=0, size=2), S + 4: dict(k='jalr', rd=0, rs1=5, real=True, imm=0)}
    reg = [0, 0, 0, 0, 0, 0xDEADBEEC, 0, 0]
    sim = M.Sim(image_of(prog), depth=3, mtvec=MTVEC, reg_init=reg, derr=lambda a: a < 0x100,
                d_lat=lambda t: dlat, trace=True)
    sim.run(40)
    ref = M.Ref(image_of(prog), lambda a: False, lambda a: a < 0x100, mtvec=MTVEC, reg_init=reg)
    print('   architectural check:', M.check(sim, ref) or 'pass')
    t = [r['t'] for r in sim.redirs][0]
    show(sim, t - 2, t + 5)
    print('   fetch requests transferred:', ['t=%d %#x' % (t_, a) for (t_, a, run, st) in sim.fetch_x if a > 0x1000 or a == MTVEC])
    print('   commit log:', [(e['t'], e['kind'], hex(e['pc']), e.get('cause')) for e in sim.log if e['pc'] >= S][:3])

def rule5():
    print('== 5.3 rule 5 / H25: redirect, then commit flush while the target request is still held (imem not ready)')
    S = 0x40
    prog = {S: dict(k='load', rd=1, rs1=0, imm=0, size=2), S + 4: dict(k='jal', rd=0, off=0x100)}
    sim = M.Sim(image_of(prog), depth=3, mtvec=MTVEC, derr=lambda a: a < 0x100,
                i_ready=lambda t, busy: not (20 <= t <= 24), trace=True)
    sim.run(40)
    ref = M.Ref(image_of(prog), lambda a: False, lambda a: a < 0x100, mtvec=MTVEC)
    print('   architectural check:', M.check(sim, ref) or 'pass', ' rule-5 events:', sim.stat['rule5'])
    t = [r['t'] for r in sim.redirs][0]
    show(sim, t - 1, t + 8)

def overfetch_trace(depth=3):
    print('== 4.3 over-fetch with a one-cycle memory, FETCH_DEPTH=%d: JAL at 0x40 (to 0x200), FENCE.I at 0x200' % depth)
    prog = {0x40: dict(k='jal', rd=0, off=0x1c0), 0x200: dict(k='fencei')}
    sim = M.Sim(image_of(prog), depth=depth, mtvec=MTVEC, trace=True)
    sim.run(40)
    print('   fetch requests transferred:', ' '.join('%x@t%d' % (a, t) for (t, a, run, st) in sim.fetch_x if t < 26))
    for src, n, r in M.overfetch(sim):
        print('   %s redirect at t=%d by pc %#x: %d sequential words fetched beyond it' % (src, r['t'], r['pc'], n))

def csr_reader():
    print('== H17: CSR instruction, then readers of its rd in a branch, a JALR and a mul (first EX cycle operands)')
    S = 0x40
    for follower in (dict(k='branch', rs1=1, rs2=0, mode='neg', off=0x40),
                     dict(k='jalr', rd=0, rs1=1, real=True, imm=0),
                     dict(k='mul', rd=2, rs1=1, rs2=1)):
        prog = {S: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=2), S + 4: follower}
        kw = dict(mtvec=MTVEC, reg_init=[0, 0x1000, 0x80000200, 0, 0, 0, 0, 0], csr_init=dict(mscratch=0x80000300))
        sim = M.Sim(image_of(prog), depth=3, trace=True, **kw)
        sim.run(60)
        ref = M.Ref(image_of(prog), lambda a: False, lambda a: False, **kw)
        e = [e for e in sim.log if e['pc'] == S + 4][0]
        print('   %-6s ops_first=%s (old x1=0x1000, CSR value 0x80000300)  check: %s' % (
            follower['k'], tuple(hex(x) for x in e['ops_first']), M.check(sim, ref) or 'pass'))

if __name__ == '__main__':
    sec6_wrong_path_redirect(3); sec6_wrong_path_redirect(1); rule5(); overfetch_trace(3); csr_reader()
