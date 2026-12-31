// func_cover: functional coverage bins (docs/spec.md section 8.5), counted in C++.
//
// tb/func_cover.sv, bound to every rvp_core in a coverage build, calls fcov_cycle once per clock
// cycle with what the stages hold and fcov_record once per RVFI record. Bins have names; the
// names that must appear are listed in scripts/coverage.py, which also says for every bin that
// cannot be reached why. That script fails on a planned bin that is empty and unexplained and
// on a bin that is counted here and not planned there.

#include <cstdint>
#include <cstdio>
#include <map>
#include <string>
#include <vector>

namespace {

// --- Instructions ---------------------------------------------------------------------------------
enum Kind { ALU, ALUI, UPPER, JUMP, BRANCH, LOAD, STORE, MULDIV, CSR, FENCE, FENCEI, SYS, MRET, WFI };
const char* const KIND[] = {"alu", "alu", "alu", "jump", "branch", "load", "store", "muldiv", "csr", "fence", "fence_i", "ecall_ebreak", "mret", "wfi"};
struct Insn { const char* name; uint32_t mask, match; Kind kind; bool rs1, rs2; };

const uint32_t F3 = 0x0000707f, F7 = 0xfe00707f, OP = 0x0000007f, ALL = 0xffffffff;
#define R(n, f7, f3, op, k) {n, F7, (uint32_t)((f7) << 25 | (f3) << 12 | (op)), k, true, true}
#define I(n, f3, op, k)     {n, F3, (uint32_t)((f3) << 12 | (op)), k, true, false}
#define S(n, f3, op, k)     {n, F3, (uint32_t)((f3) << 12 | (op)), k, true, true}
const std::vector<Insn> INSNS = {
  {"lui", OP, 0x37, UPPER, false, false}, {"auipc", OP, 0x17, UPPER, false, false}, {"jal", OP, 0x6f, JUMP, false, false},
  I("jalr", 0, 0x67, JUMP),
  S("beq", 0, 0x63, BRANCH), S("bne", 1, 0x63, BRANCH), S("blt", 4, 0x63, BRANCH), S("bge", 5, 0x63, BRANCH),
  S("bltu", 6, 0x63, BRANCH), S("bgeu", 7, 0x63, BRANCH),
  I("lb", 0, 0x03, LOAD), I("lh", 1, 0x03, LOAD), I("lw", 2, 0x03, LOAD), I("lbu", 4, 0x03, LOAD), I("lhu", 5, 0x03, LOAD),
  S("sb", 0, 0x23, STORE), S("sh", 1, 0x23, STORE), S("sw", 2, 0x23, STORE),
  I("addi", 0, 0x13, ALUI), I("slti", 2, 0x13, ALUI), I("sltiu", 3, 0x13, ALUI), I("xori", 4, 0x13, ALUI),
  I("ori", 6, 0x13, ALUI), I("andi", 7, 0x13, ALUI),
  {"slli", F7, 0x00001013, ALUI, true, false}, {"srli", F7, 0x00005013, ALUI, true, false}, {"srai", F7, 0x40005013, ALUI, true, false},
  R("add", 0, 0, 0x33, ALU), R("sub", 32, 0, 0x33, ALU), R("sll", 0, 1, 0x33, ALU), R("slt", 0, 2, 0x33, ALU),
  R("sltu", 0, 3, 0x33, ALU), R("xor", 0, 4, 0x33, ALU), R("srl", 0, 5, 0x33, ALU), R("sra", 32, 5, 0x33, ALU),
  R("or", 0, 6, 0x33, ALU), R("and", 0, 7, 0x33, ALU),
  R("mul", 1, 0, 0x33, MULDIV), R("mulh", 1, 1, 0x33, MULDIV), R("mulhsu", 1, 2, 0x33, MULDIV), R("mulhu", 1, 3, 0x33, MULDIV),
  R("div", 1, 4, 0x33, MULDIV), R("divu", 1, 5, 0x33, MULDIV), R("rem", 1, 6, 0x33, MULDIV), R("remu", 1, 7, 0x33, MULDIV),
  {"fence", F3, 0x0000000f, FENCE, false, false}, {"fence_i", F3, 0x0000100f, FENCEI, false, false},
  {"ecall", ALL, 0x00000073, SYS, false, false}, {"ebreak", ALL, 0x00100073, SYS, false, false},
  {"mret", ALL, 0x30200073, MRET, false, false}, {"wfi", ALL, 0x10500073, WFI, false, false},
  I("csrrw", 1, 0x73, CSR), I("csrrs", 2, 0x73, CSR), I("csrrc", 3, 0x73, CSR),
  {"csrrwi", F3, 0x00005073, CSR, false, false}, {"csrrsi", F3, 0x00006073, CSR, false, false}, {"csrrci", F3, 0x00007073, CSR, false, false},
};
#undef R
#undef I
#undef S

const Insn* decode(uint32_t w) {
  for (const Insn& i : INSNS) if ((w & i.mask) == i.match) return &i;
  return nullptr;
}

uint32_t rd_of(uint32_t w)  { return w >> 7 & 31; }
uint32_t rs1_of(uint32_t w) { return w >> 15 & 31; }
uint32_t rs2_of(uint32_t w) { return w >> 20 & 31; }

std::string csr_name(uint32_t a) {
  static const std::map<uint32_t, const char*> N = {
    {0x300, "mstatus"}, {0x301, "misa"}, {0x304, "mie"}, {0x305, "mtvec"}, {0x310, "mstatush"}, {0x320, "mcountinhibit"},
    {0x340, "mscratch"}, {0x341, "mepc"}, {0x342, "mcause"}, {0x343, "mtval"}, {0x344, "mip"}, {0xb00, "mcycle"},
    {0xb02, "minstret"}, {0xb80, "mcycleh"}, {0xb82, "minstreth"}, {0xf11, "mvendorid"}, {0xf12, "marchid"},
    {0xf13, "mimpid"}, {0xf14, "mhartid"}, {0xf15, "mconfigptr"}};
  auto it = N.find(a);
  if (it != N.end()) return it->second;
  if (a >= 0x323 && a <= 0x33f) return "mhpmevent";
  if (a >= 0xb03 && a <= 0xb1f) return "mhpmcounter";
  if (a >= 0xb83 && a <= 0xb9f) return "mhpmcounterh";
  return "";
}

const char* value_class(uint32_t v) {
  if (v == 0) return "zero";
  if (v == 1) return "one";
  if (v == 0xffffffffu) return "minus1";
  if (v == 0x7fffffffu) return "max";
  if (v == 0x80000000u) return "min";
  return "other";
}

const char* irq_name(int cause) { return cause == 3 ? "soft" : cause == 7 ? "timer" : cause == 11 ? "ext" : "unknown"; }

// --- State ----------------------------------------------------------------------------------------
std::map<std::string, uint64_t> bins;
void hit(const std::string& name) { bins[name]++; }

enum Cls { ORDINARY, C_LOAD, C_STORE, C_CSR, C_FENCEI, C_MRET, C_EXC, C_IRQ };
bool flushes(int cls) { return cls >= C_FENCEI; }

// Where an operand came from, remembered from the first cycle in EX until the instruction commits.
struct Src { const char* rs1 = ""; const char* rs2 = ""; };
Src ex_src, mem_src, wb_src;
bool thru1, thru2, ex_first = true;
bool redirect_q, irq_req_q, irq_left_q, flush_q;
const char* hold_q = "";
int md_age;
std::string md_aborted;
uint32_t prev_insn, prev2_insn;
bool prev_ok, prev2_ok;
}  // namespace

