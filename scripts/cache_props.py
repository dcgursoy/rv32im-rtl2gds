#!/usr/bin/env python3
"""Properties of the caches and the AXI4 port alone (cache/formal, docs/cache.md), by induction.

  cache_props.py [--shapes w1l2 ...] [--groups bus coh ...] [--jobs N] [--save]
  cache_props.py --mutants [--only NAME ...] [--jobs N] [--save]

One SBY run per property group and shape. The groups:

  bus    AXI rules X1 and X3 to X6, the core-side rules, each uncached access once, no overrun in the RTL
  coh    rule C1 for any line, no line in two ways
  err    an answer has an error only if the bus had one, and the failed write of a line reaches the fetch that waits
  data   loads and fetches return the right value, for any word
  live   every request is answered within a number of cycles, on a bus that answers within a number of cycles
  fair, fair_btb   an assumption of live about the core, proven on the core, without and with a branch target buffer
  comb   rules X2 and P9: no path from an input to an output without a register
  cover, new_load, new_fetch, retry, slow_data, slow_fetch   cases that the assumptions have to leave reachable

A group counts as proven only if SBY's base case and induction both pass; the marker file of the run decides, not an exit status. Every run is also
compared with a table here: how many statements it has, and by name what it assumes.

--mutants checks the checker: each fault of MUTANTS is put into a copy of the RTL, and the property named with it has to
fail with a counterexample from reset. No other statement is looked at, neither those that help the induction (i_) nor
the assertions in the RTL. Run through scripts/cache_props.sh. The folder of the
RTL can be another one: RVP_CACHE_DIR, as for scripts/cache.py.
"""
import argparse
import concurrent.futures as cf
import fnmatch
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

import provenance

REPO = pathlib.Path(os.environ["RVP_REPO"])
ROOT = pathlib.Path(os.environ["RVP_WORK"]) / "cache-props"
RTL_DIR = pathlib.Path(os.environ.get("RVP_CACHE_DIR") or REPO / "cache/rtl")
RESULTS = REPO / "results/cache"
RTL = ["rvp_cache_ram", "rvp_icache", "rvp_dcache", "rvp_axi_rd", "rvp_axi_wr", "rvp_cache_sys"]
CORE = ["rvp_pkg", "rvp_alu", "rvp_decode", "rvp_regfile", "rvp_btb", "rvp_fetch", "rvp_muldiv", "rvp_csr", "rvp_core"]
# Both caches have two sets; the name gives the ways and the words of a line.
SHAPES = {"w1l2": "", "w2l2": "-DCP_TWO_WAYS", "w1l4": "-DCP_FOUR_WORDS", "w2l4": "-DCP_TWO_WAYS -DCP_FOUR_WORDS"}
# Group live: longest wait of an address or data beat, longest wait for a beat or a response, and the most data accesses
# transferred while one fetch waits, which group fair proves for the core.
RW, RL, ND = 1, 2, 3
LIVE = f"PROPS_LIVE -DCP_RW={RW} -DCP_RL={RL} -DCP_ND={ND}"
DATA = "PROPS_COH -DPROPS_DATA -DPROPS_ONE_RESET"
BOOL, BMC = "smtbmc boolector", "abc bmc3"
GROUPS = {                            # group: (mode, k or depth, engine, macros)
    "bus":   ("prove", 2, BOOL, "PROPS_BUS"),
    "coh":   ("prove", 2, BOOL, "PROPS_COH"),
    "err":   ("prove", 2, BOOL, "PROPS_ERR"),
    "data":  ("prove", 2, BOOL, DATA),
    "live":  ("prove", 2, BOOL, LIVE),
    "fair":  ("prove", 3, BOOL, f"CP_ND={ND}"),
    "fair_btb": ("prove", 3, BOOL, f"CP_ND={ND} -DCP_BTB=16"),
    "comb":  ("paths", 0, "yosys", ""),
    "cover": ("cover", 22, BOOL, DATA + " -DPROPS_ERR -DPROPS_COVER"),
    "new_load":   ("reach", 40, BMC, DATA + " -DPROPS_REACH_VALUE -DPROPS_FEW"),
    "new_fetch":  ("reach", 40, BMC, DATA + " -DPROPS_REACH_VALUE -DPROPS_FEW"),
    "retry":      ("reach", 40, BMC, DATA + " -DPROPS_REACH_VALUE -DPROPS_FEW"),
    "slow_data":  ("reach", 64, BMC, LIVE + " -DPROPS_ONE_RESET -DPROPS_REACH_LIVE -DCP_SLOW=33"),
    "slow_fetch": ("reach", 80, BMC, LIVE + " -DPROPS_ONE_RESET -DPROPS_REACH_LIVE -DCP_SLOW=60"),
}
FAIR = ("fair", "fair_btb")
ONE_SHAPE = (*FAIR, "cover", "new_load", "new_fetch", "retry", "slow_data", "slow_fetch")     # only in the first shape
# The properties of each group, as patterns. The other assertions are the ones in the RTL and those with i_.
# A property belongs to the first group that has it: those of "bus" are in every group.
OWN = {
    "coh":  ["p_c1", "g_s*.p_?_twice"],                                                              # the second with two ways
    "data": ["p_load", "p_fetch", "p_fencei"],
    "err":  ["p_err_*"],
    "live": ["p_live_*"],
    "bus":  ["u_axi.a_*", "u_?chk.g_assert.a_p4_p5", "u_?chk.g_assert.a_p8_slave", "p_*"],
}
# What a run may assume
CORE_RULES = ["a_p2_valid", "a_p2_payload", "a_max_out", "a_p8_reset"]
ASSUMED = ["m_lanes"] + [f"u_axi.g_assume.m_{r}" for r in ("x1_r", "x1_b", "r", "b")] + [f"u_{c}chk.{r}" for c in "fm" for r in CORE_RULES]
EXTRA = {"PROPS_DATA": ["m_rword"], "PROPS_FEW": ["m_fast", "m_few"],
         "PROPS_LIVE": [f"m_l_{c}" for c in ("ar", "aw", "w", "r0", "r1", "b")] + ["m_fair"]}
