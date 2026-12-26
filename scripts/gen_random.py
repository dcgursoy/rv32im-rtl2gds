#!/usr/bin/env python3
"""Constrained-random programs for lockstep simulation (docs/spec.md section 8.3).

  gen_random.py SEED OUT.S [--rv32e] [--m] [--timer] [--system] [--blocks N] [--no-traps]

The output is assembly text for sw/common/link.ld, or with --system for the TINY system and
sw/common/tiny_sys.ld. The same seed and options always give the
same program. Nothing is predicted here: every instruction is checked against Spike while the
program runs, so the generator only has to make programs that end and that stay inside their
own memory.

How that is guaranteed
  - The program is a list of blocks. Branches and jumps go forward, except for the back edge of
    a loop, whose counter no instruction of the body may write.
  - x5 always holds the address of the end of the current block. After an exception the handler
    continues there, so a trap can happen anywhere and the program still moves forward. After an
    interrupt it returns to where the program was, with every register as before.
  - Loads and stores use a register only while it is known to hold an address inside the data
    region ("pointer"), or one that was made to fault on purpose. What is known is dropped
    where control flow joins.

Registers
  x2, x3   pointers into the data region, never written
  x5, x6   resume address and trap count, never written, may be read
  others   free
The handlers keep every register but x6. They save what they need in low memory, which x0
reaches, so mscratch belongs to the program. In the TINY system low memory is flash; there the
handlers use the bytes in front of the data region, which x3 reaches.

CSR instructions come from the table of docs/spec.md section 3.2, less what the reconciliation
table of section 8.1 keeps out of lockstep. mtvec only ever points at one of three copies of the
handler. A program enables interrupts or not as it likes; the testbench raises them. With --timer
the program also uses the timer block and msip of rvp_full_top. MRET appears in the handlers and
in a sequence that sets mepc first, with interrupts off, since an interrupt would overwrite mepc.

With --system the program also reads constants and code from the flash, writes to it (an access
fault), and uses the GPIO registers. Its waiting times are longer, because an instruction takes
twenty clock cycles and more behind the serial memories.
"""
import argparse
import random

REGION = 4096                     # bytes of data; x2 points at its middle, x3 near its start
X2_OFF, X3_OFF = 2048, 64
UNMAPPED = (0x40000, 0x20000, 0xC0000, 0x80400, 0x00400)   # LUI values outside the RAM
# The same for the TINY system: no address decoder may ignore a bit. 0x00FFF is the end of the
# flash, where a load works and a store does not, 0x03000 is the GPIO block.
UNMAPPED_SYS = (0x40000, 0x20000, 0x80000, 0x04000, 0x08000, 0x01800, 0x03001, 0x02010, 0x81000, 0x00FFF, 0x03000)

VALUES = [0, 1, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000, 2, 0xFFFFFFFE, 0x55555555, 0xAAAAAAAA,
          0xFFFF, 0xFFFF0000, 0x8000, 0x80, 0xFF]
OPS_R = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
OPS_M = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
OPS_I = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
OPS_SH = ["slli", "srli", "srai"]
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
LOADS = {"lb": 1, "lbu": 1, "lh": 2, "lhu": 2, "lw": 4}
STORES = {"sb": 1, "sh": 2, "sw": 4}

# Category weights. Every seed scales each of them by its own random factor, so that some
# programs are full of memory accesses, others of branches, and so on.
# CSRs the programs read and write, and how a written value is made: "any", or a name handled in
# csr_operand(). Left out on purpose (section 8.1): misa writes, mcountinhibit, marchid, mimpid.
CSRS = {"mstatus": "any", "mie": "any", "mscratch": "any", "mepc": "any", "mtval": "any", "mip": "any",
        "mstatush": "any", "mcause": "cause", "mtvec": "vector", "minstret": "any", "minstreth": "any",
        "mcycle": "any", "mcycleh": "any", "mhpmcounter3": "any", "mhpmcounter30h": "any", "mhpmevent7": "any"}
