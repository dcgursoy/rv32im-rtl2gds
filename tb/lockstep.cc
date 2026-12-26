// Lockstep checker: compares every RVFI record of the core with one step of Spike
// (docs/spec.md section 8.1). Linked into the Verilator build and called through DPI from
// tb_top.sv.
//
// The reference is upstream Spike at the pinned commit, used as a library: one hart, machine
// mode only, no PMP, no triggers, WFI as a no-op. It has its own memory image, loaded from the
// same file as the testbench memory, with the same address map, so an access that gets an
// error response in the testbench faults in the reference without being told.
//
// Every difference is a failure. Differences that the reconciliation table of section 8.1
// allows are handled where they arise and counted (none exists before the CSRs do).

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
const uint32_t CONSOLE    = 0x10000000u;

inline uint32_t lo(reg_t v) { return (uint32_t)v; }   // Spike keeps RV32 values sign-extended

struct access_t { bool store; uint32_t addr; size_t len; uint32_t data; };

class sim_t_ : public simif_t {
 public:
  cfg_t cfg;
  std::map<size_t, processor_t*> harts;
  std::vector<uint8_t> ram;          // both banks, low bank first
  std::vector<access_t> accesses;    // data accesses of the current step
  bool console_echo = false;

  sim_t_() : ram(2 * (size_t)BANK_BYTES, 0) {}

  // The testbench memory map: address bits 30:22 are zero in RAM, bit 31 selects the bank.
  uint8_t* ram_at(reg_t paddr) {
    uint32_t a = lo(paddr);
    if (a & 0x7fc00000u) return nullptr;
    return &ram[(a >> 31) * (size_t)BANK_BYTES + (a & (BANK_BYTES - 1))];
  }

  // No direct memory: every access goes through the functions below and is seen.
  char* addr_to_mem(reg_t) override { return nullptr; }

  bool mmio_fetch(reg_t paddr, size_t len, uint8_t* bytes) override {
    uint8_t* p = ram_at(paddr);
    if (!p) return false;
    memcpy(bytes, p, len);
    return true;
  }
  bool mmio_load(reg_t paddr, size_t len, uint8_t* bytes) override {
    uint8_t* p = ram_at(paddr);
    if (!p) return false;
    memcpy(bytes, p, len);
    uint32_t v = 0; memcpy(&v, bytes, len);
    accesses.push_back({false, lo(paddr), len, v});
    return true;
  }
  bool mmio_store(reg_t paddr, size_t len, const uint8_t* bytes) override {
    uint8_t* p = ram_at(paddr);
    if (!p && (lo(paddr) & ~3u) != CONSOLE) return false;
    if (p) memcpy(p, bytes, len);
    uint32_t v = 0; memcpy(&v, bytes, len);
    accesses.push_back({true, lo(paddr), len, v});
    return true;
  }
  void proc_reset(unsigned) override {}
  const cfg_t& get_cfg() const override { return cfg; }
  const std::map<size_t, processor_t*>& get_harts() const override { return harts; }
  const char* get_symbol(uint64_t) override { return nullptr; }

  // $readmemh image: "@INDEX" lines and 32-bit words, index = {addr[31], addr[21:2]}.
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
  uint64_t records = 0, traps = 0, loads = 0, stores = 0, copied = 0;
};

std::unique_ptr<model_t> m;

uint32_t lane_mask(uint32_t strb) {
  uint32_t v = 0;
  for (int i = 0; i < 4; i++) if (strb & (1u << i)) v |= 0xffu << (8 * i);
  return v;
}

}  // namespace