MUTANT_DEPTH = 60
TIMEOUT = 900
# name: (file, original text, faulty text, property that has to find it, shape, more macros). Two places in one file: two pairs of texts.
MUTANTS = {
    # rule C1 and the messages between the caches
    "clean_races_wr": ("rvp_dcache", "s1_done = s1_valid_q && !(hit && hit_dirty) && !s1_line_out;", "s1_done = s1_valid_q && !(hit && hit_dirty);", "p_c1", "w1l2", []),
    "no_inv_on_miss": ("rvp_dcache", "inv_pend_q <= !s1_cln_q && s1_we_q && s1_addr_q[31];", "inv_pend_q <= !s1_cln_q && s1_we_q && s1_addr_q[31] && hit;",
                       "p_c1", "w1l2", []),
    "no_stale":       ("rvp_icache", "if (inv_miss && (state_q == FILL)) stale_q <= 1'b1;", "", "p_c1", "w1l2", []),
    "inv_last_beat":  ("rvp_icache", "&& !beat_err_i && !stale_q && !inv_miss;", "&& !beat_err_i && !stale_q;", "p_c1", "w1l2", []),
    "inv_no_drop":    ("rvp_icache", "if (inv_cmp_q && way_match[w])                      valid_q[cmp_set] <= 1'b0;", "", "p_c1", "w2l2", []),
    "hit_one_way":    ("rvp_icache", "assign hit     = s1_addr_q[31] && (|way_match);", "assign hit     = s1_addr_q[31] && way_match[1];", "g_s*.p_i_twice", "w2l2", []),
    # the two bugs of docs/bugs.md entries 20 and 21
    "clean_at_start": ("rvp_dcache", "if ((state_q == WAIT) && s1_cln_q && evict_q && mine && wr_done_i && !wr_err_i) dirty_q",
                       "if (go && mine && s1_addr_q[31] && s1_cln_q) dirty_q", "p_fencei", "w1l2", ["PROPS_FEW"]),
    "clean_err_lost": ("rvp_dcache", "assign cln_err_o   = rsp_err_o || cln_lost_q;", "assign cln_err_o   = rsp_err_o;", "p_err_back", "w1l2", []),
    # values and errors
    "read_passes_wr": ("rvp_dcache", "!(wr_busy_i && (to_wr || s1_line_out));", "!(wr_busy_i && to_wr);", "p_load", "w1l2", ["PROPS_FEW"]),
    "merge_twice":    ("rvp_dcache", "if (s1_we_q && first_q && s1_strb_q[i])", "if (s1_we_q && (first_q || beat_last_i) && s1_strb_q[i])", "p_load", "w1l2", []),
    "keep_bad_line":  ("rvp_dcache", "s1_addr_q[31] && !err_q && !beat_err_i;", "s1_addr_q[31] && !beat_err_i;", "p_load", "w1l2", []),
    "dev_err_lost":   ("rvp_dcache", "rsp_err_o = wr_done_i && wr_err_i;", "rsp_err_o = 1'b0;", "p_err_data", "w1l2", []),
    "no_bypass":      ("rvp_cache_ram", "sel_q   <= (raddr_i == waddr_i) ? we_i : '0;", "sel_q   <= '0;", "p_fencei", "w1l2", []),
    "got_bad_beat":   ("rvp_icache", "(beat && !beat_err_i && (word_q ==", "(beat && (word_q ==", "p_fencei", "w1l2", []),
    # the bus and the ports
    "wlast_early":    ("rvp_axi_wr", "(beat_q == OFF_W'(LINE_WORDS - 1));", "(beat_q == OFF_W'(LINE_WORDS - 2));", "u_axi.a_x4", "w1l4", []),
    "ready_early":    ("rvp_dcache", "assign req_ready_o = up_q && (state_q", "assign req_ready_o = (state_q", "u_mchk.g_assert.a_p8_slave", "w1l2", []),
    "dev_size":       ("rvp_dcache", "4'b0011, 4'b1100: s1_size = 3'd1;", "4'b0011, 4'b1100: s1_size = 3'd2;", "p_dev_aw", "w1l2", []),
    "w_after_aw":     ("rvp_axi_wr", "assign wvalid_o  = w_q;", "assign wvalid_o  = w_q && !aw_q;", "p_x2_w", "w1l2", []),
    "wait_awready":   ("rvp_axi_wr", "assign awvalid_o = aw_q;", "assign awvalid_o = aw_q && awready_i;", "comb", "w1l2", []),
    # the holes of the first version of these proofs (docs/bugs.md, entry 24): a response without a request, a read twice, an
    # error reported once only, and a beat or a response that is not taken
    "extra_rsp_data":  ("rvp_dcache", "s1_done   = beat && s1_valid_q;", "s1_done   = beat && (s1_valid_q || beat_err_i);", "u_mchk.g_assert.a_p4_p5", "w1l2", []),
    "extra_rsp_fetch": ("rvp_icache", "rsp_valid_o = s1_valid_q && hit;", "rsp_valid_o = (s1_valid_q || inv_rd) && hit;", "u_fchk.g_assert.a_p4_p5", "w1l2", []),
    "fetch_twice":     ("rvp_icache", "(word_q == s1_addr_q[2 +: OFF_W])) : 1'b1);", "(word_q == s1_addr_q[2 +: OFF_W])) : !inv_cmp_q);", "p_dev_fetch", "w1l2", []),
    "second_err_lost": ("rvp_axi_wr", "err_q <= bresp_i[1];", "err_q <= bresp_i[1] && !(line_q && line_err_q);", "p_err_back", "w1l2", []),
    "bready_low":      ("rvp_axi_wr", ("b_q   <= busy_q && bvalid_i;", "assign bready_o  = up_q;"),
                        ("b_q   <= busy_q && bvalid_i && bready_o;", "assign bready_o  = up_q && !(busy_q && (size_q == 3'd0));"), "p_live_data", "w1l2", []),
    "rready_low":      ("rvp_axi_rd", ("beat_q <= rvalid_i && up_q;", "assign rready_o = up_q;"),
                        ("beat_q <= rvalid_i && rready_o;", "assign rready_o = up_q && !(rid_i && rresp_i[1]);"), "p_live_data", "w1l2", []),
    "both_half":       ("rvp_axi_rd", ("logic [31:0] data_q;", "assign rready_o = up_q;", "data_q <= '0;", "beat_q <= rvalid_i && up_q;", "data_q <= rdata_i;"),
                        ("logic [31:0] data_q;\n  logic [1:0]  mid_q;", "assign rready_o = up_q && ((mid_q != 2'b11) || beat_q);", "data_q <= '0;\n      mid_q  <= '0;",
                         "beat_q <= rvalid_i && rready_o;", "data_q <= rdata_i;\n      if (rvalid_i && rready_o) mid_q[rid_i] <= !rlast_i;"), "p_live_data", "w1l2", []),
    # no deadlock
    "inv_waits":      ("rvp_icache", "assign inv_rd    = inv_valid_i && !inv_cmp_q;", "assign inv_rd    = inv_valid_i && !inv_cmp_q && (state_q != CLEAN);",
                       "p_live_data", "w1l2", []),
}


