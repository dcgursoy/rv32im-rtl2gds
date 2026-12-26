# Random stimulus for rvp_model.py. Usage: python run_random.py -n SEEDS [--prof P] [--variant V]
import random
import sys
from collections import Counter
from multiprocessing import Pool

import rvp_model as M

NREG = 8


def gen_program(r, n_body=88, prof=None):
    prof = prof or {}
    w = dict(alu=26, load=14, store=10, branch=12, jal=4, jalr=3, mul=5, div=2, csr=13, mret=1,
             fencei=2, illegal=2, ecall=2, ebreak=1)
    w.update(prof.get('w', {}))
    kinds = list(w); weights = [w[k] for k in kinds]
    regs = list(range(NREG))

    def rr():
        return r.choice(regs)

    def one(i):
        k = r.choices(kinds, weights)[0]
        d = dict(k=k, imm=r.randrange(1 << 16))
        if k == 'alu':
            d.update(rd=rr(), rs1=rr(), rs2=rr(), al=r.random() < 0.5)
        elif k == 'load':
            d.update(rd=rr(), rs1=rr(), imm=r.randrange(256), size=r.choice([0, 0, 0, 1, 2, 2]))
        elif k == 'store':
            d.update(rs1=rr(), rs2=rr(), imm=r.randrange(256), size=r.choice([0, 0, 0, 1, 2, 2]))
        elif k == 'branch':
            d.update(rs1=rr(), rs2=rr(), p=r.choice([15, 50, 85]), off=4 * r.randint(1, 5))
            if r.random() < 0.15:
                d.update(rs1=0, rs2=0, mode=r.choice(['always', 'never']))
            if r.random() < 0.06:
                d['off'] += 2
        elif k == 'jal':
            d.update(rd=rr(), off=4 * r.randint(1, 4))
            if r.random() < 0.06:
                d['off'] += 2
        elif k == 'jalr':
            d.update(rd=rr(), rs1=rr(), span=4, mis=r.choice([0, 12]))
        elif k in ('mul', 'div'):
            d.update(rd=rr(), rs1=rr(), rs2=rr())
        elif k == 'csr':
            name = r.choices(['mstatus', 'mie', 'mscratch', 'mepc', 'mcause', 'mtval', 'mip', 'mtvec'],
                             [30, 25, 20, 5, 5, 5, 8, prof.get('mtvec_w', 1)])[0]
            d.update(csr=name, op=r.choice(['rw', 'rs', 'rc']), src=r.choice(['reg', 'reg', 'imm']),
                     rd=rr(), rs1=rr(), uimm=r.choice([0, 8, 8, r.randrange(32)]))
        return d

    body = [one(i) for i in range(n_body)]
    body[-1] = dict(k='jal', rd=0, off=-4 * (n_body - 1))
    # handler: returns to mepc for an interrupt, to mepc + 4 for an exception; no faulting instructions
    fill = []
    for _ in range(r.randint(0, 5)):
        c = r.random()
        if c < 0.3:
            fill.append(dict(k='alu', rd=r.choice([4, 5]), rs1=rr(), rs2=rr(), imm=r.randrange(1 << 16)))
        elif c < 0.5:
            fill.append(dict(k='load', rd=r.choice([4, 5]), rs1=rr(), imm=r.randrange(256), size=2, safe=True))
        elif c < 0.7:
            fill.append(dict(k='store', rs1=rr(), rs2=rr(), imm=r.randrange(256), size=2, safe=True))
        elif c < 0.8 and not prof.get('no_md_handler'):
            fill.append(dict(k='mul', rd=5, rs1=rr(), rs2=rr(), imm=r.randrange(1 << 16)))
        elif c < 0.9:
            fill.append(dict(k='csr', csr='mscratch', op='rw', src='reg', rd=r.choice([4, 5]), rs1=rr()))
        else:
            fill.append(dict(k='csr', csr='mie', op='rc', src='reg', rd=0, rs1=rr()))
    handler = [dict(k='csr', csr='mcause', op='rs', src='reg', rd=6, rs1=0),
               dict(k='csr', csr='mepc', op='rs', src='reg', rd=7, rs1=0),
               dict(k='branch', rs1=6, rs2=0, mode='neg', off=8),
               dict(k='alu', mode='add4', rd=7, rs1=7, rs2=0),
               dict(k='csr', csr='mepc', op='rw', src='reg', rd=0, rs1=7)] + fill + [dict(k='mret')]
    prog = body + handler
    return prog, 4 * n_body


def irq_pattern(r, T, density):
    lines = [0] * T
    if density == 0:
        return lines
    for bit in (M.MEIP, M.MSIP, M.MTIP):
        if r.random() < 0.25:
            continue
        t = r.randint(0, 60)
        while t < T:
            ln = r.choice([1, 1, 2, 3, 4, 6, 10, 30, 120])
            for u in range(t, min(T, t + ln)):
                lines[u] |= bit
            t += ln + r.choice([1, 2, 3, 5, 9, 20, 60, 150]) * (1 if density > 1 else 3)
    return lines


