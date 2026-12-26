// Lockstep checker: compares every RVFI record of the core with one step of Spike
// (docs/spec.md section 8.1). Linked into the Verilator build and called through DPI from
// tb_top.sv.
//
// The reference is upstream Spike at the pinned commit, used as a library: one hart, machine
// mode only, no PMP, no triggers, WFI as a no-op. It has its own memory image, loaded from the
// same file as the testbench memory, with the same address map, so an access that gets an
// error response in the testbench faults in the reference without being told.
//
// Every difference is a failure. The values that the reconciliation table of section 8.1 lets
// the reference take over from the core are taken over in ls_record, one place each, and
// counted: reads of mip, mcycle and mtime.

#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "riscv/cfg.h"
#include "riscv/devices.h"
#include "riscv/disasm.h"
#include "riscv/encoding.h"
#include "riscv/mmu.h"
#include "riscv/processor.h"
#include "riscv/simif.h"

#include "svdpi.h"

namespace {

const uint32_t BANK_BYTES = 1u << 22;
const uint32_t TIMER_BASE = 0x02000000u;

// What surrounds the core: the testbench's memory only, the same with the timer block of
// rvp_full_top, or the address map of the TINY system (tb/tb_tiny_sys.sv).
enum system_t { SYS_CORE = 0, SYS_FULL = 1, SYS_TINY = 2 };
const uint32_t FLASH_BYTES = 1u << 24, TINY_RAM_BYTES = 1u << 23;
const uint32_t GPIO_OUT = 0x03000000u, GPIO_IN = 0x03000004u;

// The write-only words of the testbench: the console and the interrupt stimulus
inline bool is_tbdev(uint32_t a) {
  a &= ~3u;
  return a == 0x10000000u || a == 0x10000004u || a == 0x10000008u || a == 0x10000010u || a == 0x10000014u;
}

inline uint32_t lo(reg_t v) { return (uint32_t)v; }   // Spike keeps RV32 values sign-extended

struct access_t { bool store; uint32_t addr; size_t len; uint32_t data; };

class sim_t_ : public simif_t {
 public:
  cfg_t cfg;
  std::map<size_t, processor_t*> harts;
  std::vector<uint8_t> ram;          // both banks, low bank first
  std::vector<access_t> accesses;    // data accesses of the current step
  // The timer block of rvp_full_top. msip and mtimecmp are modelled; mtime counts cycles, which
  // the reference does not have, so a read of it returns what the core read.
  system_t system = SYS_CORE;
  uint32_t msip = 0, mtimecmp[2] = {0xffffffffu, 0xffffffffu};
  uint32_t dut_word = 0;             // the word the core's load returned
  uint64_t copied_mtime = 0;
  // The GPIO registers of the TINY system. A read of the inputs returns what the core read.
  uint32_t gpio_out = 0;

  // The register at a timer offset; null for an offset without one (error response).
  uint32_t* timer_reg(uint32_t addr, bool* is_time) {
    *is_time = false;
    if (system == SYS_CORE || (addr >> 16) != (TIMER_BASE >> 16)) return nullptr;
    switch (addr & 0xfffcu) {
      case 0x0000: return &msip;
      case 0x4000: return &mtimecmp[0];
      case 0x4004: return &mtimecmp[1];
      case 0xbff8: case 0xbffc: *is_time = true; return &dut_word;
      default: return nullptr;
    }
  }

  void set_system(system_t s) {
    system = s;
    if (s == SYS_TINY) {
      ram.assign((size_t)FLASH_BYTES + TINY_RAM_BYTES, 0);
      memset(ram.data(), 0xff, FLASH_BYTES);           // erased
    } else {
      ram.assign(2 * (size_t)BANK_BYTES, 0);
    }
  }

  // The testbench memory map: address bits 30:22 are zero in RAM, bit 31 selects the bank.
  // TINY: the flash from 0, the RAM behind it.
  uint8_t* ram_at(reg_t paddr) {
    uint32_t a = lo(paddr);
    if (system == SYS_TINY) return a < ram.size() ? &ram[a] : nullptr;
    if (a & 0x7fc00000u) return nullptr;
    return &ram[(a >> 31) * (size_t)BANK_BYTES + (a & (BANK_BYTES - 1))];
  }

  // Instructions come from anywhere in the test RAM, but only from the flash of the TINY system.
  bool fetchable(uint32_t a) const { return system != SYS_TINY || a < FLASH_BYTES; }

  bool is_gpio(uint32_t a) const { return system == SYS_TINY && (a & ~7u) == GPIO_OUT; }

  // No direct memory: every access goes through the functions below and is seen.
  char* addr_to_mem(reg_t) override { return nullptr; }

