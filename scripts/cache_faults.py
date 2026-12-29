#!/usr/bin/env python3
"""Seeded faults in the caches against each layer of their tests on its own (docs/cache.md section 8).

  cache_faults.py [--only FAULT...] [--wide] [--keep] [--save]
  cache_faults.py --list

Every fault is one small change in a copy of cache/rtl. Each copy goes through

  alone      random traffic on the caches without the core (cache.py unit)
  random     random programs in lockstep with Spike on rvp_cached_top, until one fails
  programs   a few directed tests and riscv-tests on rvp_cached_top
  rest       only for a fault that nothing else finds: the cycles of two programs in the default shape, the default
             parameters, and the timer test with other addresses (cache.py pace and params)

in one small shape (but for the last) with few seeds, so this is less than `make cache` does. What reported a fault is taken
from the first message of each run that failed: the comparison of data, the checkers on the bus pins, the
look into the stored lines, an assertion in the RTL, the comparison with Spike, or that the run did not end.
If an assertion in the RTL was the most frequent one, the caches run once more without any assertion (row
`without`), which leaves the data and the lines.
The first entry, `none`, is the RTL as it is: there every layer has to stay silent.

Some faults cannot be found by these tests, and FAULTS says why. The exit status is non-zero if any other
fault is found by no layer. --wide gives the faults that nothing found to the first two layers again, in
every shape. Results stay below $RVP_WORK/cache-faults; --keep takes those that belong to the same sources
instead of running again, so the campaign can be done in parts. --save writes results/cache/faults.txt.
JOBS is the number of parallel jobs. Run through scripts/cache_faults.sh.
"""
import argparse
import collections
import concurrent.futures as cf
import hashlib
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

REPO = pathlib.Path(os.environ["RVP_REPO"])
WORK = pathlib.Path(os.environ["RVP_WORK"]) / "cache-faults"
JOBS = int(os.environ.get("JOBS", "4"))
SHAPE = "small"
UNIT_SEEDS = "1:5"                      # with the random bus; one seed with each other timing
RANDOM_SEEDS = ["1:3", "3:9"]           # the second batch only if the first finds nothing
PROGRAMS = r"fence_i$|directed/h(11|12|26)_|directed/h15_exc|rv32ui/(lb|lh|lw|sb|sh|sw)$"
MAX_CYCLES = 400_000                    # of one program
MAX_SECONDS = 180                       # of one simulation; without a fault it takes a few
LAYERS = ["alone", "random", "programs"]
REST = "rest"                           # the last one, for what no other layer finds