def timing(r, mode):
    """Returns (ready_fn, lat_fn) for one interface."""
    if mode == 'zero':
        return (lambda t, busy: True), (lambda t: 1)
    if mode == 'rand':
        p = r.choice([0.3, 0.5, 0.7, 0.9, 1.0]); lat = r.choice([[1, 1, 1, 2, 3], [1, 2, 3, 7], [1]])
        return (lambda t, busy, r=r, p=p: r.random() < p), (lambda t, r=r, lat=lat: r.choice(lat))
    if mode == 'slow':
        return (lambda t, busy, r=r: r.random() < 0.5), (lambda t, r=r: r.randint(3, 12))
    if mode == 'serial':     # one transaction at a time, like the TINY bridge
        lat = r.choice([2, 4, 6])
        return (lambda t, busy: busy == 0), (lambda t, lat=lat: lat)
    raise ValueError(mode)


PROFILES = {
    'default': {},
    'nomd': dict(w=dict(mul=0, div=0), no_md_handler=True),
    'fault': dict(w=dict(load=24, store=14, jal=12, branch=14, jalr=6, alu=14, csr=4, mul=3, div=1), derate=[25, 40]),
    'csr': dict(w=dict(csr=30, alu=20, load=10, store=6, branch=10, mret=3), irq=[2, 2, 2]),
    'csr_nomd': dict(w=dict(csr=30, alu=20, load=10, store=6, branch=10, mret=3, mul=0, div=0), irq=[2, 2, 2], no_md_handler=True),
    'ctl_nomd': dict(w=dict(branch=22, jal=10, jalr=8, alu=20, load=12, store=8, fencei=5, mret=3, csr=8, mul=0, div=0),
                     irq=[2, 2, 2], no_md_handler=True),
    'ctl': dict(w=dict(branch=22, jal=10, jalr=8, alu=20, load=12, store=8, fencei=4, mret=2, csr=6)),
}


def build(seed, depth, imode=None, dmode=None, variant=None, T=None, trace=False, prof=None):
    r = random.Random(seed * 7919 + depth)
    prof = dict(PROFILES[prof] if isinstance(prof, str) else (prof or {}))
    prog, mtvec = gen_program(r, prof=prof)
    n = len(prog)

    def image(addr, prog=prog, n=n):
        return prog[(addr >> 2) % n]
    imode = imode or r.choice(['zero', 'rand', 'rand', 'slow', 'serial'])
    dmode = dmode or r.choice(['zero', 'rand', 'rand', 'slow', 'serial'])
    T = T or (1200 if (imode == 'zero' and dmode == 'zero') else 2200)
    irdy, ilat = timing(r, imode); drdy, dlat = timing(r, dmode)
    ierate = r.choice([0, 0, 10, 25]); derate = r.choice(prof.get('derate', [0, 5, 12, 25]))
    hs = mtvec >> 2

    def ierr(a, n=n, hs=hs, ierate=ierate, seed=seed):
        return ((a >> 2) % n) < hs and (M.H(8, a >> 2, seed) % 1000) < ierate

    def derr(a, derate=derate, seed=seed):
        return a < 0x80000000 and (M.H(7, a >> 2, seed) % 100) < derate
    lines = irq_pattern(r, T, r.choice(prof.get('irq', [0, 1, 2, 2])))
    csr_init = dict(MIE=1, mie=0x888) if r.random() < 0.6 else None
    reg_init = [0] + [M.H(11, seed, i) for i in range(1, NREG)]
    kw = dict(mtvec=mtvec, nreg=NREG, reg_init=reg_init, csr_init=csr_init)
    sim = M.Sim(image, depth=depth, i_ready=irdy, i_lat=ilat, ierr=ierr, d_ready=drdy, d_lat=dlat, derr=derr,
                irq=lambda t, lines=lines: lines[t] if t < len(lines) else 0, trace=trace, variant=variant, **kw)
    ref = M.Ref(image, ierr, derr, **kw)
    info = dict(imode=imode, dmode=dmode, T=T, has_md=any(i['k'] in ('mul', 'div') for i in prog))
    return sim, ref, info