// Everything a stage holds in this cycle. `f` packs the one-bit signals; tb/func_cover.sv has the
// same order.
extern "C" void fcov_cycle(int f, int id_insn, int ex_insn, int wb_insn, int regs, int cls, int irq) {
  int n = 0;
  auto bit = [&]() { return (f >> n++ & 1) != 0; };
  const bool id_valid = bit(), id_adv = bit(), id_err = bit(), id_illegal = bit();
  const bool ex_valid = bit(), ex_adv = bit(), ex_wait = bit(), ex_md = bit(), md_done = bit(), ex_taken = bit(), ex_misaligned = bit();
  const bool mem_valid = bit(), mem_wait = bit(), mem_fault = bit(), wb_valid = bit(), wb_we = bit();
  const bool redirect = bit(), flush = bit(), load_use = bit(), csr_hold = bit();
  const bool ireq_wait = bit(), irsp_wait = bit(), dreq_wait = bit(), irq_req = bit();
  auto reg = [&](int i) { return regs >> (5 * i) & 31; };
  const int ex_rs1 = reg(0), ex_rs2 = reg(1), mem_rd = reg(2), wb_rd = reg(3), id_rs1 = reg(4), id_rs2 = reg(5);
  const int ex_cls = cls & 7, mem_cls = cls >> 3 & 7, wb_cls = cls >> 6 & 7;
  const int req_cause = irq & 31, pend = irq >> 5 & 7;                  // pend: soft, timer, ext, as in mip
  const int ex_cause = irq >> 8 & 31, mem_cause = irq >> 13 & 31, wb_cause = irq >> 18 & 31;
  const bool ex_mem = ex_valid && (ex_cls == C_LOAD || ex_cls == C_STORE);
  const bool mem_mem = mem_valid && (mem_cls == C_LOAD || mem_cls == C_STORE);

  // Forwarding source of each operand, crossed with the instruction that commits.
  if (ex_valid && ex_first) {
    auto source = [&](int rs, bool thru) {
      if (rs == 0) return "";
      if (mem_valid && mem_rd == rs) return "mem";
      if (wb_valid && wb_rd == rs) return "wb";
      return thru ? "through" : "file";
    };
    ex_src.rs1 = source(ex_rs1, thru1);
    ex_src.rs2 = source(ex_rs2, thru2);
  }
  if (wb_valid && !flushes(wb_cls)) {
    if (const Insn* i = decode((uint32_t)wb_insn)) {
      if (i->rs1 && *wb_src.rs1) hit(std::string("fwd/") + i->name + "/rs1/" + wb_src.rs1);
      if (i->rs2 && *wb_src.rs2) hit(std::string("fwd/") + i->name + "/rs2/" + wb_src.rs2);
    }
  }

  // Wait conditions, alone and in pairs.
  const std::pair<const char*, bool> waits[] = {
    {"fetch_req", ireq_wait}, {"fetch_rsp", irsp_wait}, {"data_req", dreq_wait}, {"data_rsp", mem_wait},
    {"load_use", id_valid && load_use}, {"csr", id_valid && csr_hold}, {"muldiv", ex_valid && ex_md && !md_done}};
  for (size_t a = 0; a < 7; a++) {
    if (!waits[a].second) continue;
    hit(std::string("wait/") + waits[a].first);
    for (size_t b = a + 1; b < 7; b++) if (waits[b].second) hit(std::string("wait/") + waits[a].first + "+" + waits[b].first);
  }

  // Redirects and flushes.
  if (ex_valid && ex_taken && mem_valid && flushes(mem_cls)) hit("flow/suppressed_by_mem");
  if (ex_valid && ex_taken && wb_valid && flushes(wb_cls)) hit("flow/suppressed_by_wb");
  if (flush && redirect_q) hit("flow/flush_after_redirect");
  if (redirect && flush_q) hit("flow/redirect_after_flush");

  // Interrupts: what the pipeline did when the request became visible, what the carrier displaced,
  // and requests that were withdrawn.
  if (irq_req && !irq_req_q) {
    hit(std::string("irq/") + irq_name(req_cause) + "/ex_" + (!ex_valid ? "empty" : ex_wait ? "waits" : "moves") +
        "/mem_" + (!mem_valid ? "empty" : mem_wait ? "waits" : "moves"));
  }
  if (irq_req && id_adv) {
    const Insn* i = decode((uint32_t)id_insn);
    hit(std::string("irq/") + irq_name(req_cause) + "/displaces/" + (id_err ? "fetch_error" : (id_illegal || !i) ? "illegal" : KIND[i->kind]));
  }
  if (irq_req_q && !irq_left_q && !irq_req && pend == 0 && *hold_q) hit(std::string("irq/withdrawn/during_") + hold_q);
  auto low = [&](int cause) { return !(pend & (cause == 3 ? 1 : cause == 7 ? 2 : 4)); };
  if (ex_valid && ex_cls == C_IRQ && low(ex_cause)) hit("irq/withdrawn/carrier_in_ex");
  if (mem_valid && mem_cls == C_IRQ && low(mem_cause)) hit("irq/withdrawn/carrier_in_mem");
  if (wb_valid && wb_cls == C_IRQ && low(wb_cause)) hit("irq/withdrawn/carrier_in_wb");

  // A data access in EX while the one ahead gets its response.
  if (mem_mem && !mem_wait && ex_mem && !ex_misaligned) {
    hit(std::string("pair/") + (mem_cls == C_LOAD ? "load" : "store") + "_" + (ex_cls == C_LOAD ? "load" : "store") + (mem_fault ? "/error" : "/ok"));
  }

  // Multiply and divide: aborted in which phase, and another one after that.
  if (ex_valid && ex_md) {
    const char* op = (ex_insn >> 14 & 1) ? "div" : "mul";
    if (ex_first && !md_aborted.empty()) { hit("abort/" + md_aborted + "/then_" + op); md_aborted.clear(); }
    if (flush) md_aborted = std::string(op) + (md_age == 0 ? "/first" : md_done ? "/last" : "/middle");
    md_age++;
  }
  if (!ex_valid || !ex_md || ex_adv || flush) md_age = 0;

  // Shadow of the pipeline registers.
  if (!mem_wait) { wb_src = mem_src; if (!ex_wait) mem_src = ex_src; }
  ex_first = ex_adv || flush || !ex_valid;
  if (id_adv) {
    thru1 = wb_we && wb_rd == id_rs1;
    thru2 = wb_we && wb_rd == id_rs2;
  }
  hold_q = !id_valid ? "" : load_use ? "load_use" : csr_hold ? "csr" : (ex_valid && ex_md && !md_done) ? "divide" : "";
  redirect_q = redirect; flush_q = flush; irq_req_q = irq_req; irq_left_q = id_adv;
}