def group_of(prop):
    return prop if prop in GROUPS else next(g for g, own in OWN.items() if any(fnmatch.fnmatch(prop, p) or p == prop for p in own))


def keep_only(patterns):
    """Removes every assertion but these. A pattern that matches nothing would only give a warning, so it is counted."""
    chosen = " ".join([f"c:{patterns[0]}"] + [f"c:{p} %u" for p in patterns[1:]])
    return "".join(f"select -assert-min 1 c:{p}\n" for p in patterns) + f"chformal -assert -remove c:* {chosen} %d\n"


def script(shape, group, mode, engine, macros, prop):
    """The Yosys part of the SBY file."""
    if group in FAIR:
        # The assertions of the protocol checker about the core are proven in docs/formal.md section 2, group rtl.
        return (f"read_verilog -formal -sv -D{macros} " + " ".join(f"{m}.sv" for m in CORE + ["bus_checker", "core_fair"]) +
                "\nprep -flatten -nordff -top core_fair\nmemory_map -rom-only\ncheck -assert\nchformal -assert -remove c:u_?chk.a_*\n")
    text = (f"read_verilog -formal -sv -DRVP_ASSERT {SHAPES[shape]} -D{macros} " + " ".join(f"{m}.sv" for m in RTL + ["axi_checker", "bus_checker", "cache_props"]) +
            # The memories become registers first, so that cache_views.sv can name their words.
            "\nhierarchy -top cache_props\nproc\nmemory -nomap\nmemory_map\nprep -flatten -nordff -top cache_props\n"
            # "check -assert" stops on a wire without a driver, which is what a misspelt hierarchical name would be. A
            # constant that is undefined becomes a free value.
            "check -assert\nsetundef -anyseq\n"
            "chformal -assert2assume " + " ".join(f"c:u_{c}chk.{r}" for c in "fm" for r in CORE_RULES) + "\n")
    if engine.startswith("abc"):
        # An index past the end would be undefined, which this engine cannot take. There is none; it would read 0.
        text += "chtype -set $shift t:$shiftx\n"
    if mode == "cover":
        text += "chformal -assert -remove\n"
    elif mode == "reach":
        text += keep_only([f"x_{group}"])
    elif prop:
        text += keep_only([prop])
    return text