CSRS_READ = ["misa", "mvendorid", "mhartid", "mconfigptr"]
CAUSES = [0, 1, 2, 3, 4, 5, 6, 7, 11, 0x80000003, 0x80000007, 0x8000000B]
CSR_ABSENT = [0x000, 0x001, 0x100, 0x180, 0x302, 0x303, 0x306, 0x30A, 0x312, 0x321, 0x322, 0x3A0, 0x3B0,
              0x7B0, 0x7C0, 0xB01, 0xB20, 0xB81, 0xBC0, 0xC00, 0xC01, 0xC02, 0xC80, 0xC82, 0xF10, 0xF16]

WEIGHTS = {"csr": 7, "irqen": 1.5, "mret": 1, "wfi": 0.7, "device": 1.5, "alu": 30, "alui": 20, "value": 6, "load": 16, "store": 13, "pointer": 5, "branch": 12,
           "jump": 4, "jalr": 3, "loop": 2, "fence": 1, "fencei": 1, "patch": 1, "trap": 1.5, "chase": 2, "muldiv": 9}
WEIGHTS_SYS = {"flash": 5, "gpio": 2, "patch": 0.3}          # these on top with --system


class Gen:
    def __init__(self, seed, rv32e, ext_m, timer, blocks, traps, system=False):
        self.r = random.Random(seed)
        self.nreg = 16 if rv32e else 32
        self.rv32e = rv32e
        self.ext_m = ext_m
        self.timer = timer
        self.system = system
        self.unmapped = UNMAPPED_SYS if system else UNMAPPED
        self.slower = 25 if system else 1   # clock cycles per instruction, roughly
        self.blocks = blocks
        self.lines = []
        self.data = []
        self.labels = 0
        self.free = [r for r in range(1, self.nreg) if r not in (2, 3, 5, 6)]
        self.locked = set()                 # registers that may not be written right now
        self.recent = []                    # latest destinations, newest first
        self.fixed_ptrs = {2: X2_OFF, 3: X3_OFF}
        self.ptrs = dict(self.fixed_ptrs)   # register -> offset in the data region
        self.pending = []                   # forward labels: [distance, label, known pointers]
        self.depth = 0
        self.weights = {k: w * self.r.choice([0.3, 1, 1, 3]) for k, w in WEIGHTS.items()
                        if (ext_m or k != "muldiv") and (timer or k != "device")}
        if not traps:
            self.weights["trap"] = 0
        self.hot = [self.r.randrange(0, REGION, 4) for _ in range(6)]     # words used often

    # --- Small helpers ---------------------------------------------------------------------------
    def emit(self, text):
        self.lines.append("  " + text)

    def label(self, prefix="L"):
        self.labels += 1
        return f"{prefix}{self.labels}"

    def wrote(self, rd):
        self.ptrs.pop(rd, None)
        if rd:
            self.recent = ([rd] + self.recent)[:3]

    def dest(self, x0=0.04):
        if self.r.random() < x0:
            return 0
        while True:
            # A small set of destinations makes dependences and overwrites frequent.
            pool = self.free if self.r.random() < 0.3 else self.free[:7]
            rd = self.r.choice(pool)
            if rd not in self.locked:
                return rd

    def src(self):
        x = self.r.random()
        if self.recent and x < 0.65:
            return self.r.choice(self.recent)
        if x < 0.70:
            return 0
        return self.r.randrange(self.nreg)

    def value(self):
        x = self.r.random()
        if x < 0.5:
            return self.r.choice(VALUES)
        if x < 0.7:
            return 1 << self.r.randrange(32)
        if x < 0.85:
            return self.r.randrange(-64, 64) & 0xFFFFFFFF
        return self.r.getrandbits(32)

    def imm12(self):
        return self.r.choice([0, 1, -1, 2047, -2048, 4, self.r.randrange(-2048, 2048), self.r.randrange(-32, 32)])

    # --- Pointers ----------------------------------------------------------------------------------
    def address(self, size, aligned=True):
        """A base register and offset for an access inside the data region."""
        base = self.r.choice(list(self.ptrs))
        if self.r.random() < 0.4:
            fresh = [r for r in self.recent if r in self.ptrs]
            base = fresh[0] if fresh else base
        for _ in range(20):
            target = self.r.choice(self.hot) if self.r.random() < 0.6 else self.r.randrange(0, REGION, 4)
            target += self.r.randrange(0, 4, size) if aligned else self.r.choice([1, 3] if size == 2 else [1, 2, 3])
            off = target - self.ptrs[base]
            if -2048 <= off <= 2047:
                return base, off
        target = self.ptrs[2] + (0 if aligned else 1)
        return 2, target - self.ptrs[2]

    def make_pointer(self):
        base = self.r.choice(list(self.ptrs))
        rd = self.dest(x0=0)
        for _ in range(20):
            off = self.r.randrange(0, REGION, 4) - self.ptrs[base]
            if -2048 <= off <= 2047:
                new = self.ptrs[base] + off
                self.emit(f"addi x{rd}, x{base}, {off}")
                self.wrote(rd)
                self.ptrs[rd] = new
                return rd
        return 2

    # --- Control flow ------------------------------------------------------------------------------
    def join(self, known):
        self.ptrs = {r: o for r, o in self.ptrs.items() if known.get(r) == o}
        self.ptrs.update(self.fixed_ptrs)

    def tick(self):
        """Counts down the forward labels and places the ones that are due."""
        for p in self.pending:
            p[0] -= 1
        for p in [p for p in self.pending if p[0] <= 0]:
            self.pending.remove(p)
            self.lines.append(f"{p[1]}:")
            self.join(p[2])

    def forward(self, longest=8):
        """A label a few instructions ahead."""
        if self.pending and self.r.random() < 0.2:
            p = self.r.choice(self.pending)
            p[2] = {r: o for r, o in p[2].items() if self.ptrs.get(r) == o}
            return p[1]
        lab = self.label()
        self.pending.append([self.r.choice([1, 1, 2, 2, 3, 4, self.r.randrange(1, longest + 1)]) + 1, lab, dict(self.ptrs)])
        return lab

    def flush_pending(self):
        while self.pending:
            self.tick()

    # --- Categories ----------------------------------------------------------------------------------
    def do_alu(self):
        rd, a, b = self.dest(), self.src(), self.src()
        self.emit(f"{self.r.choice(OPS_R)} x{rd}, x{a}, x{b}")
        self.wrote(rd)

    def do_muldiv(self):
        """One to three of them; often on a small, a special or the same value."""
        for _ in range(self.r.choice([1, 1, 1, 2, 3])):
            if self.r.random() < 0.3:
                self.do_value()
            rd, a, b = self.dest(), self.src(), self.src()
            self.emit(f"{self.r.choice(OPS_M)} x{rd}, x{a}, x{b}")
            self.wrote(rd)

    def do_alui(self):
        rd, x = self.dest(), self.r.random()
        if x < 0.6:
            self.emit(f"{self.r.choice(OPS_I)} x{rd}, x{self.src()}, {self.imm12()}")
        elif x < 0.85:
            self.emit(f"{self.r.choice(OPS_SH)} x{rd}, x{self.src()}, {self.r.choice([0, 1, 31, self.r.randrange(32)])}")
        else:
            self.emit(f"{self.r.choice(['lui', 'auipc'])} x{rd}, {self.r.getrandbits(20):#x}")
        self.wrote(rd)

    def do_value(self):
        rd = self.dest(x0=0)
        self.emit(f"li x{rd}, {self.value():#x}")
        self.wrote(rd)

    def do_load(self):
        op = self.r.choice(list(LOADS) + ["lw", "lw"])
        base, off = self.address(LOADS[op])
        rd = self.dest()
        self.emit(f"{op} x{rd}, {off}(x{base})")
        self.wrote(rd)

    def do_store(self):
        op = self.r.choice(list(STORES) + ["sw"])
        base, off = self.address(STORES[op])
        self.emit(f"{op} x{self.src()}, {off}(x{base})")

    def do_pointer(self):
        self.make_pointer()

    def do_chase(self):
        """A pointer that goes through memory: store it, load it back, use it."""
        p = self.make_pointer()
        base, off = self.address(4)
        if base == p:
            base, off = 2, 0
        self.emit(f"sw x{p}, {off}(x{base})")
        target = self.ptrs[p]
        if self.r.random() < 0.5:
            self.do_alu()
            if base not in self.ptrs:             # the filler overwrote the base register
                return
        rd = self.dest(x0=0)
        self.emit(f"lw x{rd}, {off}(x{base})")
        self.wrote(rd)
        self.ptrs[rd] = target
        if self.r.random() < 0.7:
            op = self.r.choice(["lw", "sw", "lbu", "sb"])
            r2 = self.dest() if op[0] == "l" else self.src()
            self.emit(f"{op} x{r2}, 0(x{rd})")
            if op[0] == "l":
                self.wrote(r2)

    def do_branch(self):
        a, b = self.src(), self.src()
        x = self.r.random()
        if x < 0.25:
            b = a
        elif x < 0.4:
            b = 0
        self.emit(f"{self.r.choice(BRANCHES)} x{a}, x{b}, {self.forward()}")

    def do_jump(self):
        rd = self.dest(x0=0.4)
        lab = self.forward(4)
        self.emit(f"jal x{rd}, {lab}")
        # Everything up to the label is skipped, so what it does to the pointers must not
        # count; the snapshot taken by forward() is what holds at the label.
        self.wrote(rd)
        for p in self.pending:
            if p[1] == lab:
                p[2].pop(rd, None)

    def do_jalr(self):
        rt = self.dest(x0=0)
        lab = self.label()
        k = self.r.choice([0, 0, 4, -4, 16, 1])
        self.emit(f"la x{rt}, {lab} - {k & ~1}")
        self.wrote(rt)
        self.locked.add(rt)
        if self.r.random() < 0.3:
            base, off = self.address(4)
            self.emit(f"sw x{rt}, {off}(x{base})")
            self.emit(f"lw x{rt}, {off}(x{base})")
        for _ in range(self.r.choice([0, 0, 1, 2, 3])):
            self.simple()
        self.locked.discard(rt)
        rd = self.dest(x0=0.4)
        self.emit(f"jalr x{rd}, {k}(x{rt})")
        self.wrote(rd)
        known = dict(self.ptrs)
        for _ in range(self.r.randrange(0, 4)):
            self.simple()
        self.lines.append(f"{lab}:")
        self.join(known)

    def simple(self):
        """One instruction that neither transfers control nor traps."""
        self.r.choice([self.do_alu, self.do_alui, self.do_load, self.do_store,
                       self.do_muldiv if self.ext_m else self.do_alu])()

    def do_loop(self):
        if self.depth:
            return self.do_alu()
        self.flush_pending()
        cnt = self.dest(x0=0)
        self.emit(f"li x{cnt}, {self.r.randrange(1, 7)}")
        self.wrote(cnt)
        self.locked.add(cnt)
        self.ptrs = dict(self.fixed_ptrs)
        head = self.label("loop")
        self.lines.append(f"{head}:")
        self.depth += 1
        self.body(self.r.randrange(2, 14))
        self.flush_pending()
        self.depth -= 1
        self.emit(f"addi x{cnt}, x{cnt}, -1")
        if self.r.random() < 0.3:
            self.simple()
        self.emit(f"bnez x{cnt}, {head}")
        self.locked.discard(cnt)

    def do_fence(self):
        self.emit(self.r.choice(["fence", "fence rw, w", "fence r, r", "fence.tso"]))

    def do_fencei(self):
        self.emit("fence.i")

    def csr_operand(self, kind):
        """A register with a value that may be written to a CSR of this kind."""
        if kind == "any":
            if self.r.random() < 0.6:
                return self.src()
            rs = self.dest(x0=0)
            self.emit(f"li x{rs}, {self.value():#x}")
        elif kind == "cause":
            rs = self.dest(x0=0)
            self.emit(f"li x{rs}, {self.r.choice(CAUSES):#x}")
        else:
            rs = self.dest(x0=0)
            self.emit(f"la x{rs}, handler{self.r.randrange(3)}")
        self.wrote(rs)
        return rs

    def do_csr(self):
        """One to three CSR instructions, often on the same register."""
        name = None
        for _ in range(self.r.choice([1, 1, 1, 2, 3])):
            if name is None or self.r.random() < 0.5:
                name = self.r.choice(list(CSRS) + CSRS_READ + ["mscratch", "mstatus", "mepc", "mip"])
            rd, x = self.dest(x0=0.15), self.r.random()
            kind = CSRS.get(name)
            if kind is None or x < 0.3:                              # read only
                self.emit(self.r.choice([f"csrr x{rd}, {name}", f"csrrc x{rd}, {name}, x0", f"csrrsi x{rd}, {name}, 0"]))
            elif kind == "any" and x < 0.5:
                self.emit(f"{self.r.choice(['csrrwi', 'csrrsi', 'csrrci'])} x{rd}, {name}, {self.r.randrange(32)}")
            else:
                rs = self.csr_operand(kind)
                op = self.r.choice(["csrrw", "csrrs", "csrrc"]) if kind == "any" else "csrrw"
                self.emit(f"{op} x{rd}, {name}, x{rs}")
            self.wrote(rd)

    def do_irqen(self):
        """Switches interrupts on or off, all or single ones."""
        x = self.r.random()
        if x < 0.4:
            self.emit(f"{self.r.choice(['csrsi', 'csrsi', 'csrci'])} mstatus, 8")
        else:
            rt = self.dest(x0=0)
            self.emit(f"li x{rt}, {self.r.choice([0x888, 0x888, 0x808, 0x880, 0x088, 0x800, 0x080, 0x008, 0]):#x}")
            self.wrote(rt)
            self.emit(f"{self.r.choice(['csrw', 'csrs', 'csrs', 'csrc'])} mie, x{rt}")

    def do_mret(self):
        """MRET to a label ahead. Interrupts are off until it executes; MPIE decides what then."""
        lab = self.label()
        rt = self.dest(x0=0)
        self.emit("csrci mstatus, 8")
        self.emit(f"li x{rt}, 0x80")
        self.emit(f"{self.r.choice(['csrs', 'csrs', 'csrc'])} mstatus, x{rt}")
        self.emit(f"la x{rt}, {lab}")
        self.emit(f"csrw mepc, x{rt}")
        self.wrote(rt)
        for _ in range(self.r.choice([0, 0, 0, 1, 2])):
            self.simple()
        self.emit("mret")
        known = dict(self.ptrs)
        for _ in range(self.r.randrange(0, 4)):
            self.simple()
        self.lines.append(f"{lab}:")
        self.join(known)

    def do_wfi(self):
        self.emit("wfi")

    def do_device(self):
        """The timer block: reads, a software interrupt, a compare value a little ahead of now."""
        rt, x = self.dest(x0=0), self.r.random()
        self.wrote(rt)
        self.locked.add(rt)
        ra = self.dest(x0=0)
        self.wrote(ra)
        self.locked.discard(rt)
        if x < 0.35:
            off = self.r.choice([0x0000, 0x4000, 0x4004, 0xBFF8, 0xBFFC])
            self.emit(f"li x{rt}, {0x02000000 + off:#x}")
            op = self.r.choice(["lw", "lw", "lhu", "lb"])
            self.emit(f"{op} x{ra}, {self.r.choice([0, 0, 2]) if op != 'lw' else 0}(x{rt})")
        elif x < 0.65:
            self.emit(f"li x{rt}, 0x02000000")
            self.emit(f"li x{ra}, {self.r.choice([1, 1, 0xFFFFFFFF, 0])}")
            self.emit(f"sw x{ra}, 0(x{rt})")
        else:
            self.emit(f"li x{rt}, 0x02004000")
            self.emit(f"sw x0, 4(x{rt})")
            self.emit(f"li x{ra}, 0x0200BFF8")
            self.emit(f"lw x{ra}, 0(x{ra})")
            self.emit(f"addi x{ra}, x{ra}, {min(self.r.randrange(0, 200) * self.slower, 2047)}")
            self.emit(f"sw x{ra}, 0(x{rt})")

    def do_flash(self):
        """Data reads of the flash: often some words in a row, which one open read serves."""
        rt = self.dest(x0=0)
        self.emit(f"la x{rt}, {self.r.choice(['rom', 'rom', '_start', 'block0'])}")
        self.wrote(rt)
        off = 4 * self.r.randrange(0, 60)
        for _ in range(self.r.choice([1, 1, 2, 3, 5])):
            self.locked.add(rt)
            rd = self.dest()
            self.locked.discard(rt)
            op = self.r.choice(["lw", "lw", "lw", "lhu", "lh", "lb", "lbu"])
            self.emit(f"{op} x{rd}, {off + self.r.randrange(0, 4, LOADS[op])}(x{rt})")
            self.wrote(rd)
            off += self.r.choice([4, 4, 4, 0, 8])
            if self.r.random() < 0.2:
                self.locked.add(rt)
                self.simple()
                self.locked.discard(rt)

    def do_gpio(self):
        """The output register is written and read back, the inputs are read."""
        rt = self.dest(x0=0)
        self.wrote(rt)
        self.emit(f"li x{rt}, 0x03000000")
        for _ in range(self.r.choice([1, 2, 2, 3])):
            self.locked.add(rt)
            x = self.r.random()
            if x < 0.5:
                op = self.r.choice(["sw", "sw", "sh", "sb"])
                self.emit(f"{op} x{self.src()}, {self.r.choice([0, 0, 0, 4, 2 if op != 'sw' else 0])}(x{rt})")
            else:
                op = self.r.choice(["lw", "lw", "lbu", "lh"])
                rd = self.dest()
                self.emit(f"{op} x{rd}, {self.r.choice([0, 4]) + (self.r.choice([0, 0, 2]) if op != 'lw' else 0)}(x{rt})")
                self.wrote(rd)
            self.locked.discard(rt)

    def do_patch(self):
        """Overwrites an instruction ahead and runs it after FENCE.I."""
        slot, src = self.label("slot"), self.label("patch")
        rd = self.dest(x0=0)
        a = self.r.randrange(1, self.nreg)
        self.data.append(f"{src}: {self.r.choice(OPS_R)} x{rd}, x{a}, x{rd}")
        ra = self.dest(x0=0)
        self.emit(f"la x{ra}, {src}")
        self.emit(f"lw x{ra}, 0(x{ra})")
        self.locked.add(ra)
        rb = self.dest(x0=0)
        self.emit(f"la x{rb}, {slot}")
        self.emit(f"sw x{ra}, 0(x{rb})")
        self.locked.discard(ra)
        self.wrote(ra)
        self.wrote(rb)
        self.emit("fence.i")
        for _ in range(self.r.choice([0, 0, 1, 2, 5])):
            self.simple()
        self.lines.append(f"{slot}:")
        self.emit(f"xori x{rd}, x{rd}, 0x2A5")
        self.wrote(rd)

    def do_trap(self):
        """An instruction that traps; control goes to the end of the block."""
        kind = self.r.choice(["illegal", "misload", "misstore", "badload", "badstore", "misjump", "badfetch",
                              "env", "badcsr"])
        if kind == "illegal":
            self.emit(f".word {self.illegal():#010x}")
        elif kind == "env":
            self.emit(self.r.choice(["ecall", "ebreak"]))
        elif kind == "badcsr":
            rd, a = self.r.randrange(16), self.r.randrange(16)
            f3 = self.r.choice([1, 2, 3, 5, 6, 7])
            if self.r.random() < 0.7:
                addr = self.r.choice(CSR_ABSENT)
            else:                                                    # a write to a read-only one
                addr, a = self.r.choice([0xF11, 0xF12, 0xF13, 0xF14, 0xF15]), max(a, 1)
            self.emit(f".word {(addr << 20) | (a << 15) | (f3 << 12) | (rd << 7) | 0x73:#010x}")
        elif kind in ("misload", "misstore"):
            op = self.r.choice(["lw", "lh", "lhu"] if kind == "misload" else ["sw", "sh"])
            base, off = self.address({**LOADS, **STORES}[op], aligned=False)
            self.emit(f"{op} x{self.dest() if kind == 'misload' else self.src()}, {off}(x{base})")
        elif kind in ("badload", "badstore"):
            rt = self.dest(x0=0)
            self.emit(f"lui x{rt}, {self.r.choice(self.unmapped):#x}")
            self.wrote(rt)
            for _ in range(self.r.choice([0, 0, 1, 2])):
                self.locked.add(rt)
                self.simple()
                self.locked.discard(rt)
            op = self.r.choice(list(LOADS if kind == "badload" else STORES))
            size = {**LOADS, **STORES}[op]
            reg = self.dest() if kind == "badload" else self.src()
            self.emit(f"{op} x{reg}, {self.r.randrange(0, 64, size)}(x{rt})")
        elif kind == "misjump":
            lab = self.forward(4)
            if self.r.random() < 0.5:
                self.emit(f"jal x{self.dest(x0=0.3)}, {lab} + 2")
            else:
                a = self.src()
                self.emit(f"{self.r.choice(['beq', 'bge', 'bgeu'])} x{a}, x{a}, {lab} + 2")
        else:
            rt = self.dest(x0=0)
            self.emit(f"lui x{rt}, {self.r.choice(self.unmapped):#x}")
            self.emit(f"jalr x{self.dest(x0=0.3)}, {self.r.randrange(0, 64, 4)}(x{rt})")
            self.wrote(rt)
        # What follows in the block is on the wrong path. It is still generated: the core
        # fetches it, and must not let it have any effect.
        self.ptrs = dict(self.fixed_ptrs)

    def illegal(self):
        r = self.r
        rd, a, b = r.randrange(16), r.randrange(16), r.randrange(16)
        forms = [
            0x00000000, 0xFFFFFFFF,
            (r.getrandbits(25) << 7) | r.choice([0x0B, 0x2B, 0x5B, 0x7B, 0x2F, 0x07, 0x27, 0x43, 0x53, 0x1B, 0x3B]),
            (r.getrandbits(30) << 2) | r.randrange(3),                              # compressed space
            (r.choice([0x02, 0x40, 0x7F, 0x10]) << 25) | (b << 20) | (a << 15) | (1 << 12) | (rd << 7) | 0x33,
            (r.choice([0x01, 0x08, 0x60]) << 25) | (b << 20) | (a << 15) | (1 << 12) | (rd << 7) | 0x13,
            (r.getrandbits(12) << 20) | (a << 15) | (r.choice([3, 6, 7]) << 12) | (rd << 7) | 0x03,
            (b << 20) | (a << 15) | (r.choice([3, 4, 5, 6, 7]) << 12) | (rd << 7) | 0x23,
            (b << 20) | (a << 15) | (r.choice([2, 3]) << 12) | 0x63,
            (a << 15) | (r.randrange(1, 8) << 12) | (rd << 7) | 0x67,
            (r.choice([2, 3, 4, 5, 6, 7]) << 12) | 0x0F,
            (r.getrandbits(12) << 20) | (a << 15) | (4 << 12) | (rd << 7) | 0x73,   # SYSTEM, funct3 4
            r.choice([0x00200073, 0x10200073, 0x7B200073, 0x12000073, 0x00008073, 0x00100073 | (r.randrange(1, 16) << 7),
                      0x30200073 | (r.randrange(1, 16) << 15), 0x10500073 | (r.randrange(1, 16) << 7)]),
        ]
        if not self.ext_m:
            forms.append((0x01 << 25) | (b << 20) | (a << 15) | (r.randrange(8) << 12) | (rd << 7) | 0x33)
        if self.rv32e:                                                              # upper registers
            hi = r.randrange(16, 32)
            forms += [(b << 20) | (a << 15) | (hi << 7) | 0x33, (b << 20) | (hi << 15) | (rd << 7) | 0x33,
                      (hi << 20) | (a << 15) | (rd << 7) | 0x33,
                      (0x01 << 25) | (b << 20) | (a << 15) | (hi << 7) | 0x33]
        return r.choice(forms)

    # --- Program ---------------------------------------------------------------------------------------
    def body(self, n):
        names = list(self.weights)
        weights = [self.weights[k] for k in names]
        for _ in range(n):
            kind = self.r.choices(names, weights)[0]
            getattr(self, "do_" + kind)()
            self.tick()

    def program(self):
        for b in range(self.blocks):
            self.lines.append(f"block{b}:")
            self.emit(f"la x5, block{b + 1}")
            self.ptrs = dict(self.fixed_ptrs)
            self.body(self.r.randrange(8, 50))
            self.flush_pending()
        self.lines.append(f"block{self.blocks}:")
        regs = [r for r in range(1, self.nreg) if r not in (2, 3, 5, 6)]
        init = "\n".join(f"  li x{r}, {self.value():#x}" for r in regs)
        words = "\n".join("  .word " + ", ".join(f"{self.value():#x}" for _ in range(8)) for _ in range(REGION // 32))
        body, data = "\n".join(self.lines), "\n".join(self.data)
        # The handler: exceptions continue at x5, interrupts return. Both leave with MRET, so MIE
        # comes back. The request is removed at its source; a timer interrupt sets the next one.
        gap = min(self.r.choice([400, 700, 1500]) * self.slower, 2047 * 8)
        save4, save7 = ("-128(x3)", "-124(x3)") if self.system else ("0x80(x0)", "0x84(x0)")
        add_gap = "\n".join([f"  addi x4, x4, {gap // 8}"] * 8) if self.system else f"  addi x4, x4, {gap}"
        # The external request goes away when the program writes to the testbench, or in the TINY
        # system when GPIO output 6 rises.
        ack_ext = """\
  li   x7, 0x03000000
  li   x4, 0x40
  sw   x4, 0(x7)
  sw   x0, 0(x7)""" if self.system else """\
  li   x7, 0x10000000
  li   x4, 0x800
  sw   x4, 8(x7)"""
        if self.timer:
            ack = f"""\
  andi x7, x4, 0x80
  beqz x7, 1f
  li   x7, 0x02004000
  sw   x7, 4(x7)
  li   x4, 0x0200BFF8
  lw   x4, 0(x4)
{add_gap}
  sw   x4, 0(x7)
  sw   x0, 4(x7)
  j    2f
1:li   x7, 0x02000000
  sw   x0, 0(x7)
{ack_ext}
2:"""
        else:
            ack = """\
  li   x7, 0x10000000
  sw   x4, 8(x7)"""
        handlers = "".join(f"""
  .balign 4
handler{i}:
  sw   x4, {save4}
  csrr x4, mcause
  bltz x4, 3f
  addi x6, x6, 1
  csrw mepc, x5
  lw   x4, {save4}
  mret
3:sw   x7, {save7}
  andi x4, x4, 31
  li   x7, 1
  sll  x4, x7, x4
{ack}
  lw   x7, {save7}
  lw   x4, {save4}
  mret
""" for i in range(3))
        enable = "  li   x4, 0x888\n  csrw mie, x4\n  csrsi mstatus, 8\n" if self.r.random() < 0.7 else ""
        rom = ""
        if self.system:
            rom = "\n  .section .rom, \"a\"\n  .balign 4\nrom:\n" + "\n".join(
                "  .word " + ", ".join(f"{self.value():#x}" for _ in range(8)) for _ in range(10)) + "\n"
        return f"""\
// Generated by scripts/gen_random.py. Do not edit.
  .section .vec0, "ax"
  la   x4, _start
  jr   x4

  .section .text.init, "ax"
  .globl _start
_start:
{init}
  la   x2, region + {X2_OFF}
  la   x3, region + {X3_OFF}
  li   x6, 0
  la   x5, block0
  la   x4, handler{self.r.randrange(3)}
  csrw mtvec, x4
{enable}{body}
  csrw mie, x0
  li   x1, 1
  la   x4, tohost
  sw   x1, 0(x4)
done:
  j    done
{handlers}{rom}
  .data
  .balign 4
  .globl tohost
tohost: .word 0
{data}
  .balign 64
{'  .space 64' if self.system else ''}
region:
{words}
"""


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("seed", type=int)
    ap.add_argument("out")
    ap.add_argument("--rv32e", action="store_true")
    ap.add_argument("--m", action="store_true")
    ap.add_argument("--timer", action="store_true")
    ap.add_argument("--system", action="store_true")
    ap.add_argument("--blocks", type=int, default=40)
    ap.add_argument("--no-traps", action="store_true")
    a = ap.parse_args()
    with open(a.out, "w") as f:
        f.write(Gen(a.seed, a.rv32e, a.m, a.timer, a.blocks, not a.no_traps, a.system).program())


if __name__ == "__main__":
    main()