  bool mmio_fetch(reg_t paddr, size_t len, uint8_t* bytes) override {
    uint8_t* p = ram_at(paddr);
    if (!p || !fetchable(lo(paddr))) return false;
    memcpy(bytes, p, len);
    return true;
  }
  bool mmio_load(reg_t paddr, size_t len, uint8_t* bytes) override {
    uint8_t* p = ram_at(paddr);
    bool is_time;
    if (uint32_t* t = timer_reg(lo(paddr), &is_time)) {
      p = (uint8_t*)t + (paddr & 3);
      if (is_time) copied_mtime++;
    }
    uint32_t gpio = (lo(paddr) & 4) ? dut_word & 0xffu : gpio_out;
    if (is_gpio(lo(paddr))) p = (uint8_t*)&gpio + (paddr & 3);
    if (!p) return false;
    memcpy(bytes, p, len);
    uint32_t v = 0; memcpy(&v, bytes, len);
    accesses.push_back({false, lo(paddr), len, v});
    return true;
  }
  bool mmio_store(reg_t paddr, size_t len, const uint8_t* bytes) override {
    uint8_t* p = ram_at(paddr);
    bool is_time;
    uint32_t* t = timer_reg(lo(paddr), &is_time);
    if (system == SYS_TINY) {
      if (is_gpio(lo(paddr))) {
        if (lo(paddr) == GPIO_OUT) gpio_out = bytes[0];
      } else if (!t && (!p || lo(paddr) < FLASH_BYTES)) {
        return false;                                  // nothing there, or a write to the flash
      }
    } else if (!p && !t && !is_tbdev(lo(paddr))) {
      return false;
    }
    if (p) memcpy(p, bytes, len);
    if (t && !is_time) memcpy((uint8_t*)t + (paddr & 3), bytes, len);
    msip &= 1;
    uint32_t v = 0; memcpy(&v, bytes, len);
    accesses.push_back({true, lo(paddr), len, v});
    return true;
  }
  void proc_reset(unsigned) override {}
  const cfg_t& get_cfg() const override { return cfg; }
  const std::map<size_t, processor_t*>& get_harts() const override { return harts; }
  const char* get_symbol(uint64_t) override { return nullptr; }

  // $readmemh image: "@INDEX" lines and 32-bit words, index = {addr[31], addr[21:2]}, for the TINY
  // system addr[31:2].
  void load_hex(const char* file) {
    std::ifstream f(file);
    if (!f) { fprintf(stderr, "lockstep: cannot read %s\n", file); exit(1); }
    std::string tok;
    size_t idx = 0;
    while (f >> tok) {
      if (tok[0] == '@') { idx = strtoul(tok.c_str() + 1, nullptr, 16); continue; }
      uint32_t w = (uint32_t)strtoul(tok.c_str(), nullptr, 16);
      if (idx * 4 + 4 <= ram.size()) memcpy(&ram[idx * 4], &w, 4);
      idx++;
    }
  }
};

struct model_t {
  std::string isa;                   // cfg_t and the processor keep pointers into it
  sim_t_ sim;
  std::unique_ptr<processor_t> p;
  FILE* logf = nullptr;
  uint64_t records = 0, traps = 0, loads = 0, stores = 0, interrupts = 0;
  uint64_t copied_mip = 0, copied_mcycle = 0;
  uint32_t csr_old[13], csr_new[13];  // the CSR groups of the current record (tb_top.sv, send_csrs)
};

std::unique_ptr<model_t> m;

typedef std::vector<std::string> diffs_t;

void diff(diffs_t& d, const char* what, uint32_t dut, uint32_t ref) {
  if (dut == ref) return;
  char b[128];
  snprintf(b, sizeof b, "  %-14s dut %08x  reference %08x", what, dut, ref);
  d.push_back(b);
}

const struct { const char* name; int number; } CSRS[] = {
  {"mstatus", CSR_MSTATUS}, {"misa", CSR_MISA}, {"mie", CSR_MIE}, {"mtvec", CSR_MTVEC},
  {"mscratch", CSR_MSCRATCH}, {"mepc", CSR_MEPC}, {"mcause", CSR_MCAUSE}, {"mtval", CSR_MTVAL}};

// The CSR groups that both sides define alike, with the reference's current values.
void compare_csrs(diffs_t& d, const uint32_t* dut, const char* when) {
  for (int i = 0; i < 8; i++) {
    char what[32];
    snprintf(what, sizeof what, "%s %s", CSRS[i].name, when);
    diff(d, what, dut[i], lo(m->p->get_state()->csrmap.at(CSRS[i].number)->read()));
  }
}

// Instructions the reference has counted as retired. Its mcycle counts them as well, so an
// instruction that writes one of the two counters is still seen in the other.
bool retired_since(uint64_t instret, uint64_t cycles) {
  state_t* s = m->p->get_state();
  return s->minstret->read() != instret || s->mcycle->read() != cycles;
}

int report(const diffs_t& d, const char* head) {
  if (d.empty()) return 0;
  printf("LOCKSTEP MISMATCH at %s\n", head);
  for (auto& x : d) printf("%s\n", x.c_str());
  return 1;
}

uint32_t lane_mask(uint32_t strb) {
  uint32_t v = 0;
  for (int i = 0; i < 4; i++) if (strb & (1u << i)) v |= 0xffu << (8 * i);
  return v;
}

}  // namespace

