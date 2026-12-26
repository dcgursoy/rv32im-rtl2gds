# Directed measurements against the figures of spec rev 0.2: 5.3 throughput, 5.14 cycle costs,
# 3.4 latency table, 4.3 over-fetch bounds. Zero-wait memories unless stated.
import sys
import rvp_model as M

NOP = dict(k='alu', rd=0, rs1=0, rs2=0, imm=0)
MTVEC = 0x400


def image_of(prog):
    def image(addr):
        return prog.get(addr, NOP)
    return image


def run(prog, depth=3, T=120, trace=False, **kw):
    kw.setdefault('mtvec', MTVEC)
    sim = M.Sim(image_of(prog), depth=depth, trace=trace, **kw)
    sim.run(T)
    refkw = {k: v for k, v in kw.items() if k in ('mtvec', 'nreg', 'reg_init', 'csr_init')}
    ref = M.Ref(image_of(prog), kw.get('ierr', lambda a: False), kw.get('derr', lambda a: False), **refkw)
    probs = M.check(sim, ref)
    if probs:
        print('   !! model/reference problem:', probs[:3])
    return sim


def ct(sim, pc, nth=0, kind=None):
    hits = [e['t'] for e in sim.log if e['pc'] == pc and (kind is None or e['kind'] == kind)]
    return hits[nth] if len(hits) > nth else None


def throughput():
    print('== 5.3 throughput, one-cycle memory, straight-line code')
    for d in (3, 2, 1):
        sim = run({}, depth=d, T=330)
        n = sum(1 for e in sim.log if 30 <= e['t'] < 330)
        print('   FETCH_DEPTH=%d: %d instructions in 300 cycles (%.3f per cycle), max outstanding %d, max FIFO %d' % (
            d, n, n / 300.0, sim.max_out, sim.max_fifo))


def costs():
    print('== 5.14 cycle costs: commit time of a marker instruction, event program minus baseline program')
    S = 0x40; MARK = 0x100
    ON = dict(MIE=1, mie=0x888)
    rows = []
    for d in (3, 2, 1):
        res = {}
        base = run({}, depth=d, T=260)
        # taken jump to the next instruction: same instruction count as the baseline
        res['taken JAL'] = ct(run({S: dict(k='jal', rd=0, off=4)}, depth=d, T=260), MARK) - ct(base, MARK)
        res['taken branch'] = ct(run({S: dict(k='branch', rs1=0, rs2=0, mode='always', off=4)}, depth=d, T=260), MARK) - ct(base, MARK)
        res['JALR'] = ct(run({S: dict(k='jalr', rd=0, rs1=0, abs=S + 4)}, depth=d, T=260), MARK) - ct(base, MARK)
        ld = dict(k='load', rd=1, rs1=0, imm=0, size=2)
        a = run({S: ld, S + 4: dict(k='alu', rd=2, rs1=3, rs2=0)}, depth=d, T=260)
        b = run({S: ld, S + 4: dict(k='alu', rd=2, rs1=1, rs2=0)}, depth=d, T=260)
        res['load-use'] = ct(b, MARK) - ct(a, MARK)
        b2 = run({S: ld, S + 4: NOP, S + 8: dict(k='alu', rd=2, rs1=1, rs2=0)}, depth=d, T=260)
        res['load, use at distance 2'] = ct(b2, MARK) - ct(a, MARK)
        res['back-to-back loads'] = ct(run({S: ld, S + 4: dict(ld, rd=2)}, depth=d, T=260), MARK) - ct(base, MARK)
        res['mul'] = ct(run({S: dict(k='mul', rd=1, rs1=0, rs2=0)}, depth=d, T=260), MARK) - ct(base, MARK)
        res['div'] = ct(run({S: dict(k='div', rd=1, rs1=0, rs2=0)}, depth=d, T=260), MARK) - ct(base, MARK)
        res['CSR'] = ct(run({S: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0)}, depth=d, T=260), MARK) - ct(base, MARK)
        res['CSR x2'] = ct(run({S: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0),
                                S + 4: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=2, rs1=0)}, depth=d, T=260), MARK) - ct(base, MARK)
        res['MRET'] = ct(run({S: dict(k='mret')}, depth=d, T=260, csr_init=dict(mepc=S + 4)), MARK) - ct(base, MARK)
        res['FENCE.I'] = ct(run({S: dict(k='fencei')}, depth=d, T=260), MARK) - ct(base, MARK)
        # exception with the handler at the next instruction: the trap replaces the retirement
        res['exception'] = ct(run({S: dict(k='ecall')}, depth=d, T=260, mtvec=S + 4), MARK) - ct(base, MARK)
        # interrupt displacing the instruction at S, handler = S itself, so S executes after the trap
        best = None
        for c in range(4, 80):
            sim = run({}, depth=d, T=260, mtvec=S, csr_init=dict(ON),
                      irq=lambda t, c=c: M.MEIP if t >= c - 1 else 0)
            irqs = [e for e in sim.log if e['kind'] == 'irq']
            if irqs and irqs[0]['pc'] == S:
                best = ct(sim, MARK) - ct(base, MARK)
                break
        res['interrupt'] = best
        rows.append((d, res))
    names = list(rows[0][1])
    spec = {'taken JAL': 2, 'taken branch': 2, 'JALR': 2, 'load-use': 1, 'load, use at distance 2': 0,
            'back-to-back loads': 0, 'mul': 4, 'div': 34, 'CSR': 3, 'CSR x2': 6, 'MRET': 4, 'FENCE.I': 4,
            'exception': 4, 'interrupt': 5}
    print('   %-26s %6s | %7s %7s %7s' % ('event', '5.14', 'D=3', 'D=2', 'D=1'))
    for n in names:
        print('   %-26s %6s | %7s %7s %7s' % (n, spec[n], rows[0][1][n], rows[1][1][n], rows[2][1][n]))


