# Reviewer's cycle model of docs/spec.md revision 0.2, sections 5.3 to 5.12, "as written".
# Abstract datapath: values are 32-bit integers produced by hash functions of the operands, so a wrong
# operand shows up as a wrong value. Control (stalls, holds, flushes, fetch, bus handshakes) follows
# the text rule by rule; each block names the rule it implements.
#
# The architectural reference (class Ref) executes the same program in program order and is driven
# by the commit log of the pipeline model (the lockstep method of spec 8.1).
from collections import deque

M32 = 0xffffffff
M64 = (1 << 64) - 1

MEIP, MSIP, MTIP = 1 << 11, 1 << 3, 1 << 7
IRQ_PRIO = ((11, MEIP), (3, MSIP), (7, MTIP))          # 3.4 priority order


def H(*a):
    x = 0x9E3779B97F4A7C15
    for v in a:
        x ^= (v & M64)
        x = (x * 0xBF58476D1CE4E5B9) & M64
        x ^= x >> 31
    return (x >> 13) & M32


# ----------------------------------------------------------------------------- instruction semantics
# Shared by the pipeline model and the reference. They are pure functions of operand values.

def reads(ins):
    k = ins['k']
    if k in ('alu', 'mul', 'div', 'branch', 'store'):
        return ins.get('rs1', 0), ins.get('rs2', 0)
    if k in ('load', 'jalr'):
        return ins.get('rs1', 0), 0
    if k == 'csr' and ins.get('src', 'reg') == 'reg':
        return ins.get('rs1', 0), 0
    return 0, 0


def writes_rd(ins):
    return ins['k'] in ('alu', 'load', 'mul', 'div', 'jal', 'jalr', 'csr') and ins.get('rd', 0) != 0


def f_alu(ins, a, b):
    m = ins.get('mode')
    if m == 'add4':
        return (a + 4) & M32
    if m == 'li':
        return ins['imm'] & M32
    v = H(1, ins.get('imm', 0), a, b)
    if ins.get('al'):
        v &= ~3 & M32
    return v


def f_addr(ins, a):
    if ins.get('safe'):
        return 0x80000000 | ((a + ins.get('imm', 0)) & 0xfc)
    return (a + ins.get('imm', 0)) & 0xff


def misal(size, addr):
    return (addr & ((1 << size) - 1)) != 0


def f_taken(ins, a, b):
    m = ins.get('mode', 'data')
    if m == 'neg':
        return ((a >> 31) & 1) == 1
    if m == 'eq':
        return a == b
    if m == 'always':
        return True
    if m == 'never':
        return False
    return (H(2, ins.get('imm', 0), a, b) % 100) < ins.get('p', 50)


def f_jalr_tgt(ins, pc, a):
    if 'abs' in ins:
        return ins['abs']
    if ins.get('real'):
        return (a + ins.get('imm', 0)) & M32
    t = (pc + 4 * (1 + (a % ins.get('span', 4)))) & M32
    if ins.get('mis') and (H(4, a) % ins['mis']) == 0:
        t |= 2
    return t


def f_md(ins, a, b):
    return H(6, ins.get('imm', 0), a, b)


def f_load(word, size, addr):
    return H(3, word, size, addr & 3)


def mem_init(wa):
    return H(5, wa)


CSR_MASK = dict(mstatus=0x88, mie=0x888, mscratch=M32, mepc=M32 & ~3, mcause=0x8000001f, mtval=M32,
                mtvec=M32 & ~3, mip=0)


class Csr:
    def __init__(s, mtvec):
        s.MIE = 0; s.MPIE = 0; s.mie = 0; s.mip = 0
        s.mscratch = 0; s.mepc = 0; s.mcause = 0; s.mtval = 0; s.mtvec = mtvec

    def read(s, name):
        if name == 'mstatus':
            return 0x1800 | (s.MPIE << 7) | (s.MIE << 3)
        return getattr(s, name)

    def write(s, name, v):
        v &= CSR_MASK[name]
        if name == 'mstatus':
            s.MIE = (v >> 3) & 1; s.MPIE = (v >> 7) & 1
        elif name == 'mip':
            pass
        else:
            setattr(s, name, v)

    def trap(s, pc, cause, tval, interrupt):
        s.mepc = pc & ~3 & M32
        s.mcause = (0x80000000 if interrupt else 0) | cause
        s.mtval = tval
        s.MPIE = s.MIE; s.MIE = 0

    def mret(s):
        s.MIE = s.MPIE; s.MPIE = 1

    def snap(s):
        return (s.MIE, s.MPIE, s.mie, s.mscratch, s.mepc, s.mcause, s.mtval, s.mtvec)


def csr_new(ins, old, operand):
    """Returns the value to write, or None if the instruction does not write (3.2)."""
    op = ins.get('op', 'rw')
    if op == 'rw':
        return operand
    nz = (ins.get('rs1', 0) != 0) if ins.get('src', 'reg') == 'reg' else (ins.get('uimm', 0) != 0)
    if not nz:
        return None
    return (old | operand) if op == 'rs' else (old & ~operand & M32)


def irq_cause(pend_en):
    for c, bit in IRQ_PRIO:
        if pend_en & bit:
            return c
    return None