# name: (file, what is wrong, old text, new text, why these tests cannot find it or None)
FAULTS = {
    "none": ("", "control, the RTL without a fault", "", "", None),
    # --- The memories
    "ram_no_bypass": (
        "rvp_cache_ram", "a read of the word that is being written returns the old word",
        "sel_q   <= (raddr_i == waddr_i) ? we_i : '0;", "sel_q   <= '0;", None),
    "ram_no_bypass_tag": (
        "rvp_cache_ram", "the same, but only in the tag memories",
        "sel_q   <= (raddr_i == waddr_i) ?", "sel_q   <= ((raddr_i == waddr_i) && (LANES * LANE_W == 32)) ?", None),
    "ram_bypass_lanes": (
        "rvp_cache_ram", "the bypass returns the whole written word, also the lanes that are not written",
        "(raddr_i == waddr_i) ? we_i : '0;", "(raddr_i == waddr_i) ? {LANES{|we_i}} : '0;", None),
    "ram_no_hold": (
        "rvp_cache_ram", "the bypass data do not stay until the next read",
        "    if (re_i) begin\n      array_q <= mem[raddr_i];\n      new_q   <= wdata_i;\n",
        "    new_q <= wdata_i;\n    if (re_i) begin\n      array_q <= mem[raddr_i];\n",
        "equivalent: both caches use what they read in the cycle after the read, and never later"),
    # --- The read channels
    "ar_pulse": (
        "rvp_axi_rd", "ARVALID falls after one cycle, taken or not",
        "if (arready_i) arvalid_q <= 1'b0;", "arvalid_q <= 1'b0;", None),
    "ar_replaced": (
        "rvp_axi_rd", "an address of the data cache replaces a waiting one of the instruction cache",
        "if (arvalid_q) begin", "if (arvalid_q && (id_q || !d_req_valid_i)) begin", None),
    "ar_waits_for_ready": (
        "rvp_axi_rd", "ARVALID waits for ARREADY (rule X2)",
        "assign arvalid_o = arvalid_q;", "assign arvalid_o = arvalid_q && arready_i;",
        None),
    "r_exokay": (
        "rvp_axi_rd", "EXOKAY on a read is an error",
        "err_q  <= rresp_i[1];", "err_q  <= |rresp_i;", None),
    "ar_fetch_first": (
        "rvp_axi_rd", "the read address of the instruction cache goes before that of the data cache",
        ("assign d_req_ready_o = up_q && !arvalid_q;", "assign i_req_ready_o = up_q && !arvalid_q && !d_req_valid_i;", "id_q      <= d_req_valid_i;",
         "line_q    <= d_req_valid_i ? d_req_line_i : i_req_line_i;", "addr_q    <= d_req_valid_i ? d_req_addr_i : i_req_addr_i;",
         "size_q    <= d_req_valid_i ? d_req_size_i : 3'd2;"),
        ("assign d_req_ready_o = up_q && !arvalid_q && !i_req_valid_i;", "assign i_req_ready_o = up_q && !arvalid_q;", "id_q      <= !i_req_valid_i;",
         "line_q    <= i_req_valid_i ? i_req_line_i : d_req_line_i;", "addr_q    <= i_req_valid_i ? i_req_addr_i : d_req_addr_i;",
         "size_q    <= i_req_valid_i ? 3'd2 : d_req_size_i;"), None),
    "ar_line_start": (
        "rvp_axi_rd", "a line is read from its start, not from the word asked for",
        "assign araddr_o  = addr_q;",
        "assign araddr_o  = line_q ? addr_q & ~32'(4 * LINE_WORDS - 1) : addr_q;", None),
    "ar_size": (
        "rvp_axi_rd", "an uncached load always asks for a whole word",
        "size_q    <= d_req_valid_i ? d_req_size_i : 3'd2;", "size_q    <= 3'd2;", None),
    "r_by_last_address": (
        "rvp_axi_rd", "beats go to the cache whose address was sent last, not by RID",
        "rid_q  <= rid_i;", "rid_q  <= id_q;", None),
    "r_only_decerr": (
        "rvp_axi_rd", "SLVERR on a read is not an error",
        "err_q  <= rresp_i[1];", "err_q  <= &rresp_i;", None),
    # --- The write unit
    "aw_id": (
        "rvp_axi_wr", "writes carry the ID of the instruction cache",
        "assign awid_o    = 1'b1;", "assign awid_o    = 1'b0;", None),
    "aw_line_high": (
        "rvp_axi_wr", "the address of a line that is written back has no bits 30 to 22",
        "assign awaddr_o  = addr_q;", "assign awaddr_o  = line_q ? {addr_q[31], 9'd0, addr_q[21:0]} : addr_q;", None),
    "aw_single_mid": (
        "rvp_axi_wr", "the address of an uncached store has no bits 21 to 12",
        "assign awaddr_o  = addr_q;", "assign awaddr_o  = line_q ? addr_q : {addr_q[31:22], 10'd0, addr_q[11:0]};", None),
    "wr_line_high": (
        "rvp_axi_wr", "the write unit names the line it holds without address bits 30 to 22",
        "assign line_o    = addr_q[31:2+OFF_W];", "assign line_o    = {addr_q[31], 9'd0, addr_q[21:2+OFF_W]};", None),
    "wr_sync_reset": (
        "rvp_axi_wr", "the write unit has a synchronous reset",
        "always_ff @(posedge clk_i or negedge rst_ni) begin", "always_ff @(posedge clk_i) begin", None),
    "w_too_early": (
        "rvp_axi_wr", "a line is sent when its first word has come, not its last",
        "if (loaded_q == (OFF_W+1)'(LINE_WORDS - 1)) begin", "if (loaded_q == '0) begin", None),
    "w_ignores_ready": (
        "rvp_axi_wr", "the next write beat follows without WREADY",
        "if (w_q && wready_i) begin", "if (w_q) begin", None),
    "w_last": (
        "rvp_axi_wr", "WLAST one beat early",
        "(beat_q == OFF_W'(LINE_WORDS - 1))", "(beat_q == OFF_W'(LINE_WORDS - 2))", None),
    "w_after_aw": (
        "rvp_axi_wr", "the data of a line wait until the address has been taken",
        "assign wvalid_o  = w_q;", "assign wvalid_o  = w_q && !(aw_q && line_q);", None),
    "w_strobes": (
        "rvp_axi_wr", "an uncached store writes the whole word",
        "assign wstrb_o   = strb_q;", "assign wstrb_o   = 4'b1111;", None),
    "w_order": (
        "rvp_axi_wr", "the words of a victim are kept in the order they come, not by their place in the line",
        "buf_q[word_idx_i] <= word_data_i;", "buf_q[loaded_q[OFF_W-1:0]] <= word_data_i;", None),
    "wr_done_with_data": (
        "rvp_axi_wr", "an uncached store is answered when its data are taken, not with the response",
        "assign done_o    = b_q;", "assign done_o    = b_q || (!line_q && w_q && wready_i);", None),
    "wr_free_with_data": (
        "rvp_axi_wr", "the write unit is free when the last beat is taken, not with the response",
        "if (b_q) busy_q <= 1'b0;", "if (b_q || (w_q && wready_i && last)) busy_q <= 1'b0;", None),
    "wb_err_pulse": (
        "rvp_axi_wr", "wb_err_o does not stay 1",
        "if (b_q && err_q && line_q) line_err_q <= 1'b1;", "line_err_q <= b_q && err_q && line_q;", None),
    # --- The wiring
    "wb_err_some": (
        "rvp_axi_wr", "wb_err_o misses the failed write-backs of every second set",
        "if (b_q && err_q && line_q) line_err_q <= 1'b1;", "if (b_q && err_q && line_q && addr_q[2+OFF_W]) line_err_q <= 1'b1;", None),
    "sys_inv_line": (
        "rvp_cache_sys", "inv arrives with the line of the clean",
        ".inv_line_i  (inv_line),", ".inv_line_i  (cln_line),", None),
    "sys_clean_err": (
        "rvp_cache_sys", "the instruction cache is not told that a line could not be written back",
        ".cln_err_i   (cln_err),", ".cln_err_i   (1'b0),", None),
    "sys_ar_after_aw": (
        "rvp_cache_sys", "a read address of the data cache waits while a write address has not been taken",
        (".rd_ready_i     (d_rd_ready),", ".d_req_valid_i (d_rd_valid),"),
        (".rd_ready_i     (d_rd_ready && !axi_awvalid_o),", ".d_req_valid_i (d_rd_valid && !axi_awvalid_o),"), None),
    "sys_sticky_err": (
        "rvp_cache_sys", "the data cache sees wb_err_o in place of the error of this write",
        ".wr_err_i       (wr_err)", ".wr_err_i       (wb_err_o)", None),
    "top_reset": (
        "rvp_cached_top", "the caches use the reset pad, not the synchronised reset",
        ".rst_ni(rst_sync_no),", ".rst_ni(rst_ni),",
        None),
    "top_wb_err": (
        "rvp_cached_top", "the pin wb_err_o is always 0",
        ("    .wb_err_o,\n", "endmodule"), ("    .wb_err_o(),\n", "  assign wb_err_o = 1'b0;\nendmodule"), None),
    "top_strobes": (
        "rvp_cached_top", "every store writes the whole word",
        ".dmem_req_strb_i(dmem_req_strb),", ".dmem_req_strb_i(dmem_req_strb | {4{dmem_req_we}}),", None),
    "top_fetch_err": (
        "rvp_cached_top", "the core sees the error of the data side on a fetch",
        ".imem_rsp_err_i(imem_rsp_err),", ".imem_rsp_err_i(dmem_rsp_err),", None),
    "top_timer_base": (
        "rvp_cached_top", "the upper four bits of TIMER_BASE do not arrive at the core",
        ".TIMER_BASE (TIMER_BASE)", ".TIMER_BASE (TIMER_BASE & 32'h0FFF_FFFF)", None),
    "top_default_sets": (
        "rvp_cached_top", "without parameters the data cache has 32 sets",
        "parameter int unsigned D_SETS      = 64,", "parameter int unsigned D_SETS      = 32,", None),
    "top_ways": (
        "rvp_cached_top", "the data cache has the ways of the instruction cache",
        ".D_WAYS    (D_WAYS),", ".D_WAYS    (I_WAYS),",
        "not in this shape, where both have two ways; a shape in which they differ shows it"),
    # --- The instruction cache
    "ic_short_tag": (
        "rvp_icache", "address bits 27 to 22 are not compared",
        "(tag == cmp_tag);", "(((tag ^ cmp_tag) & ~(TAG_W'(63) << (TAG_W - 10))) == '0);", None),
    "ic_tag_mid": (
        "rvp_icache", "address bits 21 to 16 are not compared",
        "(tag == cmp_tag);", "(((tag ^ cmp_tag) & ~(TAG_W'(63) << (TAG_W - 16))) == '0);", None),
    "ic_stored_tag_high": (
        "rvp_icache", "the tag of a line is stored without address bits 30 to 22",
        ".wdata_i(miss_line_q[31 -: TAG_W])", ".wdata_i(miss_line_q[31 -: TAG_W] & ~(TAG_W'(511) << (TAG_W - 10)))", None),
    "ic_same_mid": (
        "rvp_icache", "a fetch is served from the line that is coming in although address bits 21 to 16 differ",
        "(s1_addr_q[31:LO] == miss_line_q) && !stale_q;",
        "(((s1_addr_q[31:LO] ^ miss_line_q) & ~((32-LO)'(63) << (16 - LO))) == '0) && !stale_q;", None),
    "ic_half_rate": (
        "rvp_icache", "a fetch is not taken in the cycle of the answer to the one before",
        "&& (!s1_valid_q || rsp_valid_o) &&", "&& !s1_valid_q &&", None),
    "ic_forgets": (
        "rvp_icache", "a line is thrown away at its first hit",
        "if (inv_cmp_q && way_match[w]) ", "if ((inv_cmp_q || ((state_q == LOOKUP) && s1_valid_q)) && way_match[w]) ", None),
    "ic_miss_drops_set": (
        "rvp_icache", "a miss throws away both lines of its set",
        "if (miss_start && s1_addr_q[31] && (victim == 1'(w))) valid_q", "if (miss_start && s1_addr_q[31]) valid_q", None),
    "ic_way1_not_kept": (
        "rvp_icache", "a line that has come into the second way is not kept",
        "assign install     = fill_last && miss_line_q[31]", "assign install     = fill_last && !way_q && miss_line_q[31]", None),
    "ic_stale_served": (
        "rvp_icache", "a stale line is not kept, but still served from",
        "(s1_addr_q[31:LO] == miss_line_q) && !stale_q;", "(s1_addr_q[31:LO] == miss_line_q);", None),
    "ic_inv_last_beat": (
        "rvp_icache", "inv in the cycle of the last beat does not keep the line out",
        "&& !stale_q && !inv_miss;", "&& !stale_q;", None),
    "ic_no_clean": (
        "rvp_icache", "a line is read without a clean",
        "if (s1_addr_q[31]) state_q <= CLEAN;", "if (s1_addr_q[31]) state_q <= REQ;", None),
    "ic_victim_valid": (
        "rvp_icache", "the victim stays valid while the new line comes in",
        "if (miss_start && s1_addr_q[31] && (victim == 1'(w))) valid_q[cmp_set] <= 1'b0;", "", None),
    "ic_got_with_error": (
        "rvp_icache", "a beat with an error counts as a word that has come",
        "got_q[word_q] <= !beat_err_i;", "got_q[word_q] <= 1'b1;", None),
    "ic_last_error": (
        "rvp_icache", "only an error on the last beat keeps a line out",
        "err_q         <= err_q || beat_err_i;", "err_q         <= beat_err_i;", None),
    "ic_replay_inv": (
        "rvp_icache", "REPLAY goes on although inv has the tag memory",
        "default: if (!inv_rd) state_q <= LOOKUP;", "default: state_q <= LOOKUP;", None),
    "ic_ready_inv": (
        "rvp_icache", "a fetch is taken although inv has the tag memory",
        "up_q && !inv_rd && (!s1_valid_q", "up_q && (!s1_valid_q", None),
    "ic_uncached_kept": (
        "rvp_icache", "the word of an uncached fetch is written into the data memory",
        "(beat && miss_line_q[31] && (way_q == 1'(w)))", "(beat && (way_q == 1'(w)))", None),
    "ic_valid_no_reset": (
        "rvp_icache", "the valid bits have no reset",
        "      if (!rst_ni) begin\n        valid_q <= '0;\n      end else begin",
        "      if (!rst_ni) begin\n        valid_q <= valid_q;\n      end else begin", None),
    "ic_lru": (
        "rvp_icache", "a hit marks its own way as the one to replace",
        "hit) lru_q[cmp_set] <= !hit_way;", "hit) lru_q[cmp_set] <= hit_way;", None),
    "ic_victim_choice": (
        "rvp_icache", "a valid line is replaced although the other way is free",
        "!way_valid[0] ? 1'b0 : (!way_valid[1] ? 1'b1 : lru_q[cmp_set]);", "lru_q[cmp_set];", None),
    "ic_hang": (
        "rvp_icache", "a line whose last beat comes together with its own inv is never finished",
        "FILL: if (fill_last) begin", "FILL: if (fill_last && !inv_miss) begin", None),
    "ic_got_same_cycle": (
        "rvp_icache", "a fetch taken with the beat of its word misses it and waits for the whole line",
        "s1_got_q   <= got_q[req_addr_i[2 +: OFF_W]] ||\n"
        "                      (beat && !beat_err_i && (word_q == req_addr_i[2 +: OFF_W]));",
        "s1_got_q   <= got_q[req_addr_i[2 +: OFF_W]];", None),
    "ic_stale_in_clean": (
        "rvp_icache", "inv also marks a read as stale that has not begun",
        "if (inv_miss && (state_q == FILL)) stale_q", "if (inv_miss) stale_q", None),
    # --- The data cache
    "dc_short_tag": (
        "rvp_dcache", "address bits 30 and 29 are not compared",
        "(way_tag[w] == s1_tag);", "(((way_tag[w] ^ s1_tag) & ~(TAG_W'(3) << (TAG_W - 3))) == '0);", None),
    "dc_tag_mid": (
        "rvp_dcache", "address bits 21 to 16 are not compared",
        "(way_tag[w] == s1_tag);", "(((way_tag[w] ^ s1_tag) & ~(TAG_W'(63) << (TAG_W - 16))) == '0);", None),
    "dc_half_rate": (
        "rvp_dcache", "a request is not taken in the cycle of the answer to the one before",
        "&& !cln_valid_i && !(s1_valid_q && s1_cln_q);", "&& !cln_valid_i && !s1_valid_q;", None),
    "dc_no_probe": (
        "rvp_dcache", "a store to a clean line is done at once, without inv",
        "hit && (!s1_we_q || hit_dirty);", "hit;", None),
    "dc_no_inv_on_miss": (
        "rvp_dcache", "a store that misses sends no inv",
        "inv_pend_q <= !s1_cln_q && s1_we_q && s1_addr_q[31];", "inv_pend_q <= !s1_cln_q && s1_we_q && hit;", None),
    "dc_clean_wr_unit": (
        "rvp_dcache", "a clean does not see that the line is still in the write unit",
        "!(hit && hit_dirty) && !s1_line_out;", "!(hit && hit_dirty);", None),
    "dc_miss_wr_unit": (
        "rvp_dcache", "a miss does not see that its line is still in the write unit",
        "(wr_busy_i && (to_wr || s1_line_out));", "(wr_busy_i && to_wr);", None),
    "dc_second_victim": (
        "rvp_dcache", "a second dirty victim does not wait for the write unit",
        "(wr_busy_i && (to_wr || s1_line_out));", "(wr_busy_i && s1_line_out);", None),
    "dc_clean_dirty": (
        "rvp_dcache", "a cleaned line stays dirty",
        "if ((state_q == WAIT) && s1_cln_q && evict_q && mine && wr_done_i && !wr_err_i) dirty_q[s1_set] <= 1'b0;", "", None),
    "dc_clean_at_send": (
        "rvp_dcache", "a cleaned line counts as clean although memory has refused it (docs/bugs.md, entry 20)",
        "&& mine && wr_done_i && !wr_err_i) dirty_q", "&& mine && wr_done_i) dirty_q", None),
    "dc_lost_error": (
        "rvp_dcache", "a clean does not hear of the failed write of a victim (docs/bugs.md, entry 21)",
        "assign cln_err_o   = rsp_err_o || cln_lost_q;", "assign cln_err_o   = rsp_err_o;", None),
    "dc_clean_other_line": (
        "rvp_dcache", "a clean that misses takes the dirty bit of the way that would be replaced for its own",
        "s1_addr_q[31] && (hit || !s1_cln_q) && way_valid", "s1_addr_q[31] && way_valid", None),
    "dc_copy_order": (
        "rvp_dcache", "the victim is copied from its first word, not from the word asked for",
        "copy_word_q <= word_q;", "copy_word_q <= '0;", None),
    "dc_victim_address": (
        "rvp_dcache", "a victim is written to the address of the new line",
        "{vic_tag_q, s1_set, {LO{1'b0}}}", "{s1_tag, s1_set, {LO{1'b0}}}", None),
    "dc_filled_clean": (
        "rvp_dcache", "the line of a store that missed is not marked dirty",
        "dirty_q[s1_set] <= s1_we_q;", "dirty_q[s1_set] <= 1'b0;", None),
    "dc_merge_lanes": (
        "rvp_dcache", "a store that missed replaces the whole word, not its bytes",
        "if (s1_we_q && first_q && s1_strb_q[i])", "if (s1_we_q && first_q)", None),
    "dc_store_both_ways": (
        "rvp_dcache", "a store is written into both ways",
        "if (store_now && (store_way == 1'(w)))    we", "if (store_now)    we", None),
    "dc_store_error": (
        "rvp_dcache", "a store hears only of an error on the last beat of its line, and is lost silently after one on another",
        "rsp_err_o = err_q || beat_err_i;", "rsp_err_o = beat_err_i;", None),
    "dc_error_kept": (
        "rvp_dcache", "a line is kept if only its last beat has an error",
        "s1_addr_q[31] && !err_q && !beat_err_i;", "s1_addr_q[31] && !err_q;", None),
    "dc_uncached_line": (
        "rvp_dcache", "an uncached load reads a whole line",
        "assign rd_line_o  = s1_addr_q[31];", "assign rd_line_o  = s1_addr_q[31] || !s1_we_q;", None),
    "dc_uncached_half": (
        "rvp_dcache", "the size of an uncached access to the upper half of a word is a byte",
        "4'b0011, 4'b1100: s1_size = 3'd1;", "4'b0011:          s1_size = 3'd1;", None),
    "dc_clean_over_s1": (
        "rvp_dcache", "a clean is taken over a request that has not been answered",
        "(!s1_valid_q || (s1_done && !s1_cln_q));", "(!s1_valid_q || !s1_cln_q);", None),
    "dc_ready_with_clean": (
        "rvp_dcache", "ready is 1 in the cycle in which a clean is taken",
        "(state_q == LOOKUP) && !cln_valid_i && !(s1_valid_q", "(state_q == LOOKUP) && !(s1_valid_q", None),
    "dc_ready_in_reset": (
        "rvp_dcache", "ready is 1 during reset",
        "assign req_ready_o = up_q && (state_q", "assign req_ready_o = (state_q",
        None),
    "dc_probe_way": (
        "rvp_dcache", "a first store writes to the way of the comparison, not to the one kept from it",
        "(state_q == PROBE) ? way_q : hit_way;", "hit_way;",
        "equivalent: nothing changes the comparison during PROBE"),
    "dc_clean_drops": (
        "rvp_dcache", "a cleaned line does not stay valid, and is lost if memory refuses it",
        "if (go && mine && s1_addr_q[31] && !s1_cln_q) begin ", "if (go && mine && s1_addr_q[31]) begin ", None),
    "dc_miss_drops_clean": (
        "rvp_dcache", "a miss throws away the other line of its set too if it is clean",
        "if (go && mine && s1_addr_q[31] && !s1_cln_q) begin ", "if (go && (mine || !dirty_q[s1_set]) && s1_addr_q[31] && !s1_cln_q) begin ", None),
    "dc_load_not_kept": (
        "rvp_dcache", "a line that a load has read is not kept",
        "assign install = beat && beat_last_i && s1_addr_q[31]", "assign install = beat && beat_last_i && s1_we_q && s1_addr_q[31]", None),
    "dc_probe_slow": (
        "rvp_dcache", "the first store to a clean line is answered one cycle after the answer to inv",
        ("PROBE: s1_done = inv_ack_i;", "PROBE: if (inv_ack_i) state_q"), ("PROBE: s1_done = !inv_pend_q;", "PROBE: if (!inv_pend_q) state_q"), None),
    "dc_load_late": (
        "rvp_dcache", "a load that missed is answered with the last beat of its line, not with the first",
        ("  logic              first_q; ", "rsp_rdata_o = beat_data_i;", "s1_done   = beat && s1_valid_q;", "          rsp_err_o = beat_err_i;",
         "        first_q <= 1'b0;\n      end\n", "      first_q       <= 1'b0;\n"),
        ("  logic [32:0]       late_q;\n  logic              first_q; ", "rsp_rdata_o = first_q ? beat_data_i : late_q[31:0];",
         "s1_done   = beat && s1_valid_q && beat_last_i;", "          rsp_err_o = first_q ? beat_err_i : late_q[32];",
         "        first_q <= 1'b0;\n        if (first_q) late_q <= {beat_err_i, beat_data_i};\n      end\n",
         "      first_q       <= 1'b0;\n      late_q        <= '0;\n"), None),
    "dc_inv_high": (
        "rvp_dcache", "inv names the line without address bits 30 to 22",
        "assign inv_line_o  = s1_addr_q[31:LO];", "assign inv_line_o  = {1'b1, 9'd0, s1_addr_q[21:LO]};", None),
    "dc_inv_on_load": (
        "rvp_dcache", "a load that misses sends inv too",
        "inv_pend_q <= !s1_cln_q && s1_we_q && s1_addr_q[31];", "inv_pend_q <= !s1_cln_q && s1_addr_q[31];", None),
    "dc_lost_error_other": (
        "rvp_dcache", "a clean hears of the failed write of another line, if that differs only in address bits 30 to 22",
        "cln_valid_i && (cln_line_i == wr_line_i)", "cln_valid_i && (((cln_line_i ^ wr_line_i) & ~((32-LO)'(511) << (22 - LO))) == '0)", None),
    "dc_uncached_waits": (
        "rvp_dcache", "an uncached load waits until the write unit is free",
        "!(wr_busy_i && (to_wr || s1_line_out));", "!(wr_busy_i && (to_wr || s1_line_out || !s1_addr_q[31]));", None),
    "dc_miss_waits": (
        "rvp_dcache", "every miss waits until the write unit is free",
        "!(wr_busy_i && (to_wr || s1_line_out));", "!wr_busy_i;", None),
    "dc_wait_err_garbage": (
        "rvp_dcache", "a clean looks at the error of the write unit also in a cycle without a response",
        "rsp_err_o = wr_done_i && wr_err_i;", "rsp_err_o = wr_err_i;", None),
    "dc_lru": (
        "rvp_dcache", "a hit marks its own way as the one to replace",
        "lru_q[s1_set] <= !hit_way;", "lru_q[s1_set] <= hit_way;", None),
    "dc_victim_choice": (
        "rvp_dcache", "a valid line is replaced although the other way is free",
        "!way_valid[0] ? 1'b0 : (!way_valid[1] ? 1'b1 : lru_q[s1_set]);", "lru_q[s1_set];",
        "equivalent: a line leaves this cache only as a victim, so the replacement bit already names the free way"),
}