def paths(d, shape):
    """Rules X2 and P9, structural: no output depends combinationally on an input. Without its registers the cone
    of every output must hold no input but clock and reset."""
    sizes = {"I_SETS": 2, "D_SETS": 2, "I_WAYS": shape[1], "D_WAYS": shape[1], "LINE_WORDS": shape[3]}
    (d / "comb.ys").write_text(
        "read_verilog -sv " + " ".join(f"src/{m}.sv" for m in RTL) + "\n"
        f"hierarchy -top rvp_cache_sys {' '.join(f'-chparam {k} {v}' for k, v in sizes.items())}\n"
        "proc\nmemory -nomap\nmemory_map\nflatten\nopt_clean\ncheck -assert\n"
        "select -assert-min 50 t:$*dff*\ndelete t:$*dff*\nselect -assert-none t:$*latch* t:$mem*\n"
        "select -assert-count 31 o:*\nselect -assert-none o:* %ci* i:* %i i:clk_i i:rst_ni %u %d\n")
    with open(d / "logfile.txt", "w") as log:
        ok = subprocess.run(["yosys", "-Q", "comb.ys"], cwd=d, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL).returncode == 0
    return "PASS" if ok else "FAIL" if "selection is not empty" in (d / "logfile.txt").read_text() else "ERROR"