# ----------------------------------------------------------------------------- bus slave (4.2 P4, P5)
class Slave:
    """Request/response slave. ready_fn(t, busy) -> bool, lat_fn(t) -> cycles (>= 1). Responses in order,
    one per cycle, never earlier than the cycle after the transfer."""

    def __init__(s, ready_fn, lat_fn):
        s.ready_fn = ready_fn; s.lat_fn = lat_fn
        s.q = deque(); s.last_due = -1; s.cached = {}

    def ready(s, t):
        if t not in s.cached:
            s.cached = {t: bool(s.ready_fn(t, len(s.q)))}
        return s.cached[t]

    def rsp(s, t):
        if s.q and s.q[0][0] <= t:
            return s.q[0][1]
        return None

    def pop(s):
        s.q.popleft()

    def accept(s, t, payload):
        due = max(t + max(1, s.lat_fn(t)), s.last_due + 1)
        s.last_due = due
        s.q.append((due, payload))


# ----------------------------------------------------------------------------- pipeline model
class Sim:
    def __init__(s, image, depth=3, mtvec=0x400, nreg=8,
                 i_ready=lambda t, busy: True, i_lat=lambda t: 1, ierr=lambda a: False,
                 d_ready=lambda t, busy: True, d_lat=lambda t: 1, derr=lambda a: False,
                 irq=lambda t: 0, mul_cycles=5, div_cycles=35, reset_pc=0, reg_init=None,
                 csr_init=None, trace=False, variant=None):
        s.image = image; s.depth = depth; s.nreg = nreg
        s.im = Slave(i_ready, i_lat); s.dm = Slave(d_ready, d_lat)
        s.ierr = ierr; s.derr = derr; s.irq = irq
        s.mulc = mul_cycles; s.divc = div_cycles
        s.trace = trace; s.variant = variant or {}
        s.t = 0
        # 5.3 state (reset values: section 6)
        s.fetch_en = False; s.fetch_pc = reset_pc; s.head_pc = reset_pc
        s.fifo = deque(); s.out_cnt = 0; s.disc = 0; s.hold = None
        # pipeline registers
        s.EX = s.MEM = s.WB = None
        s.reg = list(reg_init) if reg_init else [0] * nreg
        s.csr = Csr(mtvec)
        if csr_init:
            for k_, v_ in csr_init.items():
                setattr(s.csr, k_, v_)
        s.dmem = {}
        # bookkeeping (not design state)
        s.uid = 0; s.runid = 0
        s.log = []          # commit events
        s.dbus = []         # transferred data requests
        s.fetch_x = []      # transferred fetch requests (t, addr, run, stale)
        s.fetch_p = []      # first presentation of each request (t, addr, run)
        s.redirs = []       # (t, src, pc, run_of_instr, target, presented_same_cycle, out_cnt, had_hold)
        s.problems = []
        s.prev_d = None; s.prev_i = None
        s.max_out = 0; s.max_fifo = 0; s.max_dout = 0
        s.expect_T = None
        s.irq_since = None  # first cycle of the current continuous irq_req = 1 stretch
        s.watch = False     # 3.4 "immediately" claim, see step()
        s.lines = []        # trace text
        s.d_out = 0
        s.stat = dict(redir_ex=0, flush_wb=0, same_cycle=0, flush_after_redir=0, redir_supp=0,
                      hold_redirect=0, rule5=0, wt_used=0, capture=0, ldu=0, csrhold=0,
                      rsp_in_redirect=0, T_delayed=0, stale_xfer_same=0, redir_while_memwait=0,
                      md_done_memwait=0, md_abort=0, b2b_mem=0, irq_dropped_taken=0)
        s.last_redir_t = -9
        s.cyc = []          # per-cycle situation record (only with trace)

    def prob(s, msg):
        s.problems.append((s.t, msg))

    # ---- helpers
    @staticmethod
    def fc(i):                      # 5.2 item 3: flush class
        return i is not None and i['cls'] in ('exc', 'irq', 'mret', 'fencei')

    def fwd(s, r, opreg):           # 5.9, first match wins
        if r == 0:
            return 0, 'x0'
        m, w = s.MEM, s.WB
        if m is not None and m['we'] and m['rd'] == r and m['cls'] not in ('load', 'csr', 'exc', 'irq'):
            return m['res'], 'MEM'
        if w is not None and w['we'] and w['rd'] == r and w['cls'] not in ('csr', 'exc', 'irq'):
            return w['res'], 'WB'
        return opreg, 'REG'

    def nm(s, i):
        if i is None:
            return '-'
        c = i['cls']
        tag = {'exc': '!E%d' % (i['cause'] or 0), 'irq': '!I%d' % (i['cause'] or 0)}.get(c, '')
        return '%s@%x%s' % (i['k'], i['pc'], tag)

    # ---- one clock cycle
    def step(s):
        t = s.t; D = s.depth; csr = s.csr; V = s.variant
        # inputs of this cycle
        i_ready = s.im.ready(t); i_rsp = s.im.rsp(t)
        d_ready = s.dm.ready(t); d_rsp = s.dm.rsp(t)
        lines = s.irq(t)
        wb, mem, ex = s.WB, s.MEM, s.EX
        # 5.12 step 1: irq_req from registers only
        irq_req = bool(csr.MIE and (csr.mip & csr.mie))
        if irq_req:
            if s.irq_since is None:
                s.irq_since = t
        else:
            s.irq_since = None
            s.watch = False
        pre = csr.snap()

        # ------------------------------------------------------------ WB (5.7)
        flush = None; rf_we = None; ev = None; wb_writes = None
        csr_upd = None
        if wb is not None:
            c = wb['cls']
            ev = dict(t=t, pc=wb['pc'], uid=wb['uid'], k=wb['k'], cls=c, run=wb['run'],
                      ops_first=wb.get('ops_first'), ops_last=wb.get('ops_last'), md_ops=wb.get('md_ops'),
                      dec_snap=wb['dec_snap'], dec_t=wb['dec_t'], pre=pre, taken=wb.get('taken'),
                      irq_since=wb.get('irq_since'))
            if c == 'exc':
                ev['kind'] = 'exc'; ev['cause'] = wb['cause']; ev['tval'] = wb['tval']
                flush = csr.mtvec
                csr_upd = ('trap', wb['pc'], wb['cause'], wb['tval'], False)
            elif c == 'irq':
                ev['kind'] = 'irq'; ev['cause'] = wb['cause']; ev['mip_dec'] = wb['mip_dec']
                ev['mip_now'] = csr.mip
                flush = csr.mtvec
                csr_upd = ('trap', wb['pc'], wb['cause'], 0, True)
            else:
                ev['kind'] = 'ret'
                if c == 'mret':
                    flush = csr.mepc; csr_upd = ('mret',)
                elif c == 'fencei':
                    flush = (wb['pc'] + 4) & M32
                elif c == 'csr':
                    name = wb['ins']['csr']
                    old = csr.read(name)
                    new = csr_new(wb['ins'], old, wb['res'])
                    ev['csr'] = (name, old, new)
                    if wb['we']:
                        rf_we = (wb['rd'], old)
                    if new is not None:
                        csr_upd = ('write', name, new)
                else:
                    if wb['we']:
                        rf_we = (wb['rd'], wb['res'])
                ev['rdval'] = rf_we[1] if rf_we else None
                # 5.4 write-through returns the MEM/WB result register
                if wb['we']:
                    wb_writes = (wb['rd'], wb['res'], c)
            ev['flush'] = flush

        # ------------------------------------------------------------ MEM (5.6, 5.8)
        mem_pending = mem is not None and mem['memreq']
        rsp_valid = d_rsp is not None
        if rsp_valid and not mem_pending:
            s.prob('data response with nothing waiting in MEM')
        rsp_err = rsp_valid and d_rsp['err']
        mem_wait = mem_pending and not rsp_valid
        if flush is not None and mem_pending:
            s.prob('5.8: commit flush finds MEM waiting for a data response')

        # ------------------------------------------------------------ EX (5.5)
        redirect = None; ex_exc = None; req_valid = False; transferred = False
        ex_wait = False; payload = None; a = b = 0; ex_taken = None
        fc_older = s.fc(mem) or s.fc(wb)
        if ex is not None:
            (a, sa), (b, sb) = s.fwd(ex['rs1'], ex['op'][0]), s.fwd(ex['rs2'], ex['op'][1])
            if ex['first']:
                ex['ops_first'] = (a, b); ex['src_first'] = (sa, sb)
            ex['ops_last'] = (a, b)
            live = ex['cls'] not in ('exc', 'irq')
            k = ex['k'] if live else None
            ins = ex['ins']
            # 5.9 claims, asserted unconditionally as the text says the RTL will
            if live and mem is not None and mem['cls'] == 'load' and mem['we'] and mem['rd'] in (ex['rs1'], ex['rs2']):
                s.prob('5.9: EX needs the result of a load that is still in MEM')
            if k in ('branch', 'jal', 'jalr'):
                if k == 'branch':
                    taken = f_taken(ins, a, b); tgt = (ex['pc'] + ins['off']) & M32
                elif k == 'jal':
                    taken = True; tgt = (ex['pc'] + ins['off']) & M32
                else:
                    taken = True; tgt = f_jalr_tgt(ins, ex['pc'], a) & ~1
                ex_taken = taken
                if taken and (tgt & 2):
                    ex_exc = (0, tgt)                         # 5.5 alignment check, cause 0
                elif taken and (ex['first'] if not V.get('flag_when_raised') else not ex.get('rdone')):   # 5.5 redirect, first EX cycle only
                    if not fc_older or V.get('no_gate'):
                        redirect = tgt; ex['rdone'] = True; ex['redir_t'] = t
                    else:
                        s.stat['redir_supp'] += 1
            elif k in ('load', 'store'):
                addr = f_addr(ins, a)
                if misal(ins.get('size', 0), addr):
                    ex_exc = (4 if k == 'load' else 6, addr)  # no bus request (3.3)
                else:
                    # rule S1
                    c2 = not fc_older or bool(V.get('s1_no_c2'))
                    c3 = (not mem_pending) or (rsp_valid and (not rsp_err or bool(V.get('s1_no_err'))))
                    if V.get('no_overlap'):                   # the fallback of 4.6
                        c3 = not mem_pending
                    req_valid = c2 and c3
                    payload = (ex['uid'], addr, k == 'store', ins.get('size', 0), b if k == 'store' else 0)
                    transferred = req_valid and d_ready
                    ex_wait = not transferred                # 5.8 ex_wait
                    if transferred and mem_pending:
                        s.stat['b2b_mem'] += 1
            elif k in ('mul', 'div'):
                n = s.mulc if k == 'mul' else s.divc
                if ex['first']:
                    ex['md_ops'] = (a, b)                     # 5.11 operands latched in the first cycle
                ex['cnt'] = min(ex['cnt'] + 1, n)             # runs regardless of mem_wait
                ex_wait = ex['cnt'] < n
                if not ex_wait and mem_wait:
                    s.stat['md_done_memwait'] += 1
        # rule P2, data interface
        if s.prev_d is not None and s.prev_d[0] and not s.prev_d[1]:
            if not req_valid:
                s.prob('P2 dmem: request withdrawn')
            elif payload != s.prev_d[2]:
                s.prob('P2 dmem: payload changed %r -> %r' % (s.prev_d[2], payload))
        s.prev_d = (req_valid, transferred, payload)

        # ------------------------------------------------------------ ID (5.4, 5.8)
        idv = len(s.fifo) > 0
        id_ins = None; id_err = False
        if idv:
            faddr, id_err, frun = s.fifo[0]
            if faddr != s.head_pc:
                s.prob('5.3 guarantee: head_pc %#x but the FIFO head was fetched from %#x' % (s.head_pc, faddr))
            if s.expect_T is not None:
                if faddr != s.expect_T:
                    s.prob('5.3 guarantee: after redirect to %#x ID sees %#x' % (s.expect_T, faddr))
                s.expect_T = None
            id_ins = s.image(faddr)
        ldu = False
        if idv and ex is not None and ex['k'] == 'load' and ex['cls'] == 'load' and ex['rd'] != 0 and not (
                V.get('ldu_not_for_misaligned') and ex_exc is not None):
            # interpretation I1/I2: class in ID/EX is "load" (a load found misaligned in EX still counts);
            # the ID instruction "reads" by its decode, a word with a fetch error or an illegal word reads nothing
            r1, r2 = (0, 0) if (id_err or id_ins['k'] in ('illegal', 'ecall', 'ebreak')) else reads(id_ins)
            if V.get('ldu_raw_fields'):
                r1, r2 = id_ins.get('rs1', 0), id_ins.get('rs2', 0)
            if V.get('ldu_not_for_irq') and irq_req:
                r1 = r2 = 0
            ldu = ex['rd'] in (r1, r2)
        csr_hold = any(x is not None and x['cls'] == 'csr' for x in (ex, mem, wb))
        if V.get('csr_hold_short'):
            csr_hold = any(x is not None and x['cls'] == 'csr' for x in (ex, mem))
        id_wait = ldu or csr_hold
        # 5.9 claim: EX holds a bubble whenever MEM or WB holds a CSR instruction
        if ex is not None and any(x is not None and x['cls'] == 'csr' for x in (mem, wb)):
            s.prob('5.9: EX is valid while MEM or WB holds a CSR instruction')

        # ------------------------------------------------------------ advance rules (5.8)
        pop = False; nEX = ex; nMEM = mem; nWB = None
        if flush is not None:
            nWB = nMEM = nEX = None                           # commit flush overrides waits, aborts mul/div
            if ex is not None and ex['k'] in ('mul', 'div') and ex['cls'] == 'ord':
                s.stat['md_abort'] += 1
            if wb['cls'] == 'irq' and not (csr.mip & dict(IRQ_PRIO)[wb['cause']]):
                s.stat['irq_dropped_taken'] += 1
            s.stat['flush_wb'] += 1
            if redirect is not None:
                s.stat['same_cycle'] += 1
            if t == s.last_redir_t + 1:
                s.stat['flush_after_redir'] += 1
        else:
            mem_adv = not mem_wait
            if mem_adv:
                nWB = mem
                if mem is not None and mem_pending:
                    if rsp_err:                               # 5.6
                        mem['cls'] = 'exc'; mem['cause'] = 5 if mem['k'] == 'load' else 7
                        mem['tval'] = mem['res']; mem['we'] = False
                    elif mem['k'] == 'load':
                        mem['res'] = f_load(d_rsp['word'], mem['ins'].get('size', 0), mem['res'])
                    mem['memreq'] = False
            ex_adv = (not mem_wait) and (not ex_wait)
            if ex_adv:
                nMEM = ex
                if ex is not None:
                    live = ex['cls'] not in ('exc', 'irq')
                    k = ex['k']
                    if live:
                        if ex_exc is not None:
                            ex['cls'] = 'exc'; ex['cause'], ex['tval'] = ex_exc; ex['we'] = False
                            ex['res'] = ex_exc[1]
                        elif k == 'alu':
                            ex['res'] = f_alu(ex['ins'], a, b)
                        elif k in ('jal', 'jalr'):
                            ex['res'] = (ex['pc'] + 4) & M32
                        elif k in ('mul', 'div'):
                            ex['res'] = f_md(ex['ins'], *ex['md_ops'])
                        elif k in ('load', 'store'):
                            ex['res'] = payload[1]; ex['memreq'] = True
                        elif k == 'csr':
                            ex['res'] = a if ex['ins'].get('src', 'reg') == 'reg' else ex['ins'].get('uimm', 0)
                        ex['taken'] = ex_taken
            else:
                nMEM = None if mem_adv else mem
            id_adv = idv and (not mem_wait) and (not ex_wait) and (not id_wait) and redirect is None
            if idv and not mem_wait and not ex_wait and redirect is None:
                if ldu:
                    s.stat['ldu'] += 1
                if csr_hold:
                    s.stat['csrhold'] += 1
            if id_adv:
                pop = True
                s.uid += 1
                ins = id_ins
                d = dict(uid=s.uid, pc=faddr, run=frun, ins=ins, k=ins['k'], cls='ord', cause=None, tval=0,
                         rd=ins.get('rd', 0), we=False, rs1=0, rs2=0, op=[0, 0], res=0, first=True, cnt=0,
                         memreq=False, dec_t=t, dec_snap=(csr.MIE, csr.mie), irq_since=s.irq_since)
                if irq_req and not V.get('no_irq'):
                    # 5.12 step 2: leaves ID as an interrupt carrier with the cause of this cycle
                    d['cls'] = 'irq'; d['cause'] = irq_cause(csr.mip & csr.mie); d['mip_dec'] = csr.mip
                elif id_err:
                    d['cls'] = 'exc'; d['cause'] = 1; d['tval'] = faddr
                elif ins['k'] == 'illegal':
                    d['cls'] = 'exc'; d['cause'] = 2; d['tval'] = H(9, faddr)
                elif ins['k'] == 'ecall':
                    d['cls'] = 'exc'; d['cause'] = 11; d['tval'] = 0
                elif ins['k'] == 'ebreak':
                    d['cls'] = 'exc'; d['cause'] = 3; d['tval'] = faddr
                else:
                    d['cls'] = ins['k'] if ins['k'] in ('load', 'store', 'csr', 'mret', 'fencei') else 'ord'
                    d['we'] = writes_rd(ins)
                    d['rs1'], d['rs2'] = reads(ins)
                    for j, r in enumerate((d['rs1'], d['rs2'])):   # 5.4 register read with write-through
                        if r == 0:
                            v = 0
                        elif wb_writes is not None and wb_writes[0] == r:
                            v = wb_writes[1]; s.stat['wt_used'] += 1
                            if wb_writes[2] == 'csr':
                                s.prob('5.4: write-through taken from a CSR instruction in WB')
                        else:
                            v = s.reg[r]
                        d['op'][j] = v
                nEX = d
            else:
                if ex_adv:
                    nEX = None
                else:
                    nEX = ex
                    if ex is not None:
                        ex['first'] = False
                        if not V.get('no_capture'):
                            if [a, b] != ex['op']:
                                s.stat['capture'] += 1
                            ex['op'] = [a, b]                 # 5.5 operand capture (H6)

        # ------------------------------------------------------------ data bus transfer
        if rsp_valid:
            s.dm.pop(); s.d_out -= 1
        if transferred:
            uid_, addr, we_, size_, wdata = payload
            err = bool(s.derr(addr))
            wa = addr >> 2
            word = s.dmem.get(wa, mem_init(wa))
            if we_ and not err:
                s.dmem[wa] = wdata
            s.dm.accept(t, dict(err=err, word=word))
            s.dbus.append((t, uid_, ex['pc'], addr, we_, size_, wdata))
            s.d_out += 1
        s.max_dout = max(s.max_dout, s.d_out)
        if s.d_out > 1:
            s.prob('4.4: more than one data request outstanding')

        # ------------------------------------------------------------ fetch (5.3)
        fr = flush if flush is not None else redirect        # WB has priority
        src = 'WB' if flush is not None else ('EX' if redirect is not None else None)
        E = len(s.fifo); O = s.out_cnt; Dc = s.disc
        pres = None
        if s.fetch_en:
            if s.hold is not None:                            # held request stays presented (P2)
                pres = dict(s.hold)
                if fr is not None:
                    pres['stale'] = True                      # redirect rule 4 / 5
            elif fr is not None:
                if O < D:                                     # redirect rule 3 (registered count)
                    pres = dict(addr=fr, stale=False, run=s.runid + 1, new=True)
            elif E + O - (Dc if V.get('cap_kept_only') else 0) < D:   # request rule
                pres = dict(addr=s.fetch_pc, stale=False, run=s.runid, new=True)
        if s.prev_i is not None:                              # rule P2, instruction interface
            if pres is None:
                s.prob('P2 imem: request withdrawn')
            elif pres['addr'] != s.prev_i:
                s.prob('P2 imem: address changed %#x -> %#x' % (s.prev_i, pres['addr']))
        xfer = pres is not None and i_ready
        if pres is not None and pres.get('new'):
            s.fetch_p.append((t, pres['addr'], pres['run']))
        rsp = i_rsp is not None
        if rsp and O == 0:
            s.prob('fetch response with nothing outstanding'); rsp = False
        if fr is not None:
            if s.hold is not None:
                s.stat['hold_redirect'] += 1
                if not s.hold['stale'] and s.hold.get('isT'):
                    s.stat['rule5'] += 1
                if xfer:
                    s.stat['stale_xfer_same'] += 1
            elif O >= D:
                s.stat['T_delayed'] += 1
            if rsp:
                s.stat['rsp_in_redirect'] += 1
            if src == 'EX' and mem_wait:
                s.stat['redir_while_memwait'] += 1
            s.redirs.append(dict(t=t, src=src, pc=(wb if flush is not None else ex)['pc'],
                                 run=(wb if flush is not None else ex)['run'], tgt=fr,
                                 pres_now=(pres is not None and not pres['stale']), O=O, E=E,
                                 hold=s.hold is not None, newrun=s.runid + 1,
                                 uid=(wb if flush is not None else ex)['uid']))
            if src == 'EX':
                s.stat['redir_ex'] += 1; s.last_redir_t = t
            s.fifo.clear(); s.head_pc = fr                    # rule 1
            nd = O - (1 if rsp else 0)                        # rule 2
            if xfer and pres['stale'] and not V.get('hold_not_discarded'):
                nd += 1                                       # rule 4
            s.disc = nd
            s.fetch_pc = fr
            if xfer and not pres['stale']:
                s.fetch_pc = (fr + 4) & M32                   # rule 3
            s.runid += 1
            s.expect_T = fr
        else:
            if pop:
                s.fifo.popleft(); s.head_pc = (s.head_pc + 4) & M32   # head rule
            nd = Dc
            if rsp:
                if Dc > 0:
                    nd -= 1                                   # response rule: dropped
                else:
                    r_ = i_rsp
                    s.fifo.append((r_['addr'], r_['err'], r_['run']))
            if xfer:
                if pres['stale']:
                    nd += 1
                else:
                    s.fetch_pc = (s.fetch_pc + 4) & M32       # transfer rule
            s.disc = nd
        if rsp:
            s.im.pop()
        if xfer:
            s.im.accept(t, dict(addr=pres['addr'], err=bool(s.ierr(pres['addr'])), run=pres['run']))
            s.fetch_x.append((t, pres['addr'], pres['run'], pres['stale']))
        s.out_cnt = O - (1 if rsp else 0) + (1 if xfer else 0)
        if pres is not None and not xfer:
            s.hold = dict(addr=pres['addr'], stale=pres['stale'], run=pres['run'],
                          isT=(fr is not None and not pres['stale']) or (s.hold or {}).get('isT', False))
            s.prev_i = pres['addr']
        else:
            s.hold = None; s.prev_i = None
        s.fetch_en = True                                     # enable rule
        if s.out_cnt > D:
            s.prob('4.3: %d fetch requests outstanding, FETCH_DEPTH %d' % (s.out_cnt, D))
        if len(s.fifo) > D:
            s.prob('5.3: fetch FIFO overflow')
        if len(s.fifo) + s.out_cnt > D:
            s.prob('5.3: entries + outstanding = %d > FETCH_DEPTH' % (len(s.fifo) + s.out_cnt))
        if s.disc > s.out_cnt or s.disc < 0:
            s.prob('5.3: discard count %d outside 0..outstanding %d' % (s.disc, s.out_cnt))
        s.max_out = max(s.max_out, s.out_cnt); s.max_fifo = max(s.max_fifo, len(s.fifo))

        # ------------------------------------------------------------ trace
        if s.trace:
            s.cyc.append(dict(t=t, idv=idv, id_adv=pop, ldu=ldu and idv, csr_hold=csr_hold, redirect=redirect,
                              flush=flush, ex=s.nm(ex), mem=s.nm(mem), wb=s.nm(wb),
                              excls=ex['cls'] if ex else None, memcls=mem['cls'] if mem else None,
                              wbcls=wb['cls'] if wb else None, irq_req=irq_req, mem_wait=mem_wait, ex_wait=ex_wait,
                              pres=(pres['addr'], pres['stale']) if pres else None, xfer=xfer, O=O, E=E, Dc=Dc))
            s.lines.append(
                't=%4d ID=%-12s EX=%-14s MEM=%-14s WB=%-14s | irq_req=%d mip=%03x MIE=%d mie=%03x | '
                'mw=%d ew=%d iw=%d dreq=%d%s drsp=%s | %s%s fifo=%d out=%d disc=%d ireq=%s%s irsp=%s' % (
                    t, ('%s@%x' % (id_ins['k'], faddr)) if idv else '-',
                    s.nm(ex), s.nm(mem), s.nm(wb), irq_req, csr.mip, csr.MIE, csr.mie,
                    mem_wait, ex_wait, id_wait, req_valid, '+' if transferred else '',
                    ('E' if rsp_err else 'ok') if rsp_valid else '-',
                    ('FLUSH->%x ' % flush) if flush is not None else '',
                    ('REDIR->%x ' % redirect) if redirect is not None else '',
                    E, O, Dc,
                    ('%x%s' % (pres['addr'], '(stale)' if pres['stale'] else '')) if pres else '-',
                    '+' if xfer else '', ('%x' % i_rsp['addr']) if rsp else '-'))

        # ------------------------------------------------------------ clock edge
        if rf_we is not None:
            if rf_we[0] == 0:
                s.prob('x0 written')
            s.reg[rf_we[0]] = rf_we[1]
        if csr_upd is not None:
            if csr_upd[0] == 'trap':
                csr.trap(*csr_upd[1:])
            elif csr_upd[0] == 'mret':
                csr.mret()
            else:
                csr.write(csr_upd[1], csr_upd[2])
        if ev is not None:
            ev['post'] = csr.snap()
            # 3.4 "immediately" claim: armed when a CSR write or MRET leaves an enabled interrupt pending
            if ev['kind'] != 'irq' and s.watch:
                s.prob('3.4: %s at %#x committed although an enabled interrupt was pending since the '
                       'previous CSR write/MRET' % (ev['k'], ev['pc']))
            s.watch = False
            if ev['kind'] == 'ret' and (ev['cls'] == 'mret' or (ev['cls'] == 'csr' and ev['csr'][2] is not None)):
                if csr.MIE and (lines & csr.mie):
                    s.watch = True
            s.log.append(ev)
        csr.mip = lines & (MEIP | MSIP | MTIP)                # registered once (3.4)
        s.WB, s.MEM, s.EX = nWB, nMEM, nEX
        s.t += 1

    def run(s, n):
        for _ in range(n):
            s.step()
        return s