# What a first message says about who found the fault, in the order in which they are tried
KINDS = [("assertion in the RTL", r"Assertion failed in \S+\.(u_icache|u_dcache|u_rd|u_wr)\."), ("bus checkers", r"Assertion failed"),
         ("lines", r"^MONITOR"), ("no end", r"has not been answered for|^TB FAIL timeout|^TIMEOUT"),
         ("data", r"^CACHE FAIL|^TB memory"), ("error output", r"^TB a line could not|^TB wb_err_o|no line was refused"), ("Spike", r"MISMATCH"),
         ("program", r"^TB program reported")]
MESSAGE = re.compile("|".join(f"(?:{p})" for _, p in KINDS), re.M)


def layer(name, shapes, seeds, no_assert=False):
    """One layer, in a process of its own, because cache.py takes its folders from the environment."""
    import cache
    import sim
    plain = sim.sh

    def sh(cmd, log, timeout=1800, cwd=None):            # builds take the default time, simulations less
        if timeout == 1800:
            return plain(cmd, log, timeout, cwd)
        return plain([*cmd, *["+verilator+noassert"] * no_assert], log, min(timeout, MAX_SECONDS), cwd)
    sim.sh = sh
    args = argparse.Namespace(shapes=shapes, seeds=seeds)
    if name == "programs":
        return cache.programs(args, PROGRAMS)
    if name == REST:
        return cache.pace(args) | cache.params(args)
    return {"alone": cache.unit, "random": cache.random_programs}[name](args)