def one(args):
    seed, depth, imode, dmode, variant, prof = args
    sim, ref, info = build(seed, depth, imode, dmode, variant, prof=prof)
    sim.run(info['T'])
    probs = M.check(sim, ref, bound=450)
    # 4.3: an EX redirect belongs to a transfer that commits, unless an older data access faults
    done = {e['uid']: e for e in sim.log}
    flushes = [e for e in sim.log if e['flush'] is not None]
    for rdr in sim.redirs:
        if rdr['src'] != 'EX':
            continue
        e = done.get(rdr['uid'])
        if e is not None:
            if e['kind'] != 'ret':
                probs.append('4.3: instruction that redirected at t=%d later trapped itself' % rdr['t'])
            continue
        nxt = next((f for f in flushes if f['t'] > rdr['t']), None)
        if nxt is None:
            continue                       # run ended
        if not (nxt['kind'] == 'exc' and nxt['cause'] in (5, 7)):
            probs.append('4.3: redirect at t=%d from an instruction squashed by %s cause %s' % (
                rdr['t'], nxt['kind'], nxt.get('cause')))
    st = dict(sim.stat)
    st['commits'] = len(sim.log)
    st['traps'] = sum(1 for e in sim.log if e['kind'] == 'exc')
    st['irqs'] = sum(1 for e in sim.log if e['kind'] == 'irq')
    st['dreq'] = len(sim.dbus)
    st['max_out'] = sim.max_out; st['max_fifo'] = sim.max_fifo
    ofx = 0; ofw = 0
    for src, n, rdr in M.overfetch(sim):
        if src == 'EX':
            ofx = max(ofx, n)
        else:
            ofw = max(ofw, n)
    st['of_ex'] = ofx; st['of_wb'] = ofw
    st['redir_delayed'] = sum(1 for rdr in sim.redirs if not rdr['pres_now'] and not rdr['hold'])
    st['redir_delayed_ex'] = sum(1 for rdr in sim.redirs if not rdr['pres_now'] and not rdr['hold'] and rdr['src'] == 'EX')
    st['ex_redir_out_or_hold'] = sum(1 for rdr in sim.redirs if rdr['src'] == 'EX' and (rdr['O'] or rdr['hold']))
    lat = Counter()
    first_p = {}
    for (t, addr, run) in sim.fetch_p:
        first_p.setdefault(run, t)
    rd_by_t = {rdr['t']: rdr for rdr in sim.redirs}
    worst = (0, None)
    for e in sim.log:
        if e['kind'] == 'irq' and e['irq_since'] is not None:
            rdr = rd_by_t[e['t']]
            p = first_p.get(rdr['newrun'])
            if p is not None:
                L = p - e['irq_since']
                lat[L] += 1
                if L > worst[0]:
                    worst = (L, e['t'])
    st['lat'] = dict(lat); st['lat_worst'] = worst
    return seed, depth, info, probs, st


def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument('-n', type=int, default=300)
    ap.add_argument('--first', type=int, default=0)
    ap.add_argument('--variant', default=None)
    ap.add_argument('--imode', default=None)
    ap.add_argument('--dmode', default=None)
    ap.add_argument('--prof', default='default')
    ap.add_argument('--depths', default='1,2,3')
    a = ap.parse_args()
    variant = {a.variant: True} if a.variant else None
    with Pool() as pool:
        for depth in [int(x) for x in a.depths.split(',')]:
            jobs = [(seed, depth, a.imode, a.dmode, variant, a.prof) for seed in range(a.first, a.first + a.n)]
            res = pool.map(one, jobs, chunksize=8)
            bad = [(s, i, p) for (s, d, i, p, st) in res if p]
            agg = Counter(); mx = Counter(); lat = Counter(); lat_zero = Counter(); worst = (0, None, None)
            for (s, d, i, p, st) in res:
                zz = i['imode'] == 'zero' and i['dmode'] == 'zero' and not i['has_md']
                for k, v in st.items():
                    if k == 'lat':
                        for x, y in v.items():
                            lat[x] += y
                            if zz:
                                lat_zero[x] += y
                    elif k == 'lat_worst':
                        if zz and v[0] > worst[0]:
                            worst = (v[0], s, v[1])
                    elif k.startswith('max_') or k.startswith('of_'):
                        mx[k] = max(mx[k], v)
                    else:
                        agg[k] += v
            zero = [(s, i, st) for (s, d, i, p, st) in res if i['imode'] == 'zero']
            zz2 = [(s, i, st) for (s, d, i, p, st) in res if i['imode'] == 'zero' and i['dmode'] == 'zero']
            print('FETCH_DEPTH=%d prof=%s seeds=%d..%d failures=%d' % (depth, a.prof, a.first, a.first + a.n - 1, len(bad)))
            for s, i, p in bad[:6]:
                print('   seed %d (%s/%s): %s' % (s, i['imode'], i['dmode'], p[:2]))
            print('   totals:', dict(agg))
            print('   maxima:', dict(mx))
            print('   zero-wait imem runs: %d; redirects (no held request) whose target was not presented in the redirect cycle: %d (EX: %d)' % (
                len(zero), sum(st['redir_delayed'] for _, _, st in zero), sum(st['redir_delayed_ex'] for _, _, st in zero)))
            print('   zero-wait imem AND dmem runs: %d; same count: %d' % (len(zz2), sum(st['redir_delayed'] for _, _, st in zz2)))
            print('   interrupt latency histogram (zero-wait both sides, program without mul/div): %s worst=%r' % (
                dict(sorted(lat_zero.items())), worst))
            sys.stdout.flush()


if __name__ == '__main__':
    main()