# ----------------------------------------------------------------------------- architectural reference
class Ref:
    """Executes in program order. step(ev) consumes one commit event of the pipeline model and returns
    None or a description of the first difference."""

    def __init__(s, image, ierr, derr, mtvec=0x400, nreg=8, reset_pc=0, reg_init=None, csr_init=None):
        s.image = image; s.ierr = ierr; s.derr = derr
        s.reg = list(reg_init) if reg_init else [0] * nreg
        s.pc = reset_pc; s.csr = Csr(mtvec); s.mem = {}
        if csr_init:
            for k_, v_ in csr_init.items():
                setattr(s.csr, k_, v_)
        s.acc = []      # data accesses in program order: (pc, addr, we, size, wdata)
        s.n = 0

    def trap(s, pc, cause, tval, interrupt):
        tv = s.csr.mtvec
        s.csr.trap(pc, cause, tval, interrupt)
        s.pc = tv

    def step(s, ev):
        s.n += 1
        pc = s.pc; csr = s.csr
        if ev['pc'] != pc:
            return '%s event at pc %#x, reference pc %#x' % (ev['kind'], ev['pc'], pc)
        if ev['kind'] == 'irq':
            if not csr.MIE:
                return 'interrupt taken with mstatus.MIE = 0 in the reference'
            c = ev['cause']
            bit = dict(IRQ_PRIO)[c]
            if not (csr.mie & bit):
                return 'interrupt cause %d taken with its mie bit clear' % c
            if not (ev['mip_dec'] & bit):
                return 'interrupt cause %d not pending in the decision cycle' % c
            if irq_cause(ev['mip_dec'] & csr.mie) != c:
                return 'interrupt cause %d is not the highest priority of mip_dec & mie' % c
            if ev['dec_snap'] != (ev['pre'][0], ev['pre'][2]):
                return '3.4/5.12: MIE/mie changed between the decision and the commit of the carrier'
            s.trap(pc, c, 0, True)
            return s.cmp_post(ev)
        ins = s.image(pc)
        k = ins['k']
        r1, r2 = reads(ins)
        a = s.reg[r1] if r1 else 0
        b = s.reg[r2] if r2 else 0
        exc = None; nxt = (pc + 4) & M32; rdval = None; taken = None
        if s.ierr(pc):
            exc = (1, pc)
        elif k == 'illegal':
            exc = (2, H(9, pc))
        elif k == 'ecall':
            exc = (11, 0)
        elif k == 'ebreak':
            exc = (3, pc)
        elif k == 'alu':
            rdval = f_alu(ins, a, b)
        elif k in ('mul', 'div'):
            rdval = f_md(ins, a, b)
        elif k in ('branch', 'jal', 'jalr'):
            if k == 'branch':
                taken = f_taken(ins, a, b); tgt = (pc + ins['off']) & M32
            elif k == 'jal':
                taken = True; tgt = (pc + ins['off']) & M32
            else:
                taken = True; tgt = f_jalr_tgt(ins, pc, a) & ~1
            if taken and (tgt & 2):
                exc = (0, tgt)
            else:
                if taken:
                    nxt = tgt
                if k != 'branch':
                    rdval = (pc + 4) & M32
        elif k in ('load', 'store'):
            addr = f_addr(ins, a); size = ins.get('size', 0)
            if misal(size, addr):
                exc = (4 if k == 'load' else 6, addr)
            else:
                s.acc.append((pc, addr, k == 'store', size, b if k == 'store' else 0))
                wa = addr >> 2
                if s.derr(addr):
                    exc = (5 if k == 'load' else 7, addr)
                elif k == 'store':
                    s.mem[wa] = b
                else:
                    rdval = f_load(s.mem.get(wa, mem_init(wa)), size, addr)
        elif k == 'csr':
            name = ins['csr']
            old = ev['csr'][1] if (name == 'mip' and ev['kind'] == 'ret' and 'csr' in ev) else csr.read(name)
            operand = a if ins.get('src', 'reg') == 'reg' else ins.get('uimm', 0)
            new = csr_new(ins, old, operand)
            rdval = old
        elif k == 'mret':
            nxt = csr.mepc
        elif k == 'fencei':
            pass
        else:
            return 'unknown kind ' + k
        # the pipeline must agree on trap or no trap
        if exc is not None:
            if ev['kind'] != 'exc':
                return 'reference traps (cause %d) at %#x, pipeline retired it' % (exc[0], pc)
            if ev['cause'] != exc[0]:
                return 'trap cause %d, reference %d at %#x' % (ev['cause'], exc[0], pc)
            if ev['tval'] != exc[1]:
                return 'mtval %#x, reference %#x at %#x' % (ev['tval'], exc[1], pc)
            s.trap(pc, exc[0], exc[1], False)
            return s.cmp_post(ev)
        if ev['kind'] != 'ret':
            return 'pipeline traps (cause %s) at %#x, reference executes %s' % (ev.get('cause'), pc, k)
        if ev['k'] != k:
            return 'kind mismatch'
        # operands the instruction used: first EX cycle (redirect, mul/div latch) and last EX cycle
        if r1 or r2:
            want = (a, b)
            for nm_ in ('ops_first', 'ops_last'):
                got = ev[nm_]
                if got is None or (r1 and got[0] != a) or (r2 and got[1] != b):
                    return '%s at %#x: %s = %r, reference %r' % (k, pc, nm_, got, want)
            if k in ('mul', 'div') and ev['md_ops'] != want:
                return '%s at %#x latched %r, reference %r' % (k, pc, ev['md_ops'], want)
        if k == 'branch' and ev['taken'] != taken:
            return 'branch direction differs at %#x' % pc
        if ins.get('rd', 0) == 0 or not writes_rd(ins):
            rdval = None
        if ev['rdval'] != rdval:
            return '%s at %#x wrote %r, reference %r' % (k, pc, ev['rdval'], rdval)
        if rdval is not None:
            s.reg[ins['rd']] = rdval
        if k == 'csr':
            if ev['csr'][1] != old:
                return 'csr %s read %#x, reference %#x' % (name, ev['csr'][1], old)
            if new is not None:
                csr.write(name, new)
        if k == 'mret':
            csr.mret()
        # decision state of an executed instruction must be the state its predecessor left (3.4)
        if ev['dec_snap'] != (ev['pre'][0], ev['pre'][2]):
            return '3.4: %s at %#x left decode under MIE/mie %r but commits under %r' % (
                k, pc, ev['dec_snap'], (ev['pre'][0], ev['pre'][2]))
        s.pc = nxt
        want_flush = nxt if k in ('mret', 'fencei') else None
        if ev['flush'] != want_flush:
            return 'restart address %r, reference %r' % (ev['flush'], want_flush)
        return s.cmp_post(ev)

    def cmp_post(s, ev):
        if ev['post'] != s.csr.snap():
            return 'CSR state after %s at %#x: pipeline %r, reference %r' % (ev['kind'], ev['pc'], ev['post'], s.csr.snap())
        if ev['kind'] in ('exc', 'irq') and ev['flush'] != s.pc:
            return 'handler address %r, reference %#x' % (ev['flush'], s.pc)
        return None