// One RVFI record.
extern "C" void fcov_record(int insn, int trap, int intr, int cause, int rs1_val, int rs2_val, int pc, int next_pc,
                            int mie, int mpie, int rv32e) {
  const uint32_t w = (uint32_t)insn, a = (uint32_t)rs1_val, b = (uint32_t)rs2_val;
  const Insn* i = decode(w);
  const std::string name = i ? i->name : "none";
  const bool cond = i && i->kind == BRANCH;

  if (trap) {
    static const std::map<int, const char*> C = {{0, "target_misaligned"}, {1, "fetch_fault"}, {2, "illegal"}, {3, "breakpoint"},
      {4, "load_misaligned"}, {5, "load_fault"}, {6, "store_misaligned"}, {7, "store_fault"}, {11, "ecall"}};
    auto it = C.find(cause);
    const std::string c = it == C.end() ? "unknown" : it->second;
    if (cause == 2) {
      std::string kind = "opcode";
      if (rv32e && i) {
        // A word that RV32I has: a register above x15, or a CSR access that is not allowed.
        const bool high = (i->kind != CSR && i->rs1 && rs1_of(w) > 15) || (i->kind == CSR && i->rs1 && rs1_of(w) > 15) ||
                          (i->rs2 && rs2_of(w) > 15) || (i->kind != BRANCH && i->kind != STORE && rd_of(w) > 15);
        kind = high ? "high_register" : i->kind != CSR ? "function" : csr_name(w >> 20).empty() ? "csr_absent" : "csr_read_only";
      } else if (i && i->kind == CSR) {
        kind = csr_name(w >> 20).empty() ? "csr_absent" : "csr_read_only";
      } else {
        switch (w & 0x7f) {
          case 0x03: case 0x0f: case 0x13: case 0x23: case 0x33: case 0x63: case 0x67: kind = "function"; break;
          case 0x73: kind = "system"; break;
          default: break;
        }
      }
      hit("trap/illegal/" + kind);
    } else if (cause == 1 || cause == 3 || cause == 11) {
      hit("trap/" + c);
    } else {
      hit("trap/" + c + "/" + name);
    }
    hit(std::string("trap/with_mie_") + (mie ? "1" : "0"));
  } else if (i) {
    hit("insn/" + name);
    if (i->kind == MRET) hit(std::string("mret/with_mpie_") + (mpie ? "1" : "0"));
    const bool arith = i->kind == ALU || i->kind == ALUI || i->kind == MULDIV || cond;
    if (arith && i->rs1) hit("value/" + name + "/rs1/" + value_class(a));
    if (arith && i->rs2) hit("value/" + name + "/rs2/" + value_class(b));
    if (cond) {
      const bool taken = next_pc != pc + 4;
      hit("branch/" + name + (taken ? "/taken" : "/not_taken"));
      if (taken) hit("branch/" + name + ((uint32_t)next_pc < (uint32_t)pc ? "/backward" : "/forward"));
      if (a == b) hit("branch/" + name + "/equal");
    }
    if (name == "jalr" && ((a + (uint32_t)(insn >> 20)) & 1)) hit("branch/jalr/odd_sum");
    if (i->kind == LOAD || i->kind == STORE) {
      const uint32_t offset = i->kind == LOAD ? w >> 20 : rd_of(w);      // only bits 1:0 count
      hit("lane/" + name + "/" + std::to_string((a + offset) & 3));
    }
    if (i->kind == MULDIV && (w >> 14 & 1)) {
      if (b == 0) hit("divide/" + name + "/by_zero");
      if (a == 0x80000000u && b == 0xffffffffu) hit("divide/" + name + "/overflow");
    }
    if ((w & 0x3000) == 0x1000 && (i->kind == ALU || i->kind == ALUI)) {
      const uint32_t s = i->kind == ALU ? b & 31 : rs2_of(w);
      hit("shift/" + name + "/by_" + (s == 0 ? "0" : s == 1 ? "1" : s == 31 ? "31" : "other"));
    }
    if (i->kind == CSR) {
      const std::string c = csr_name(w >> 20);
      const bool writes = (w >> 12 & 3) == 1 || rs1_of(w) != 0;
      hit("csr/" + (c.empty() ? "unknown" : c) + (writes ? "/written" : "/read"));
      if ((w >> 12 & 3) != 1 && rs1_of(w) == 0) hit("csrop/" + name + "/no_write");
      if ((w >> 12 & 3) == 1 && rd_of(w) == 0) hit("csrop/" + name + "/no_read");
      if (writes && rd_of(w) != 0) hit("csrop/" + name + "/both");
    }
    // An instruction one or two places behind a CSR instruction that reads its destination.
    auto uses = [&](uint32_t p) {
      const Insn* q = decode(p);
      const uint32_t rd = rd_of(p);
      return q && q->kind == CSR && rd && ((i->rs1 && rs1_of(w) == rd) || (i->rs2 && rs2_of(w) == rd));
    };
    if (!intr && prev_ok && uses(prev_insn)) hit("csrdep/next");
    if (!intr && prev_ok && prev2_ok && uses(prev2_insn)) hit("csrdep/second");
  }
  prev2_insn = prev_insn; prev2_ok = prev_ok && !intr;
  prev_insn = w; prev_ok = !trap;
}

// The bins of tb/predict_cover.sv, which makes the names itself.
extern "C" void fcov_hit(const char* name) { hit(name); }

extern "C" void fcov_finish(const char* file) {
  FILE* f = fopen(file, "w");
  if (!f) return;
  for (auto& kv : bins) fprintf(f, "%s %llu\n", kv.first.c_str(), (unsigned long long)kv.second);
  fclose(f);
}