def first_message(log):
    text = pathlib.Path(log).read_text(errors="replace") if pathlib.Path(log).exists() else ""
    m = MESSAGE.search(text)
    if not m:
        return "other", "no message"
    line = text[text.rfind("\n", 0, m.start()) + 1:].splitlines()[0]
    kind = next(k for k, p in KINDS if re.search(p, line))
    line = re.sub(r"^\[\d+\] ", "", line)
    line = re.sub(r"%Error: \S+ Assertion failed in (\S+?):? .*|%Error: \S+ Assertion failed in (\S+)", lambda x: "assertion " + (x[1] or x[2]), line)
    return kind, line.strip()[:130]


def run_layer(name, env, d, shapes, seeds=None, no_assert=False):
    """(found, note) of one layer on the copy in d"""
    cmd = [sys.executable, str(pathlib.Path(__file__)), "--run-layer", name, "--shapes", *shapes]
    cmd += (["--seeds", seeds] if seeds else []) + ["--no-assert"] * no_assert
    r = subprocess.run(cmd, env=env, capture_output=True, text=True)
    out = r.stdout
    (d / f"{name}.txt").write_text(out + r.stderr)
    runs = re.search(r"^(?:caches alone|cached_\w+): (\d+) (?:runs|programs).*?(\d+) failed", out, re.M)
    build = re.search(r"building \S+ (\S+) failed, see (\S+)", out + r.stderr)
    if build and "Can't find definition of 'u_data'" in pathlib.Path(build[2]).read_text(errors="replace"):
        return True, f"shape {build[1]}: the testbench does not build, because a way that it looks into is missing"
    if not runs:
        raise SystemExit(f"cache_faults.py: {d.name}: no result of layer {name}, see {d}/{name}.txt")
    pins = re.search(r"^wb_err_o: (\d+) runs", out, re.M)                # the random programs with a refused line
    total = int(runs[1]) + (int(pins[1]) if pins else 0)
    fails = sorted(re.findall(r"^FAIL (\S+): .*\n     log: (\S+)", out, re.M))
    if fails and name == REST:
        return True, "; ".join(f"{n}: {note}" for n, note in re.findall(r"^FAIL (\S+): (.*)", out, re.M))
    if fails:
        firsts = [(n, *first_message(log)) for n, log in fails]
        kinds = collections.Counter(k for _, k, _ in firsts).most_common()
        return True, f"{len(fails)} of {total} runs ({', '.join(f'{k} {n}' for k, n in kinds)}); {firsts[0][0]}: {firsts[0][2]}"
    never = re.findall(r"^SITUATION never met: (.*)", out, re.M)
    if never:
        return True, f"no run failed, but a situation was never met: {'; '.join(never)}"
    if r.returncode:
        raise SystemExit(f"cache_faults.py: {d.name}: layer {name} failed without a failed run, see {d}/{name}.txt")
    return False, f"{total} runs"


