// Tool self-test for docs/spec.md section 8.1. Shows that upstream Spike, linked as a library,
// can be stepped one instruction at a time from our own harness with every memory access
// visible, and that a synchronous trap, a bus error injected by the harness and an interrupt
// injected through mip each take exactly one step in which nothing retires. Those are the
// primitives the lockstep checker is built on. It also prints the reference-model differences
// listed in the spec's reconciliation table. Not part of the testbench.
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <iostream>
#include <map>
#include <vector>

#include "riscv/cfg.h"
#include "riscv/devices.h"
#include "riscv/encoding.h"
#include "riscv/mmu.h"
#include "riscv/processor.h"
#include "riscv/simif.h"

static const reg_t RAM_BASE = 0x80000000u;
static const reg_t RAM_SIZE = 0x10000u;

struct access_t { bool store; reg_t addr; size_t len; uint64_t data; };

class harness_t : public simif_t {
 public:
  cfg_t cfg;
  std::map<size_t, processor_t*> harts;
  std::vector<uint8_t> ram;
  std::vector<access_t> accesses;   // every access of the current step
  bool fail_next_data_access = false;

  harness_t() : ram(RAM_SIZE, 0) {}

  // Returning NULL sends every access through mmio_load/mmio_store, so the harness sees them.
  char* addr_to_mem(reg_t) override { return nullptr; }

  bool in_ram(reg_t a, size_t len) const { return a >= RAM_BASE && a + len <= RAM_BASE + RAM_SIZE; }

  bool mmio_fetch(reg_t paddr, size_t len, uint8_t* bytes) override {
    if (!in_ram(paddr, len)) return false;
    memcpy(bytes, &ram[paddr - RAM_BASE], len);
    return true;
  }
  bool mmio_load(reg_t paddr, size_t len, uint8_t* bytes) override {
    if (!in_ram(paddr, len) || fail_next_data_access) { fail_next_data_access = false; return false; }
    memcpy(bytes, &ram[paddr - RAM_BASE], len);
    uint64_t v = 0; memcpy(&v, bytes, len);
    accesses.push_back({false, paddr, len, v});
    return true;
  }
  bool mmio_store(reg_t paddr, size_t len, const uint8_t* bytes) override {
    if (!in_ram(paddr, len) || fail_next_data_access) { fail_next_data_access = false; return false; }
    memcpy(&ram[paddr - RAM_BASE], bytes, len);
    uint64_t v = 0; memcpy(&v, bytes, len);
    accesses.push_back({true, paddr, len, v});
    return true;
  }
  void proc_reset(unsigned) override {}
  const cfg_t& get_cfg() const override { return cfg; }
  const std::map<size_t, processor_t*>& get_harts() const override { return harts; }
  const char* get_symbol(uint64_t) override { return nullptr; }

  void put_word(reg_t addr, uint32_t w) { memcpy(&ram[addr - RAM_BASE], &w, 4); }
};

// Spike holds RV32 values sign-extended in a 64-bit reg_t; compare the low 32 bits.
static inline uint32_t lo(reg_t v) { return (uint32_t)v; }

static int errors = 0;
#define CHECK(cond, ...) do { if (!(cond)) { errors++; printf("  CHECK FAILED: " __VA_ARGS__); printf("\n"); } } while (0)

struct step_result_t { reg_t pc_before, pc_after; uint64_t retired; };

static step_result_t step1(harness_t& h, processor_t& p, const char* what) {
  state_t* s = p.get_state();
  step_result_t r;
  r.pc_before = s->pc;
  uint64_t before = s->minstret->read();
  h.accesses.clear();
  s->log_reg_write.clear();
  p.step(1);
  r.pc_after = s->pc;
  r.retired = s->minstret->read() - before;
  printf("%-34s pc %08x -> %08x  retired %llu", what, (unsigned)r.pc_before, (unsigned)r.pc_after,
         (unsigned long long)r.retired);
  for (auto& kv : s->log_reg_write)
    if ((kv.first & 0xf) == 0) printf("  x%u=%08x", (unsigned)(kv.first >> 4), (unsigned)kv.second.v[0]);
  for (auto& a : h.accesses)
    printf("  %s[%08x,%zu]=%08x", a.store ? "W" : "R", (unsigned)a.addr, a.len, (unsigned)a.data);
  printf("\n");
  return r;
}