def check(sim, ref, bound=None):
    """Replays the commit log through the reference. Returns a list of problem strings (empty = pass)."""
    out = ['t=%d: %s' % p for p in sim.problems[:5]]
    last_t = 0
    for i, ev in enumerate(sim.log):
        w = ref.step(ev)
        if w:
            out.append('commit #%d t=%d: %s' % (i, ev['t'], w)); break
        if bound and ev['t'] - last_t > bound:
            out.append('no commit between t=%d and t=%d (bound %d)' % (last_t, ev['t'], bound))
        last_t = ev['t']
    else:
        if bound and sim.t - last_t > bound:
            out.append('no commit after t=%d until the end t=%d (bound %d)' % (last_t, sim.t, bound))
        # data accesses: exactly once, in program order, each belonging to a committed or faulting instruction
        got = [(pc, addr, we, size, wd) for (_, _, pc, addr, we, size, wd) in sim.dbus]
        n = len(ref.acc)
        if got[:n] != ref.acc:
            j = next((x for x in range(min(n, len(got))) if got[x] != ref.acc[x]), min(n, len(got)))
            out.append('data access #%d differs: bus %r, reference %r' % (
                j, got[j] if j < len(got) else None, ref.acc[j] if j < n else None))
        else:
            # requests beyond the committed ones are allowed only for instructions still in MEM or WB
            live = [x['uid'] for x in (sim.MEM, sim.WB) if x is not None]
            for e in sim.dbus[n:]:
                if e[1] not in live:
                    out.append('data request at t=%d (pc %#x) belongs to an instruction that never commits' % (e[0], e[2]))
    return out


def overfetch(sim):
    """For every redirect: words fetched sequentially beyond the redirecting instruction, in its own run."""
    by_run = {}
    for (t, addr, run, stale) in sim.fetch_x:
        by_run.setdefault(run, []).append(addr)
    res = []
    for r in sim.redirs:
        addrs = by_run.get(r['run'], [])
        beyond = [(x - r['pc']) // 4 for x in addrs if x > r['pc']]
        res.append((r['src'], max(beyond) if beyond else 0, r))
    return res