def situation(cy):
    """Classifies cycle c for the 3.4 table."""
    out = []
    if cy['flush'] is not None:
        out.append('flush-class in WB (%s)' % cy['wb'])
    if cy['memcls'] in ('exc', 'irq', 'mret', 'fencei'):
        out.append('flush-class in MEM (%s)' % cy['mem'])
    if cy['excls'] in ('exc', 'irq', 'mret', 'fencei'):
        out.append('flush-class in EX (%s)' % cy['ex'])
    if cy['wbcls'] == 'csr':
        out.append('CSR in WB')
    if cy['memcls'] == 'csr':
        out.append('CSR in MEM')
    if cy['excls'] == 'csr':
        out.append('CSR in EX')
    if cy['redirect'] is not None:
        out.append('taken transfer in first EX cycle')
    if cy['ldu']:
        out.append('load-use hold')
    if cy['id_adv']:
        out.append('instruction leaves decode')
    if not cy['idv']:
        out.append('decode empty')
    return ', '.join(out) or 'other'


def latency(depths=(3, 2, 1), verbose=True):
    print('== 3.4 latency table: c = first cycle the request is visible, handler request presented in c + L')
    S = 0x40
    ON = dict(MIE=1, mie=0x888)
    progs = {
        'straight line': ({}, {}),
        'load + consumer': ({S: dict(k='load', rd=1, rs1=0, imm=0, size=2), S + 4: dict(k='alu', rd=2, rs1=1, rs2=0)}, {}),
        'CSR (mscratch)': ({S: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0)}, {}),
        'two CSR': ({S: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0),
                     S + 4: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0)}, {}),
        'taken JAL': ({S: dict(k='jal', rd=0, off=0x40)}, {}),
        'FENCE.I': ({S: dict(k='fencei')}, {}),
        'MRET (MPIE=1)': ({S: dict(k='mret')}, dict(mepc=0x80, MPIE=1)),
        'ECALL': ({S: dict(k='ecall')}, {}),
        'JAL then FENCE.I at target': ({S: dict(k='jal', rd=0, off=0x40), S + 0x40: dict(k='fencei')}, {}),
        'FENCE.I, FENCE.I': ({S: dict(k='fencei'), S + 4: dict(k='fencei')}, {}),
        'CSR, JAL': ({S: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0), S + 4: dict(k='jal', rd=0, off=0x40)}, {}),
        'load, JAL, consumer': ({S: dict(k='load', rd=1, rs1=0, imm=0, size=2), S + 4: dict(k='jal', rd=0, off=0x40),
                                 S + 0x44: dict(k='alu', rd=2, rs1=1, rs2=0)}, {}),
    }
    for d in depths:
        table = {}
        worst = (0, None)
        for name, (prog, ci) in progs.items():
            init = dict(ON); init.update(ci)
            for c in range(3, 60):
                sim = run(prog, depth=d, T=110, trace=True, csr_init=init, mtvec=MTVEC,
                          irq=lambda t, c=c: M.MEIP if t >= c - 1 else 0)
                if c >= len(sim.cyc) or not sim.cyc[c]['irq_req'] or sim.cyc[c - 1]['irq_req']:
                    continue
                irqs = [e for e in sim.log if e['kind'] == 'irq']
                excs = [e for e in sim.log if e['kind'] == 'exc']
                sit = situation(sim.cyc[c])
                if not irqs or (excs and excs[0]['t'] < irqs[0]['t']):
                    table.setdefault(sit + ' [exception first: MIE cleared, interrupt not taken]', set()).add(None)
                    continue
                p = min(t for (t, addr, run_) in sim.fetch_p if addr == MTVEC)
                L = p - c
                table.setdefault(sit, set()).add(L)
                if L > worst[0]:
                    worst = (L, (name, c))
        print('   FETCH_DEPTH=%d  (worst L = %d in %r)' % (d, worst[0], worst[1]))
        if verbose:
            for sit in sorted(table):
                print('      %-62s L in %s' % (sit, sorted(x for x in table[sit] if x is not None) or '-'))