def run(shape, group, mutant=None):
    mode, k, engine, macros = GROUPS[group]
    d = ROOT / (f"mutants/{mutant}" if mutant else shape) / group
    shutil.rmtree(d, ignore_errors=True)
    (d / "src").mkdir(parents=True)
    files = [REPO / f"rtl/{m}.sv" for m in CORE] if group in FAIR else [RTL_DIR / f"{m}.sv" for m in RTL] + [REPO / "cache/tb/axi_checker.sv"]
    files += [REPO / "tb/bus_checker.sv", *sorted((REPO / "cache/formal").glob("*.sv"))]
    for f in files:
        shutil.copyfile(f, d / "src" / f.name)
    if group == "fair_btb":
        shutil.copyfile(REPO / "formal/props/btb_oracle.sv", d / "src/rvp_btb.sv")
    if mutant:
        module, old, new, _, _, more = MUTANTS[mutant]
        text = (d / f"src/{module}.sv").read_text()
        for a, b in [(old, new)] if isinstance(old, str) else zip(old, new):
            if text.count(a) != 1:
                raise SystemExit(f"cache_props.py: mutant {mutant}: the text to replace occurs {text.count(a)} times")
            text = text.replace(a, b)
        (d / f"src/{module}.sv").write_text(text)
        mode, k, engine = ("paths", 0, "") if mode == "paths" else ("bmc", MUTANT_DEPTH, BMC)
        macros += "".join(f" -D{m}" for m in ["PROPS_ONE_RESET", *more] if m not in macros)
    t = time.time()
    if mode == "paths":
        return paths(d, shape), "31", time.time() - t
    (d / "run.sby").write_text(
        f"[options]\nmode {'bmc' if mode == 'reach' else mode}\ndepth {k}\n\n[engines]\n{engine}\n\n[script]\n" + script(shape, group, mode, engine, macros, mutant and MUTANTS[mutant][3]) +
        "tee -o assumes.txt select -list t:$check r:FLAVOR=assume %i\n"
        f"tee -o count.txt select -count t:$check r:FLAVOR={'cover' if mode == 'cover' else 'assert'} %i\n\n[files]\n" + "\n".join(f"src/{f.name}" for f in files) + "\n")
    try:
        subprocess.run(["sby", "-f", "run.sby"], cwd=d, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        pass
    secs = time.time() - t
    marker = [m for m in ("PASS", "FAIL", "UNKNOWN", "TIMEOUT", "ERROR") if (d / "run" / m).exists()]
    verdict = marker[0] if len(marker) == 1 else "NO MARKER"
    out = d / "run/src"
    count = re.search(r"(\d+)", (out / "count.txt").read_text()) if (out / "count.txt").exists() else None
    if group not in FAIR and verdict in ("PASS", "FAIL"):
        have = {line.split("/", 1)[1] for line in (out / "assumes.txt").read_text().split()}
        want = set(ASSUMED + [a for m, names in EXTRA.items() if m in macros for a in names])
        if have != want:
            print(f"   {shape}/{group}: other assumptions than expected: {sorted(have ^ want)}")
            verdict = "ASSUMES"
    return verdict, count.group(1) if count else "?", secs


def tell(job):
    r = run(*job)
    print(f"{job[2] or job[1]} {job[0]}: {r[0]}, {r[2]:.0f} s", flush=True)
    return r


def log_of(shape, group, mutant=None):
    d = ROOT / (f"mutants/{mutant}" if mutant else shape) / group
    f = d / ("logfile.txt" if group == "comb" else "run/logfile.txt")
    return f.read_text() if f.exists() else ""


FAILED = re.compile(r"failed assertion \S*?(?:cache_props|core_fair)\.(\S+) at \S+? step (\d+)")
# How many statements the elaborated design holds: assertions, or covers in the group "cover". The first number is that of
# shape w1l2; two ways and four words add as many in every group, but for four about the second way in "data".
COUNTS = {"bus": 137, "coh": 143, "err": 149, "data": 169, "live": 147}
MORE = {"w1l2": 0, "w2l2": 9, "w1l4": 6, "w2l4": 15}
ONCE = {"fair": 6, "fair_btb": 6, "comb": 31, "cover": 29, "new_load": 1, "new_fetch": 1, "retry": 1, "slow_data": 1, "slow_fetch": 1}


def expected(group, shape):
    return ONCE[group] if group in ONCE else COUNTS[group] + MORE[shape] + (4 if group == "data" and shape[1] == "2" else 0)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--shapes", nargs="*", default=list(SHAPES), choices=list(SHAPES))
    ap.add_argument("--groups", nargs="*", default=list(GROUPS), choices=list(GROUPS))
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("JOBS", "2")))
    ap.add_argument("--mutants", action="store_true")
    ap.add_argument("--only", nargs="*", default=list(MUTANTS), choices=list(MUTANTS), help="with --mutants: these faults only")
    ap.add_argument("--save", action="store_true")
    args = ap.parse_args()
    if args.save and not args.mutants and (len(args.shapes) < len(SHAPES) or len(args.groups) < len(GROUPS)):
        raise SystemExit("cache_props.py: --save needs every group and shape")
    if args.save and args.mutants and len(args.only) < len(MUTANTS):
        raise SystemExit("cache_props.py: --save needs every fault")
    if args.save and "RVP_CACHE_DIR" in os.environ:
        raise SystemExit("cache_props.py: --save is for the RTL of the repository")
    trees = lambda: ", ".join(f"{p}/ {provenance.tree(p)}" for p in ("rtl", "tb", "cache/rtl", "cache/tb", "cache/formal"))
    head = trees()
    if args.mutants:
        jobs = [(v[4], group_of(v[3]), m) for m, v in MUTANTS.items() if m in args.only]
        lines = [f"# {'fault':15s} {'group':5s} {'shape':5s} {'result':8s} {'seconds':>7s}  first counterexample"]
    else:
        jobs = [(s, g, None) for g in GROUPS if g in args.groups for s in args.shapes if g not in ONE_SHAPE or s == list(SHAPES)[0]]
        lines = [f"# {'group':10s} {'shape':5s} {'engine':16s} {'k':>3s} {'statements':>10s} {'result':8s} {'seconds':>7s}"]
    with cf.ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(tell, jobs))
    bad = 0
    for (shape, group, mutant), (verdict, count, secs) in zip(jobs, rows):
        log = log_of(shape, group, mutant)
        hit = FAILED.search(log)
        mode, k, engine, _ = GROUPS[group]
        if mutant:
            found = f"{hit.group(1).replace(chr(92), '')} at step {hit.group(2)}" if hit else ""
            if group == "comb" and verdict == "FAIL":
                found = "an output depends on an input"
            ok = verdict == "FAIL" and found != ""
            lines.append(f"  {mutant:15s} {group:5s} {shape:5s} {verdict:8s} {secs:7.0f}  {found or 'none'}")
        else:
            ok = verdict == ("FAIL" if mode == "reach" else "PASS")
            if mode == "reach":                              # a case is reached when its negation fails
                verdict = "REACHED" if ok else "PASS" if verdict == "PASS" else verdict
            if ok and count != str(expected(group, shape)):
                print(f"   {shape}/{group}: {count} statements in the design, {expected(group, shape)} expected")
                ok = False
            lines.append(f"  {group:10s} {shape:5s} {engine:16s} {k:3d} {count:>10s} {verdict:8s} {secs:7.0f}")
            if hit:
                lines[-1] += f"  {hit.group(1).replace(chr(92), '')} at step {hit.group(2)}"
            if mode == "cover":
                steps = {m.group(2): int(m.group(1)) for m in re.finditer(r" Reached cover statement in step (\d+) at \w+: (c_\w+)", log)}
                lines.append("#   first step: " + ", ".join(f"{n} {v}" for n, v in sorted(steps.items(), key=lambda t: t[1])))
        if not ok:
            bad += 1
            for text in sorted(set(re.findall(r"(?:failed assertion|ERROR:|Unreached cover statement at) .*", log)))[:20]:
                print("  ", re.sub(r" at .*/", " at ", text)[:170])
    lines.append(f"# {len(rows)} runs, {len(rows) - bad} as required")
    print("\n".join(lines))
    if args.save and trees() != head:
        raise SystemExit("cache_props.py: a source changed during the runs, nothing saved")
    if args.save:
        what = ["Faults put into copies of the RTL of the caches. Each has to be found by the property that the script names with it, with a",
                f"counterexample from reset within {MUTANT_DEPTH} cycles. No other statement is looked at."] if args.mutants else [
                "Properties of the caches and the AXI4 port alone (cache/formal). Two sets; w: ways, l: words of a line.",
                "PASS: proven without a depth limit, by induction with the stated k; comb is a check of the netlist. In the group cover it means that",
                "every case is reached within k cycles. REACHED: the case was found, at the step named."]
        RESULTS.mkdir(parents=True, exist_ok=True)
        (RESULTS / ("props_mutants.txt" if args.mutants else "props.txt")).write_text(
            "".join(f"# {w}\n" for w in what) + f"# git trees: {head}\n" + "\n".join(lines) + "\n", newline="\n")
    return 1 if bad or not rows else 0


if __name__ == "__main__":
    sys.exit(main())