int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  const char* isa = argc > 1 ? argv[1] : "rv32im_zicsr_zifencei";
  harness_t h;
  h.cfg.isa = isa;
  h.cfg.priv = "m";
  h.cfg.pmpregions = 0;
  h.cfg.trigger_count = 0;
  h.cfg.wfi_as_nop = true;
  h.cfg.hartids = {0};

  // With commit logging on, Spike prints a line per instruction to this file; a null FILE*
  // crashes inside step().
  FILE* logf = fopen("spike_commit.log", "w");
  processor_t p(isa, "m", &h.cfg, &h, 0, false, logf, std::cerr);
  h.harts[0] = &p;
  p.enable_log_commits();
  state_t* s = p.get_state();

  const reg_t HANDLER = RAM_BASE + 0x100;
  // Program.
  reg_t a = RAM_BASE;
  h.put_word(a + 0x00, 0x00500093);  // addi x1, x0, 5
  h.put_word(a + 0x04, 0x00708113);  // addi x2, x1, 7
  h.put_word(a + 0x08, 0x800011b7);  // lui  x3, 0x80001
  h.put_word(a + 0x0c, 0x0021a023);  // sw   x2, 0(x3)
  h.put_word(a + 0x10, 0x0001a203);  // lw   x4, 0(x3)
  h.put_word(a + 0x14, 0x00000000);  // illegal
  h.put_word(a + 0x18, 0x0001a203);  // lw   x4, 0(x3)   (will be made to fault)
  h.put_word(a + 0x1c, 0x30046073);  // csrsi mstatus, 8 (MIE)
  h.put_word(a + 0x20, 0x08000293);  // addi x5, x0, 0x80
  h.put_word(a + 0x24, 0x3042a073);  // csrrs x0, mie, x5 (MTIE)
  h.put_word(a + 0x28, 0x00108093);  // addi x1, x1, 1   (interrupt will displace this one)
  h.put_word(a + 0x2c, 0x00108093);  // addi x1, x1, 1
  // Handler: read mcause and mepc, skip the instruction for exceptions, return.
  h.put_word(HANDLER + 0x00, 0x34202373);  // csrr x6, mcause
  h.put_word(HANDLER + 0x04, 0x341023f3);  // csrr x7, mepc
  h.put_word(HANDLER + 0x08, 0x00035463);  // bgez x6, +8        (exception: go advance mepc)
  h.put_word(HANDLER + 0x0c, 0x30200073);  // mret               (interrupt: return to mepc)
  h.put_word(HANDLER + 0x10, 0x00438393);  // addi x7, x7, 4
  h.put_word(HANDLER + 0x14, 0x34139073);  // csrw mepc, x7
  h.put_word(HANDLER + 0x18, 0x30200073);  // mret

  p.put_csr(CSR_MTVEC, HANDLER);
  s->pc = RAM_BASE;
  printf("isa %s, mtvec %08x\n", isa, (unsigned)p.get_csr(CSR_MTVEC));

  step_result_t r;
  r = step1(h, p, "addi x1,x0,5");            CHECK(r.retired == 1 && lo(r.pc_after) == lo(a + 4), "plain step");
  r = step1(h, p, "addi x2,x1,7");            CHECK(lo(s->XPR[2]) == 12, "x2");
  r = step1(h, p, "lui x3");
  r = step1(h, p, "sw x2,0(x3)");             CHECK(h.accesses.size() == 1 && h.accesses[0].store && h.accesses[0].data == 12, "store seen");
  r = step1(h, p, "lw x4,0(x3)");             CHECK(h.accesses.size() == 1 && !h.accesses[0].store && s->XPR[4] == 12, "load seen");

  // (a) synchronous trap: one step must enter the handler and retire nothing.
  r = step1(h, p, "illegal (0x00000000)");
  CHECK(r.retired == 0, "trap step retired %llu", (unsigned long long)r.retired);
  CHECK(lo(r.pc_after) == lo(HANDLER), "trap step pc");
  CHECK(lo(p.get_csr(CSR_MCAUSE)) == 2, "mcause %x", (unsigned)p.get_csr(CSR_MCAUSE));
  CHECK(lo(p.get_csr(CSR_MEPC)) == lo(a + 0x14), "mepc %x", (unsigned)p.get_csr(CSR_MEPC));
  printf("  after trap: mcause %08x mepc %08x mtval %08x mstatus %08x\n", (unsigned)p.get_csr(CSR_MCAUSE),
         (unsigned)p.get_csr(CSR_MEPC), (unsigned)p.get_csr(CSR_MTVAL), (unsigned)p.get_csr(CSR_MSTATUS));
  for (int i = 0; i < 6; i++) r = step1(h, p, "handler");   // csrr, csrr, bgez, addi, csrw, mret
  CHECK(lo(r.pc_after) == lo(a + 0x18), "returned after the illegal instruction, pc %x", (unsigned)r.pc_after);

  // (b) bus error injected by the harness on the data access of the next load.
  h.fail_next_data_access = true;
  r = step1(h, p, "lw with bus error");
  CHECK(r.retired == 0 && lo(r.pc_after) == lo(HANDLER), "access fault step");
  CHECK(lo(p.get_csr(CSR_MTVAL)) == 0x80001000u, "mtval %x", (unsigned)p.get_csr(CSR_MTVAL));
  CHECK(lo(p.get_csr(CSR_MCAUSE)) == 5, "mcause %x", (unsigned)p.get_csr(CSR_MCAUSE));
  printf("  after fault: mcause %08x mepc %08x mtval %08x\n", (unsigned)p.get_csr(CSR_MCAUSE),
         (unsigned)p.get_csr(CSR_MEPC), (unsigned)p.get_csr(CSR_MTVAL));
  for (int i = 0; i < 6; i++) r = step1(h, p, "handler");
  CHECK(lo(r.pc_after) == lo(a + 0x1c), "returned after the faulting load, pc %x", (unsigned)r.pc_after);

  // (c) interrupt: enable, then inject MTIP by backdoor before one particular instruction.
  r = step1(h, p, "csrsi mstatus,MIE");
  r = step1(h, p, "addi x5,x0,0x80");
  r = step1(h, p, "csrs mie,x5");
  CHECK((p.get_csr(CSR_MIE) & MIP_MTIP) != 0, "mie");
  reg_t x1_before = s->XPR[1];
  s->mip->backdoor_write_with_mask(MIP_MTIP, MIP_MTIP);
  r = step1(h, p, "step with MTIP injected");
  CHECK(r.retired == 0, "interrupt step retired %llu (want 0)", (unsigned long long)r.retired);
  CHECK(lo(r.pc_after) == lo(HANDLER), "interrupt step pc %x", (unsigned)r.pc_after);
  CHECK(lo(p.get_csr(CSR_MCAUSE)) == 0x80000007u, "mcause %x", (unsigned)p.get_csr(CSR_MCAUSE));
  CHECK(lo(p.get_csr(CSR_MEPC)) == lo(a + 0x28), "mepc %x", (unsigned)p.get_csr(CSR_MEPC));
  CHECK(s->XPR[1] == x1_before, "displaced instruction must not have executed");
  printf("  after irq:  mcause %08x mepc %08x mstatus %08x mip %08x\n", (unsigned)p.get_csr(CSR_MCAUSE),
         (unsigned)p.get_csr(CSR_MEPC), (unsigned)p.get_csr(CSR_MSTATUS), (unsigned)p.get_csr(CSR_MIP));
  s->mip->backdoor_write_with_mask(MIP_MTIP, 0);      // the source is serviced
  for (int i = 0; i < 4; i++) r = step1(h, p, "handler");   // csrr, csrr, bgez (not taken), mret
  CHECK(lo(r.pc_after) == lo(a + 0x28), "returned to the displaced instruction, pc %x", (unsigned)r.pc_after);
  r = step1(h, p, "addi x1,x1,1 (second try)");
  CHECK(r.retired == 1 && lo(s->XPR[1]) == lo(x1_before + 1), "displaced instruction executes after mret");

  // (d) CSR differences listed in the spec's reconciliation table: observe, do not assert.
  printf("observations: marchid %08x mimpid %08x misa %08x\n", (unsigned)p.get_csr(CSR_MARCHID),
         (unsigned)p.get_csr(CSR_MIMPID), (unsigned)p.get_csr(CSR_MISA));
  p.put_csr(CSR_MTVEC, HANDLER | 1);
  printf("observations: mtvec after writing base|1: %08x\n", (unsigned)p.get_csr(CSR_MTVEC));
  p.put_csr(CSR_MCAUSE, 0xffffffffu);
  printf("observations: mcause after writing all ones: %08x\n", (unsigned)p.get_csr(CSR_MCAUSE));

  printf(errors ? "SPIKE STEPPING FAIL (%d checks)\n" : "SPIKE STEPPING PASS\n", errors);
  return errors ? 1 : 0;
}