def overfetch_directed():
    print('== 4.3 over-fetch: words fetched sequentially beyond the redirecting instruction (worst over timing sweeps)')
    import random
    S = 0x40
    for d in (3, 2, 1):
        worst_ex = 0; worst_wb = 0; wex = wwb = None
        for seed in range(3000):
            r = random.Random(seed)
            kind = r.choice(['jal', 'fencei', 'mret', 'ecall', 'loadfault', 'irq', 'mis'])
            prog = {}
            derr = lambda a: False
            pre = r.choice(['none', 'div', 'load', 'mul'])
            if pre == 'div':
                prog[S - 4] = dict(k='div', rd=3, rs1=0, rs2=0)
            elif pre == 'mul':
                prog[S - 4] = dict(k='mul', rd=3, rs1=0, rs2=0)
            elif pre == 'load':
                prog[S - 4] = dict(k='load', rd=3, rs1=0, imm=0x10, size=2, safe=True)
            ci = dict(mepc=0x200)
            irq = lambda t: 0
            if kind == 'jal':
                prog[S] = dict(k='jal', rd=0, off=0x100)
            elif kind == 'fencei':
                prog[S] = dict(k='fencei')
            elif kind == 'mret':
                prog[S] = dict(k='mret')
            elif kind == 'ecall':
                prog[S] = dict(k='ecall')
            elif kind == 'mis':
                prog[S] = dict(k='jal', rd=0, off=0x102)
            elif kind == 'loadfault':
                prog[S] = dict(k='load', rd=1, rs1=0, imm=0, size=2)
                derr = lambda a: a < 0x100
                if r.random() < 0.5:
                    prog[S + 4] = dict(k='load', rd=2, rs1=0, imm=4, size=2)
            else:
                c = r.randint(5, 40)
                ci.update(MIE=1, mie=0x888)
                irq = lambda t, c=c: M.MEIP if t >= c else 0
            ip = r.choice([1.0, 1.0, 0.7, 0.4]); il = r.choice([[1], [1, 2], [1, 3, 6], [8]])
            dp = r.choice([1.0, 0.6, 0.3]); dl = r.choice([[1], [1, 2, 4], [10], [20]])
            sim = M.Sim(image_of(prog), depth=d, mtvec=MTVEC, csr_init=ci, irq=irq, derr=derr,
                        i_ready=lambda t, busy, r=r, ip=ip: r.random() < ip, i_lat=lambda t, r=r, il=il: r.choice(il),
                        d_ready=lambda t, busy, r=r, dp=dp: r.random() < dp, d_lat=lambda t, r=r, dl=dl: r.choice(dl))
            sim.run(200)
            if sim.problems:
                print('   !! seed', seed, sim.problems[:2])
            for src, n, rdr in M.overfetch(sim):
                if src == 'EX' and n > worst_ex:
                    worst_ex = n; wex = (seed, kind, rdr['t'])
                if src == 'WB' and n > worst_wb:
                    worst_wb = n; wwb = (seed, kind, rdr['t'])
        print('   FETCH_DEPTH=%d: beyond a taken transfer: max %d words (4.3 says at most %d)  %r' % (d, worst_ex, d, wex))
        print('                  beyond a trap, MRET or FENCE.I: max %d words (4.3 says at most %d)  %r' % (worst_wb, d + 2, wwb))


if __name__ == '__main__':
    what = sys.argv[1:] or ['throughput', 'costs', 'latency', 'overfetch']
    if 'throughput' in what:
        throughput()
    if 'costs' in what:
        costs()
    if 'latency' in what:
        latency()
    if 'overfetch' in what:
        overfetch_directed()