def lint(d):
    """The copy has to pass the elaboration; a warning is worth knowing, because cache.py lint reports it."""
    import sim
    import cache
    files = [REPO / "rtl" / f for f in sim.RTL] + [d / "rtl" / f for f in cache.RTL + ["rvp_cached_top.sv"]]
    log = d / "lint.log"
    if not sim.sh(["verilator", "--lint-only", "-Wall", "-Wno-fatal", "--top-module", "rvp_cached_top",
                   *[f"-G{k}={v}" for k, v in cache.SHAPES[SHAPE].items()], *files], log):
        raise SystemExit(f"cache_faults.py: {d.name} does not compile, see {log}")
    return sorted(set(re.findall(r"^%Warning-(\w+)", log.read_text(), re.M)))


def cycles(d):
    """All cycles of the programs of the last layer"""
    texts = (f.read_text(errors="replace") for f in (d / "cache/programs").glob("*/*.log"))
    return sum(int(n) for t in texts for n in re.findall(r"^TB PASS cycles=(\d+)", t, re.M))


def sources(name, wide):
    """A result belongs to these files, this fault and these settings."""
    h = hashlib.sha256(repr((FAULTS[name], SHAPE, UNIT_SEEDS, RANDOM_SEEDS, PROGRAMS, MAX_CYCLES, wide)).encode())
    for folder in ("cache/rtl", "cache/tb", "rtl", "tb", "sw"):
        for f in sorted(p for p in (REPO / folder).rglob("*") if p.is_file()):
            h.update(f.read_bytes())
    for f in ("cache.py", "sim.py", "gen_random.py"):
        h.update((REPO / "scripts" / f).read_bytes())
    return h.hexdigest()[:16]