extern "C" void ls_init(const char* hexfile, const char* isa, int reset_pc) {
  m.reset(new model_t);
  m->isa = isa;
  cfg_t& c = m->sim.cfg;
  c.isa = m->isa.c_str();
  c.priv = "m";
  c.pmpregions = 0;
  c.trigger_count = 0;
  c.wfi_as_nop = true;
  c.hartids = {0};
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

extern "C" int ls_record(int cyc, long long order, int insn, svBit trap, svBit intr, int pc, int next_pc,
                         int rs1, int rs1_val, int rs2, int rs2_val, int rd, int rd_val, int maddr,
                         int rmask, int wmask, int rdata, int wdata, svBit fault, int frmask, int fwmask) {
  processor_t& p = *m->p;
  state_t* s = p.get_state();
  std::vector<std::string> diffs;
  auto diff = [&](const char* what, uint32_t dut, uint32_t ref) {
    if (dut == ref) return;
    char b[128];
    snprintf(b, sizeof b, "  %-14s dut %08x  reference %08x", what, dut, ref);
    diffs.push_back(b);
  };

  // Before the step: PC, the instruction word, and the operands the instruction reads.
  const uint32_t ref_pc = lo(s->pc);
  uint32_t ref_insn = 0;
  const uint8_t* ip = (ref_pc & 3) ? nullptr : m->sim.ram_at(ref_pc);
  if (ip) memcpy(&ref_insn, ip, 4);
  diff("pc", pc, ref_pc);
  diff("instruction", insn, ref_insn);
  if (rs1) diff("rs1 value", rs1_val, lo(s->XPR[rs1]));
  if (rs2) diff("rs2 value", rs2_val, lo(s->XPR[rs2]));

  const uint64_t before = s->minstret->read();
  m->sim.accesses.clear();
  s->log_reg_write.clear();
  p.step(1);
  const bool ref_trap = (s->minstret->read() == before);

  diff("trap", trap, ref_trap);
  diff("next pc", next_pc, lo(s->pc));

  // Destination register. Spike logs writes to x0; they do not count.
  uint32_t ref_rd = 0, ref_rd_val = 0;
  for (auto& kv : s->log_reg_write) {
    if ((kv.first & 0xf) == 0 && (kv.first >> 4) != 0) {
      ref_rd = (uint32_t)(kv.first >> 4);
      ref_rd_val = lo(kv.second.v[0]);
    }
  }
  diff("rd", rd, ref_rd);
  diff("rd value", rd_val, ref_rd_val);

  // Memory. A record with a fault reports the lanes it asked for; the reference then made no
  // successful access.
  if (m->sim.accesses.size() > 1) diffs.push_back("  reference made more than one data access");
  uint32_t ref_rmask = 0, ref_wmask = 0;
  if (!m->sim.accesses.empty()) {
    const access_t& a = m->sim.accesses[0];
    const uint32_t strb = ((1u << a.len) - 1) << (a.addr & 3);
    const uint32_t data = a.data << (8 * (a.addr & 3));
    diff("memory address", maddr, a.addr & ~3u);
    if (a.store) { ref_wmask = strb; diff("store data", wdata & lane_mask(strb), data); }
    else         { ref_rmask = strb; diff("load data",  rdata & lane_mask(strb), data); }
  }
  diff("load lanes", rmask, ref_rmask);
  diff("store lanes", wmask, ref_wmask);
  if (fault && !ref_trap) diffs.push_back("  the core reports a bus fault, the reference none");
  if (!trap && (fault || frmask || fwmask)) diffs.push_back("  fault reported without a trap");

  m->records++;
  if (ref_trap) m->traps++;
  if (ref_rmask) m->loads++;
  if (ref_wmask) m->stores++;

  if (diffs.empty()) return 0;
  printf("LOCKSTEP MISMATCH at cycle %d, record %lld, pc %08x, insn %08x  %s%s\n", cyc, order, pc, insn,
         p.get_disassembler()->disassemble(insn_t((insn_bits_t)(uint32_t)insn)).c_str(), intr ? "  (first after a trap)" : "");
  for (auto& d : diffs) printf("%s\n", d.c_str());
  return 1;
}

extern "C" void ls_finish() {
  printf("LOCKSTEP records=%llu traps=%llu loads=%llu stores=%llu copied=%llu\n",
         (unsigned long long)m->records, (unsigned long long)m->traps, (unsigned long long)m->loads,
         (unsigned long long)m->stores, (unsigned long long)m->copied);
}