extern "C" void ls_init(const char* hexfile, const char* isa, int reset_pc, int system) {
  m.reset(new model_t);
  m->isa = isa;
  cfg_t& c = m->sim.cfg;
  c.isa = m->isa.c_str();
  c.priv = "m";
  c.pmpregions = 0;
  c.trigger_count = 0;
  c.wfi_as_nop = true;
  c.hartids = {0};
  m->sim.set_system((system_t)system);
  m->sim.load_hex(hexfile);
  // Spike writes a line per instruction to this file while commit logging is on, and logging
  // is what records register writes.
  m->logf = fopen("/dev/null", "w");
  m->p.reset(new processor_t(m->isa.c_str(), "m", &c, &m->sim, 0, false, m->logf, std::cerr));
  m->sim.harts[0] = m->p.get();
  m->p->enable_log_commits();
  m->p->get_state()->pc = (reg_t)(sreg_t)(int32_t)reset_pc;
}

extern "C" void ls_set_reg(int idx, int value) {
  m->p->get_state()->XPR.write(idx, (reg_t)(sreg_t)(int32_t)value);
}

extern "C" void ls_csrs(int idx, int old_val, int new_val) {
  m->csr_old[idx] = (uint32_t)old_val;
  m->csr_new[idx] = (uint32_t)new_val;
}

// The core took an interrupt. The reference gets the mip value on which the core decided, and
// has to make the same decision: trap at the same PC with the same cause, and retire nothing.
extern "C" int ls_interrupt(int cyc, int cause, int mip) {
  processor_t& p = *m->p;
  state_t* s = p.get_state();
  diffs_t d;
  compare_csrs(d, m->csr_old, "before");
  const uint64_t instret = s->minstret->read(), cycles = s->mcycle->read();
  s->mip->backdoor_write_with_mask((reg_t)(uint32_t)-1, (reg_t)(uint32_t)mip);
  p.step(1);
  s->mip->backdoor_write_with_mask((reg_t)(uint32_t)-1, 0);
  if (retired_since(instret, cycles)) d.push_back("  the reference did not take the interrupt");
  diff(d, "mcause", 0x80000000u | (uint32_t)cause, lo(s->mcause->read()));
  diff(d, "handler pc", m->csr_old[3], lo(s->pc));
  compare_csrs(d, m->csr_new, "after");
  m->interrupts++;
  char head[128];
  snprintf(head, sizeof head, "cycle %d, interrupt, cause %d, mip %08x", cyc, cause, mip);
  return report(d, head);
}

