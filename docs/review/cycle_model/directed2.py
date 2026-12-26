# More directed measurements: H22 cost, interrupt round trip (5.2), phase dependence of costs at FETCH_DEPTH < 3,
# coincidence of EX redirect and commit flush, D=1 redirect delay.
import rvp_model as M
from directed import run, ct, NOP, MTVEC, image_of

S = 0x40; MARK = 0x100


def h22():
    print('== H22: taken jump in EX held by mem_wait: cost of the jump on top of the wait (5.10 says "2 plus the wait")')
    ld = dict(k='load', rd=1, rs1=0, imm=0, size=2)
    for w in range(0, 6):
        kw = dict(d_lat=lambda t, w=w: 1 + w)
        a = run({S: ld, S + 4: NOP}, depth=3, T=200, **kw)
        b = run({S: ld, S + 4: dict(k='jal', rd=0, off=4)}, depth=3, T=200, **kw)
        z = run({S: ld, S + 4: NOP}, depth=3, T=200)
        print('   response delayed by %d: wait alone costs %d, wait + taken jump costs %d  -> jump adds %d' % (
            w, ct(a, MARK) - ct(z, MARK), ct(b, MARK) - ct(z, MARK), ct(b, MARK) - ct(a, MARK)))


def roundtrip():
    print('== 5.2: interrupt round trip, handler = 5 CSR instructions + MRET (spec: 24 lost cycles)')
    H = {MTVEC + 4 * i: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0) for i in range(5)}
    H[MTVEC + 20] = dict(k='mret')
    for d in (3, 2, 1):
        base = run(dict(H), depth=d, T=300)
        seen = set()
        for c in range(6, 40):
            # one pulse long enough to be taken once, dropped before the MRET
            sim = run(dict(H), depth=d, T=300, csr_init=dict(MIE=1, mie=0x888),
                      irq=lambda t, c=c: M.MEIP if c - 1 <= t < c + 6 else 0)
            n_irq = sum(1 for e in sim.log if e['kind'] == 'irq')
            if n_irq == 1:
                seen.add(ct(sim, MARK) - ct(base, MARK) - 6)
        print('   FETCH_DEPTH=%d: lost cycles over all arrival times: %s' % (d, sorted(seen)))


def phase():
    print('== cycle costs at FETCH_DEPTH 2 and 1 as a function of where the instruction sits in the fetch pattern')
    evs = {'taken JAL': lambda s: {s: dict(k='jal', rd=0, off=4)},
           'CSR': lambda s: {s: dict(k='csr', csr='mscratch', op='rw', src='reg', rd=1, rs1=0)},
           'FENCE.I': lambda s: {s: dict(k='fencei')},
           'mul': lambda s: {s: dict(k='mul', rd=1, rs1=0, rs2=0)},
           'load-use': None}
    for d in (3, 2, 1):
        base = run({}, depth=d, T=300)
        out = []
        for name, f in evs.items():
            vals = set()
            for s in range(0x40, 0x60, 4):
                if f is None:
                    ld = dict(k='load', rd=1, rs1=0, imm=0, size=2)
                    a = run({s: ld, s + 4: dict(k='alu', rd=2, rs1=3, rs2=0)}, depth=d, T=300)
                    b = run({s: ld, s + 4: dict(k='alu', rd=2, rs1=1, rs2=0)}, depth=d, T=300)
                    vals.add(ct(b, 0x120) - ct(a, 0x120))
                else:
                    vals.add(ct(run(f(s), depth=d, T=300), 0x120) - ct(base, 0x120))
            out.append('%s %s' % (name, sorted(vals)))
        print('   FETCH_DEPTH=%d: %s' % (d, '; '.join(out)))


def d1_delay():
    print('== 5.3: "With FETCH_DEPTH = 1 the target waits for the response of a request already in flight"')
    import run_random as R
    for imode, dmode in (('zero', 'zero'), ('zero', 'rand'), ('serial', 'zero'), ('rand', 'rand')):
        tot = {'EX': [0, 0], 'WB': [0, 0]}
        for seed in range(400):
            sim, ref, info = R.build(seed, 1, imode, dmode)
            sim.run(info['T'])
            for r in sim.redirs:
                tot[r['src']][0] += 1
                if r['O'] or r['hold']:
                    tot[r['src']][1] += 1
        print('   imem %-6s dmem %-5s: EX redirects %6d, of which found a request outstanding or held: %d; '
              'commit flushes %6d, of which: %d' % (imode, dmode, tot['EX'][0], tot['EX'][1], tot['WB'][0], tot['WB'][1]))


def coincidence():
    print('== redirect and commit flush: same cycle / consecutive cycles (5.3 "WB has priority", 5.8, 8.5, H25)')
    import run_random as R
    same = 0; consec = {}
    for depth in (2, 3):
        for seed in range(1500):
            sim, ref, info = R.build(seed, depth, prof='fault')
            sim.run(info['T'])
            same += sim.stat['same_cycle']
            ex_t = set(r['t'] for r in sim.redirs if r['src'] == 'EX')
            for e in sim.log:
                if e['flush'] is not None and (e['t'] - 1) in ex_t:
                    key = (e['kind'], e.get('cause'), e['cls'])
                    consec[key] = consec.get(key, 0) + 1
    print('   same cycle: %d' % same)
    print('   commit flush one cycle after an EX redirect, by what committed: %r' % consec)


if __name__ == '__main__':
    h22(); roundtrip(); phase(); d1_delay(); coincidence()