def one(name, wide, keep):
    """Runs one fault; returns (number of layers that found it, text)."""
    module, what, old, new, reason = FAULTS[name]
    d, stored = WORK / name, WORK / "results" / f"{name}.txt"
    key = sources(name, wide)
    if keep and stored.exists():
        head, block = stored.read_text().split("\n", 1)
        if head == key:
            return len(re.findall(r"^    .{11} found    ", block, re.M)), block
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(REPO / "cache/rtl", d / "rtl")
    if module:
        f = d / "rtl" / f"{module}.sv"
        code = f.read_text(encoding="utf-8")
        for a, b in [(old, new)] if isinstance(old, str) else zip(old, new):
            if code.count(a) != 1:
                raise SystemExit(f"cache_faults.py: {name}: the text to replace occurs {code.count(a)} times")
            code = code.replace(a, b)
        f.write_text(code, encoding="utf-8")
    warnings = lint(d)
    # Compiled files that a fault does not change come from ccache, if the machine has it.
    env = {**os.environ, "RVP_CACHE_DIR": str(d / "rtl"), "RVP_WORK": str(d), "RVP_FAULT_CYCLES": str(MAX_CYCLES), "JOBS": "2",
           "CCACHE_DIR": str(WORK / "ccache"), "CCACHE_BASEDIR": str(WORK), "CCACHE_NOHASHDIR": "1"}
    rows, found = [], 0

    def row(label, hit, note, t):
        rows.append(f"    {label:11s} {'found    ' if hit else 'not found'}  {note}  [{time.time() - t:.0f} s]")
    for x in LAYERS:
        t = time.time()
        if x == "alone" and module == "rvp_cached_top":
            rows.append(f"    {x:11s} not in it")
            continue
        hit, note = False, ""
        for seeds in {"alone": [UNIT_SEEDS], "random": RANDOM_SEEDS, "programs": [None]}[x]:
            hit, note = run_layer(x, env, d, [SHAPE], seeds)
            if hit:
                break
        if x == "random" and not hit:
            note = "8 programs, 3 bus timings"
        if x == "programs" and not hit:
            note += f", {cycles(d)} cycles"
        found += hit
        row(x, hit, note, t)
        if x == "alone" and hit and "(assertion in the RTL" in note:
            t = time.time()
            row("  without", *run_layer(x, env, d, [SHAPE], UNIT_SEEDS, True), t)
    if wide and not found and module:
        import cache
        for x, seeds in (("alone", "1:9"), ("random", "1:9")):
            t = time.time()
            if x == "random" or module != "rvp_cached_top":
                hit, note = run_layer(x, env, d, list(cache.SHAPES), seeds)
                found += hit
                row(f"{x}, all", hit, note, t)
    if not found and module:
        t = time.time()
        hit, note = run_layer(REST, env, d, ["default"])
        found += hit
        row(REST, hit, note if hit else "qsort and rsort take the recorded cycles; parameters", t)
    if warnings:
        rows.append(f"    lint        warns: {', '.join(warnings)}")
    if reason:
        rows.append(f"    expected    {reason}")
    block = "\n".join([f"{name}: {module + ': ' if module else ''}{what}", *rows])
    stored.parent.mkdir(parents=True, exist_ok=True)
    stored.write_text(f"{key}\n{block}")
    for x in ("cache/build", "sim"):                     # the logs stay
        shutil.rmtree(d / x, ignore_errors=True)
    return found, block