extern "C" int ls_record(int cyc, long long order, int insn, svBit trap, svBit intr, int pc, int next_pc,
                         int rs1, int rs1_val, int rs2, int rs2_val, int rd, int rd_val, int maddr,
                         int rmask, int wmask, int rdata, int wdata, svBit fault, int frmask, int fwmask) {
  processor_t& p = *m->p;
  state_t* s = p.get_state();
  diffs_t d;

  // Before the step: PC, the instruction word, the operands the instruction reads, the CSRs.
  const uint32_t ref_pc = lo(s->pc);
  uint32_t ref_insn = 0;
  const uint8_t* ip = (ref_pc & 3) || !m->sim.fetchable(ref_pc) ? nullptr : m->sim.ram_at(ref_pc);
  if (ip) memcpy(&ref_insn, ip, 4);
  diff(d, "pc", pc, ref_pc);
  diff(d, "instruction", insn, ref_insn);
  if (rs1) diff(d, "rs1 value", rs1_val, lo(s->XPR[rs1]));
  if (rs2) diff(d, "rs2 value", rs2_val, lo(s->XPR[rs2]));
  compare_csrs(d, m->csr_old, "before");
  diff(d, "minstret", m->csr_old[11], (uint32_t)s->minstret->read());
  diff(d, "minstreth", m->csr_old[12], (uint32_t)(s->minstret->read() >> 32));

  // A CSR instruction on mcycle starts from the core's cycle count. bump(0) ends the write, so
  // that the instruction may write the counter itself.
  const bool is_csr = (insn & 0x7f) == 0x73 && ((insn >> 12) & 3) != 0;
  const uint32_t csr = (uint32_t)insn >> 20;
  const bool on_mcycle = is_csr && (csr == CSR_MCYCLE || csr == CSR_MCYCLEH);
  if (on_mcycle) {
    s->mcycle->write(((uint64_t)m->csr_old[10] << 32) | m->csr_old[9]);
    s->mcycle->bump(0);
    m->copied_mcycle++;
  }

  const uint64_t instret = s->minstret->read(), cycles = s->mcycle->read();
  m->sim.accesses.clear();
  m->sim.dut_word = (uint32_t)rdata;
  s->log_reg_write.clear();
  p.step(1);
  const bool ref_trap = !retired_since(instret, cycles);

  diff(d, "trap", trap, ref_trap);
  diff(d, "next pc", next_pc, lo(s->pc));

  // Destination register. Spike logs writes to x0; they do not count.
  uint32_t ref_rd = 0, ref_rd_val = 0;
  for (auto& kv : s->log_reg_write) {
    if ((kv.first & 0xf) == 0 && (kv.first >> 4) != 0) {
      ref_rd = (uint32_t)(kv.first >> 4);
      ref_rd_val = lo(kv.second.v[0]);
    }
  }
  // A read of mip returns the interrupt inputs, which the reference does not see. It takes the
  // value from the core's CSR group, so the register still has to agree with the group.
  if (is_csr && csr == CSR_MIP && !ref_trap && ref_rd) {
    ref_rd_val = m->csr_old[8];
    s->XPR.write(ref_rd, (reg_t)(sreg_t)(int32_t)ref_rd_val);
    m->copied_mip++;
  }
  diff(d, "rd", rd, ref_rd);
  diff(d, "rd value", rd_val, ref_rd_val);

  compare_csrs(d, m->csr_new, "after");
  if (on_mcycle && !ref_trap && (m->csr_new[9] != m->csr_old[9] || m->csr_new[10] != m->csr_old[10])) {
    diff(d, "mcycle after", m->csr_new[9], (uint32_t)s->mcycle->read());
    diff(d, "mcycleh after", m->csr_new[10], (uint32_t)(s->mcycle->read() >> 32));
  }

  // Memory. A record with a fault reports the lanes it asked for; the reference then made no
  // successful access.
  if (m->sim.accesses.size() > 1) d.push_back("  reference made more than one data access");
  uint32_t ref_rmask = 0, ref_wmask = 0;
  if (!m->sim.accesses.empty()) {
    const access_t& a = m->sim.accesses[0];
    const uint32_t strb = ((1u << a.len) - 1) << (a.addr & 3);
    const uint32_t data = a.data << (8 * (a.addr & 3));
    diff(d, "memory address", maddr, a.addr & ~3u);
    if (a.store) { ref_wmask = strb; diff(d, "store data", wdata & lane_mask(strb), data); }
    else         { ref_rmask = strb; diff(d, "load data",  rdata & lane_mask(strb), data); }
  }
  diff(d, "load lanes", rmask, ref_rmask);
  diff(d, "store lanes", wmask, ref_wmask);
  if (fault && !ref_trap) d.push_back("  the core reports a bus fault, the reference none");
  if (!trap && (fault || frmask || fwmask)) d.push_back("  fault reported without a trap");

  m->records++;
  if (ref_trap) m->traps++;
  if (ref_rmask) m->loads++;
  if (ref_wmask) m->stores++;

  if (d.empty()) return 0;
  char head[256];
  snprintf(head, sizeof head, "cycle %d, record %lld, pc %08x, insn %08x  %s%s", cyc, order, pc, insn,
           p.get_disassembler()->disassemble(insn_t((insn_bits_t)(uint32_t)insn)).c_str(), intr ? "  (first after a trap)" : "");
  return report(d, head);
}

extern "C" void ls_finish() {
  printf("LOCKSTEP records=%llu traps=%llu interrupts=%llu loads=%llu stores=%llu "
         "copied_mip=%llu copied_mcycle=%llu copied_mtime=%llu\n",
         (unsigned long long)m->records, (unsigned long long)m->traps, (unsigned long long)m->interrupts,
         (unsigned long long)m->loads, (unsigned long long)m->stores, (unsigned long long)m->copied_mip,
         (unsigned long long)m->copied_mcycle, (unsigned long long)m->sim.copied_mtime);
}