def save(blocks, last):
    import provenance
    out = REPO / "results/cache/faults.txt"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(
        "# Written by scripts/cache_faults.py. One fault at a time in a copy of cache/rtl, each layer on its own, shape\n"
        f"# {SHAPE}. alone: random traffic on the caches; random: random programs, seeds 1 to 8, in batches of 2 and 6 until\n"
        "# one fails; programs: directed tests and riscv-tests; rest, only if nothing else found it: the cycles of two programs in\n"
        "# the default shape, and other parameters. In brackets: what the first message of each failed run was.\n"
        "# git ids of the sources: " + ", ".join(f"{p} {provenance.tree(p)}" for p in ("rtl", "tb", "cache/rtl", "cache/tb")) +
        "\n" + "\n".join(blocks) + f"\n{last}\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--only", nargs="+", default=list(FAULTS), choices=list(FAULTS), metavar="FAULT")
    ap.add_argument("--wide", action="store_true")
    ap.add_argument("--keep", action="store_true")
    ap.add_argument("--save", action="store_true")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--run-layer", choices=[*LAYERS, REST], help=argparse.SUPPRESS)
    ap.add_argument("--shapes", nargs="+", help=argparse.SUPPRESS)
    ap.add_argument("--seeds", help=argparse.SUPPRESS)
    ap.add_argument("--no-assert", action="store_true", help=argparse.SUPPRESS)
    args = ap.parse_args()
    if args.run_layer:
        return layer(args.run_layer, args.shapes, args.seeds, args.no_assert)
    if args.list:
        for name, (module, what, *_) in FAULTS.items():
            print(f"{name:20s} {module:15s} {what}")
        return 0
    if args.save and len(args.only) < len(FAULTS):
        raise SystemExit("cache_faults.py: --save needs every fault")
    blocks, missed, silent, alarms = [], [], [], 0
    with cf.ThreadPoolExecutor(max(1, JOBS // 2)) as pool:       # each fault uses two jobs
        for name, (found, block) in zip(args.only, pool.map(lambda n: one(n, args.wide, args.keep), args.only)):
            print(block, flush=True)
            blocks.append(block)
            if name == "none":
                alarms = found
            elif not found:
                (silent if FAULTS[name][4] else missed).append(name)
    faults = len(set(args.only) - {"none"})
    last = (f"cache faults: {faults} faults, {faults - len(missed) - len(silent)} found, {len(silent)} not found for a known reason, "
            f"{len(missed)} not found: {' '.join(missed) or 'none'}; {alarms} alarms without a fault")
    print(last)
    if args.save and not alarms:
        save(blocks, last)
    return 1 if missed or alarms else 0


if __name__ == "__main__":
    sys.exit(main())
