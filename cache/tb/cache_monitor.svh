// cache_monitor: looks into both caches while a test runs (docs/cache.md section 8). Included by the
// testbenches, which define `CSYS (the instance of rvp_cache_sys), `CMEM (the memory model), and have
// clk, rst_n, the parameters I_SETS, I_WAYS, D_SETS, D_WAYS, LINE_WORDS and
//   int  mon_every    check the stored lines in every n-th cycle (1: in each)
//   bit  mon_last     check them in this cycle too
//   bit  mon_fail     set when something is wrong
//
// The stored lines:
//   C1  a line that is dirty in the data cache is not valid in the instruction cache
//   C2  a valid line of the instruction cache is what the memory holds
//   C3  so is a valid clean line of the data cache, unless it is on its way to memory
//   C4  dirty lines are valid, and no line is in two ways
//   C5  a line in the write unit is not valid in the instruction cache
//   C6  a line that the instruction cache is reading, unless stale, is neither dirty nor in the write unit
//   C7  a miss replaces an empty way, otherwise the one that was not used last
//   C8  a line leaves a cache only when a miss takes its way, the one that C7 names, and the instruction cache also by
//       an inv for it
//   C9  a hit is answered in the cycle after the request, and the next request is taken in that cycle. The first store to a
//       clean line is answered two cycles later, a load or fetch that missed with the beat of its word, a store that missed
//       with the last beat, and a fetch of a word that has come in already in the cycle after the request. A miss waits for
//       the write unit only if it needs it, and a read address only for the one before it, that of data first
//   C10 a line that has come in is valid in the way that C7 names, unless a beat had an error or an inv came for it
//   C11 the caches send each other a message only for a request that waits: inv for the line of a store, clean for that of
//       a fetch. Write data are offered together with their address
//
// C7 to C11 do not ask whether the data are right. Without them a cache that forgets lines or is slow passes every test.
//
// The situations that are easy to get wrong are counted, so that a run can show that it met them.

localparam int MON_OFF = $clog2(LINE_WORDS);
localparam int MON_II  = $clog2(I_SETS);
localparam int MON_DI  = $clog2(D_SETS);

int   mon_cycle = 0;
logic mon_now;
assign mon_now = rst_n && (mon_last || ((mon_cycle % mon_every) == 0));
always @(posedge clk) mon_cycle <= mon_cycle + 1;

task automatic mon_bad(input string what, input logic [31:0] addr);
  $display("MONITOR: %s, line %h, time %0t", what, addr, $time);
  mon_fail = 1'b1;
endtask

function automatic int mon_widx(input logic [31:0] a);
  mon_widx = `CMEM.widx(a);
endfunction

logic [31:0]       mon_dtag [0:D_WAYS-1][0:D_SETS-1];     // line addresses of the data cache
logic [D_SETS-1:0] mon_dval [0:D_WAYS-1], mon_ddir [0:D_WAYS-1];
logic              mon_out;
logic [31:0]       mon_outl;
assign mon_out  = `CSYS.u_wr.busy_q && `CSYS.u_wr.line_q;
assign mon_outl = {`CSYS.u_wr.addr_q[31:2+MON_OFF], {(2+MON_OFF){1'b0}}};

for (genvar w = 0; w < D_WAYS; w++) begin : g_mon_d
  assign mon_dval[w] = `CSYS.u_dcache.g_way[w].valid_q;
  assign mon_ddir[w] = `CSYS.u_dcache.g_way[w].dirty_q;
  always_comb for (int s = 0; s < D_SETS; s++)
    mon_dtag[w][s] = {`CSYS.u_dcache.g_way[w].u_tag.mem[s], MON_DI'(s), {(2+MON_OFF){1'b0}}};
  always @(posedge clk) if (mon_now) begin
    for (int s = 0; s < D_SETS; s++) begin
      if (mon_ddir[w][s] && !mon_dval[w][s]) mon_bad("C4 dirty and not valid", 32'(s));
      if (mon_dval[w][s] && !mon_ddir[w][s] && !(mon_out && (mon_outl == mon_dtag[w][s])))
        for (int k = 0; k < LINE_WORDS; k++)
          if (`CSYS.u_dcache.g_way[w].u_data.mem[s*LINE_WORDS+k] !== `CMEM.mem[mon_widx(mon_dtag[w][s] + 32'(4*k))])
            mon_bad("C3 a clean line differs from memory", mon_dtag[w][s]);
      if ((w > 0) && mon_dval[w][s] && mon_dval[0][s] && (mon_dtag[w][s] == mon_dtag[0][s])) mon_bad("C4 twice in the data cache", mon_dtag[w][s]);
    end
  end
end

for (genvar w = 0; w < I_WAYS; w++) begin : g_mon_i
  logic [31:0] line;
  always @(posedge clk) if (mon_now) begin
    for (int s = 0; s < I_SETS; s++) if (`CSYS.u_icache.g_way[w].valid_q[s]) begin
      line = {`CSYS.u_icache.g_way[w].u_tag.mem[s], MON_II'(s), {(2+MON_OFF){1'b0}}};
      for (int v = 0; v < D_WAYS; v++)
        if (mon_ddir[v][line[2+MON_OFF +: MON_DI]] && (mon_dtag[v][line[2+MON_OFF +: MON_DI]] == line))
          mon_bad("C1 dirty in the data cache and valid in the instruction cache", line);
      if (mon_out && (mon_outl == line)) mon_bad("C5 on its way to memory and valid in the instruction cache", line);
      for (int k = 0; k < LINE_WORDS; k++)
        if (`CSYS.u_icache.g_way[w].u_data.mem[s*LINE_WORDS+k] !== `CMEM.mem[mon_widx(line + 32'(4*k))])
          mon_bad("C2 an instruction line differs from memory", line);
      if ((w > 0) && `CSYS.u_icache.g_way[0].valid_q[s] && (`CSYS.u_icache.g_way[0].u_tag.mem[s] == line[31 -: 30-MON_OFF-MON_II]))
        mon_bad("C4 twice in the instruction cache", line);
    end
  end
end

logic [31:0] mon_iline;
assign mon_iline = {`CSYS.u_icache.miss_line_q, {(2+MON_OFF){1'b0}}};
always @(posedge clk) if (rst_n && ((int'(`CSYS.u_icache.state_q) == 2) || (int'(`CSYS.u_icache.state_q) == 3)) &&
                          mon_iline[31] && !`CSYS.u_icache.stale_q) begin
  if (mon_out && (mon_outl == mon_iline)) mon_bad("C6 read while on its way to memory", mon_iline);
  for (int v = 0; v < D_WAYS; v++)
    if (mon_ddir[v][mon_iline[2+MON_OFF +: MON_DI]] && (mon_dtag[v][mon_iline[2+MON_OFF +: MON_DI]] == mon_iline))
      mon_bad("C6 read while dirty in the data cache", mon_iline);
end

// The way of the last hit or fill of every set, and from it the way that a miss has to take
logic mon_ivic, mon_dvic;
if (D_WAYS == 2) begin : g_mon_dlru
  logic [D_SETS-1:0] last;
  logic [MON_DI-1:0] s;
  logic              way;
  assign s   = `CSYS.u_dcache.s1_set;
  assign way = (&`CSYS.u_dcache.way_valid) ? !last[s] : `CSYS.u_dcache.way_valid[0];
  always @(posedge clk) if (rst_n) begin
    if ((int'(`CSYS.u_dcache.state_q) == 0) && `CSYS.u_dcache.s1_valid_q && !`CSYS.u_dcache.s1_cln_q && `CSYS.u_dcache.s1_addr_q[31]) begin
      if (|`CSYS.u_dcache.way_match) last[s] <= `CSYS.u_dcache.way_match[1];
      else begin
        mon_dvic <= way;
        if (`CSYS.u_dcache.victim != way) mon_bad("C7 the data cache replaces the wrong way", `CSYS.u_dcache.s1_addr_q);
      end
    end
    if (`CSYS.u_dcache.install) last[s] <= `CSYS.u_dcache.way_q;
  end
end else begin : g_mon_done
  assign mon_dvic = 1'b0;
end
if (I_WAYS == 2) begin : g_mon_ilru
  logic [I_SETS-1:0] last;
  logic [MON_II-1:0] s;
  logic              way;
  assign s   = `CSYS.u_icache.s1_addr_q[2+MON_OFF +: MON_II];
  assign way = (&`CSYS.u_icache.way_valid) ? !last[s] : `CSYS.u_icache.way_valid[0];
  always @(posedge clk) if (rst_n) begin
    if ((int'(`CSYS.u_icache.state_q) == 0) && `CSYS.u_icache.s1_valid_q && `CSYS.u_icache.s1_addr_q[31]) begin
      if (|`CSYS.u_icache.way_match) last[s] <= `CSYS.u_icache.way_match[1];
      else begin
        mon_ivic <= way;
        if (`CSYS.u_icache.victim != way) mon_bad("C7 the instruction cache replaces the wrong way", {`CSYS.u_icache.s1_addr_q, 2'b00});
      end
    end
    if (`CSYS.u_icache.install) last[`CSYS.u_icache.miss_line_q[2+MON_OFF +: MON_II]] <= `CSYS.u_icache.way_q;
  end
end else begin : g_mon_ione
  assign mon_ivic = 1'b0;
end

// C8, and C9 for the hits
logic              mon_ievt, mon_inv, mon_devt;            // what happened in the last cycle: a miss, an inv, a miss
logic [31:0]       mon_iby, mon_invl, mon_dby;             // and for which line
always @(posedge clk) begin
  mon_ievt <= rst_n && `CSYS.u_icache.miss_start && `CSYS.u_icache.s1_addr_q[31];
  mon_iby  <= {`CSYS.u_icache.s1_addr_q[31:2+MON_OFF], {(2+MON_OFF){1'b0}}};
  mon_inv  <= rst_n && `CSYS.u_icache.inv_ack_o;
  mon_invl <= {`CSYS.u_icache.inv_line_i, {(2+MON_OFF){1'b0}}};
  mon_devt <= rst_n && `CSYS.u_dcache.go && `CSYS.u_dcache.s1_addr_q[31] && !`CSYS.u_dcache.s1_cln_q;
  mon_dby  <= {`CSYS.u_dcache.s1_addr_q[31:2+MON_OFF], {(2+MON_OFF){1'b0}}};
end
for (genvar w = 0; w < I_WAYS; w++) begin : g_mon_ikeep
  logic [I_SETS-1:0] was;
  logic [31:0]       line;
  always @(posedge clk) begin
    was <= rst_n ? `CSYS.u_icache.g_way[w].valid_q : '0;
    if (rst_n && ((was & ~`CSYS.u_icache.g_way[w].valid_q) != '0))
      for (int s = 0; s < I_SETS; s++) if (was[s] && !`CSYS.u_icache.g_way[w].valid_q[s]) begin
        line = {`CSYS.u_icache.g_way[w].u_tag.mem[s], MON_II'(s), {(2+MON_OFF){1'b0}}};
        if (!(mon_inv && (mon_invl == line)) && !(mon_ievt && (mon_ivic == 1'(w)) && (mon_iby != line) && (mon_iby[2+MON_OFF +: MON_II] == MON_II'(s))))
          mon_bad("C8 has left the instruction cache without a reason", line);
      end
  end
end
for (genvar w = 0; w < D_WAYS; w++) begin : g_mon_dkeep
  logic [D_SETS-1:0] was;
  always @(posedge clk) begin
    was <= rst_n ? mon_dval[w] : '0;
    if (rst_n && ((was & ~mon_dval[w]) != '0))
      for (int s = 0; s < D_SETS; s++) if (was[s] && !mon_dval[w][s] &&
                                           !(mon_devt && (mon_dvic == 1'(w)) && (mon_dby != mon_dtag[w][s]) && (mon_dby[2+MON_OFF +: MON_DI] == MON_DI'(s))))
        mon_bad("C8 has left the data cache without a reason", mon_dtag[w][s]);
  end
end
always @(posedge clk) if (rst_n) begin
  if (((int'(`CSYS.u_icache.state_q) == 0) || (int'(`CSYS.u_icache.state_q) == 3)) && `CSYS.u_icache.up_q) begin
    if ((int'(`CSYS.u_icache.state_q) == 0) && `CSYS.u_icache.s1_valid_q && `CSYS.u_icache.s1_addr_q[31] && (|`CSYS.u_icache.way_match) && !`CSYS.u_icache.rsp_valid_o)
      mon_bad("C9 a fetch hits and is not answered", {`CSYS.u_icache.s1_addr_q, 2'b00});
    if ((!`CSYS.u_icache.s1_valid_q || `CSYS.u_icache.rsp_valid_o) && !`CSYS.u_icache.inv_rd && !`CSYS.u_icache.req_ready_o)
      mon_bad("C9 the instruction cache could take a fetch and is not ready", 32'd0);
  end
  if ((int'(`CSYS.u_dcache.state_q) == 0) && `CSYS.u_dcache.up_q) begin
    if (`CSYS.u_dcache.s1_valid_q && !`CSYS.u_dcache.s1_cln_q && `CSYS.u_dcache.s1_addr_q[31] && !`CSYS.u_dcache.rsp_valid_o)
      for (int v = 0; v < D_WAYS; v++) if (`CSYS.u_dcache.way_match[v] && (!`CSYS.u_dcache.s1_we_q || mon_ddir[v][`CSYS.u_dcache.s1_set]))
        mon_bad("C9 a load or store hits and is not answered", `CSYS.u_dcache.s1_addr_q);
    if (!`CSYS.u_dcache.cln_valid_i && !(`CSYS.u_dcache.s1_valid_q && `CSYS.u_dcache.s1_cln_q) && !`CSYS.u_dcache.req_ready_o)
      mon_bad("C9 the data cache could take a request and is not ready", 32'd0);
  end
end

// C10, and C9 for what misses. Both follow each read from its request to its last beat, from the pins of the caches.
logic                  mon_ird, mon_irdl, mon_drd, mon_drdl;     // a read is under way; it is one of a line
logic [31:0]           mon_ira, mon_dra;                         // its line
logic                  mon_ibad, mon_iinv, mon_dbad;             // a beat had an error; an inv came for the line
logic                  mon_inew, mon_dnew;                       // the last beat came in the last cycle, and the line is to be kept
logic [LINE_WORDS-1:0] mon_igot;                                 // words that have come without an error
logic [MON_OFF-1:0]    mon_iw;                                   // the word of the next beat
logic                  mon_dfirst;                               // the next beat is the first one
logic [1:0]            mon_probe;                                // one and two cycles after a first store was compared
logic                  mon_ihit, mon_is1;
assign mon_ihit = `CSYS.u_icache.inv_ack_o && ({`CSYS.u_icache.inv_line_i, {(2+MON_OFF){1'b0}}} == mon_ira);
assign mon_is1  = `CSYS.u_icache.s1_valid_q && ({`CSYS.u_icache.s1_addr_q[31:2+MON_OFF], {(2+MON_OFF){1'b0}}} == mon_ira);
always @(posedge clk) begin
  mon_inew  <= rst_n && mon_ird && mon_irdl && `CSYS.u_icache.beat_valid_i && `CSYS.u_icache.beat_last_i && !`CSYS.u_icache.beat_err_i &&
               !mon_ibad && !mon_iinv && !mon_ihit;
  mon_dnew  <= rst_n && mon_drd && mon_drdl && `CSYS.u_dcache.beat_valid_i && `CSYS.u_dcache.beat_last_i && !`CSYS.u_dcache.beat_err_i && !mon_dbad;
  mon_probe <= {mon_probe[0], rst_n && (int'(`CSYS.u_dcache.state_q) == 0) && `CSYS.u_dcache.s1_valid_q && !`CSYS.u_dcache.s1_cln_q &&
                `CSYS.u_dcache.s1_we_q && `CSYS.u_dcache.s1_addr_q[31] && (|`CSYS.u_dcache.way_match) &&
                !(|(`CSYS.u_dcache.way_match & `CSYS.u_dcache.way_dirty))};
  if (!rst_n) begin
    mon_ird   <= 1'b0;
    mon_drd   <= 1'b0;
    mon_probe <= 2'b00;
  end else begin
    if (`CSYS.u_icache.beat_valid_i) begin
      mon_igot[mon_iw] <= !`CSYS.u_icache.beat_err_i;
      mon_iw           <= mon_iw + 1'b1;
      if (`CSYS.u_icache.beat_err_i)  mon_ibad <= 1'b1;
      if (`CSYS.u_icache.beat_last_i) mon_ird  <= 1'b0;
      if (mon_ird && !mon_irdl && `CSYS.u_icache.s1_valid_q && !`CSYS.u_icache.rsp_valid_o)
        mon_bad("C9 an uncached fetch is not answered with its beat", {`CSYS.u_icache.s1_addr_q, 2'b00});
    end
    if (mon_ihit) mon_iinv <= 1'b1;
    if (mon_ird && mon_irdl && !mon_iinv && mon_is1 && !`CSYS.u_icache.rsp_valid_o &&
        (mon_igot[`CSYS.u_icache.s1_addr_q[2 +: MON_OFF]] || (`CSYS.u_icache.beat_valid_i && (mon_iw == `CSYS.u_icache.s1_addr_q[2 +: MON_OFF]))))
      mon_bad("C9 the word of a fetch has come in and it is not answered", {`CSYS.u_icache.s1_addr_q, 2'b00});
    if (`CSYS.u_icache.rd_valid_o && `CSYS.u_icache.rd_ready_i) begin
      mon_ird  <= 1'b1;
      mon_irdl <= `CSYS.u_icache.rd_line_o;
      mon_ira  <= {`CSYS.u_icache.rd_addr_o[31:2+MON_OFF], {(2+MON_OFF){1'b0}}};
      mon_iw   <= `CSYS.u_icache.rd_addr_o[2 +: MON_OFF];
      mon_igot <= '0;
      mon_ibad <= 1'b0;
      mon_iinv <= 1'b0;
    end
    if (`CSYS.u_dcache.beat_valid_i) begin
      mon_dfirst <= 1'b0;
      if (`CSYS.u_dcache.beat_err_i)  mon_dbad <= 1'b1;
      if (`CSYS.u_dcache.beat_last_i) mon_drd  <= 1'b0;
      if (mon_dfirst && !`CSYS.u_dcache.s1_we_q && !`CSYS.u_dcache.rsp_valid_o)
        mon_bad("C9 a load is not answered with its beat", `CSYS.u_dcache.s1_addr_q);
      if (`CSYS.u_dcache.beat_last_i && `CSYS.u_dcache.s1_we_q && !`CSYS.u_dcache.rsp_valid_o)
        mon_bad("C9 a store that missed is not answered with the last beat", `CSYS.u_dcache.s1_addr_q);
    end
    if (`CSYS.u_dcache.rd_valid_o && `CSYS.u_dcache.rd_ready_i) begin
      mon_drd    <= 1'b1;
      mon_drdl   <= `CSYS.u_dcache.rd_line_o;
      mon_dra    <= {`CSYS.u_dcache.rd_addr_o[31:2+MON_OFF], {(2+MON_OFF){1'b0}}};
      mon_dbad   <= 1'b0;
      mon_dfirst <= 1'b1;
    end
    if (mon_probe[1] && !`CSYS.u_dcache.rsp_valid_o) mon_bad("C9 the first store to a clean line takes too long", `CSYS.u_dcache.s1_addr_q);
  end
end
always @(posedge clk) if (rst_n) begin
  if ((int'(`CSYS.u_dcache.state_q) == 2) && !`CSYS.u_dcache.go &&
      !(`CSYS.u_dcache.wr_busy_i && (`CSYS.u_dcache.evict_q || (!`CSYS.u_dcache.s1_addr_q[31] && `CSYS.u_dcache.s1_we_q) ||
                                     (`CSYS.u_dcache.wr_line_i == `CSYS.u_dcache.s1_addr_q[31:2+MON_OFF]))))
    mon_bad("C9 a miss waits for a write unit that it does not need", `CSYS.u_dcache.s1_addr_q);
  if (`CSYS.u_rd.up_q && !`CSYS.u_rd.arvalid_q && ((`CSYS.u_dcache.rd_valid_o && !`CSYS.u_dcache.rd_ready_i) ||
      (`CSYS.u_icache.rd_valid_o && !`CSYS.u_dcache.rd_valid_o && !`CSYS.u_icache.rd_ready_i)))
    mon_bad("C9 a read address waits, and none is before it", 32'd0);
end

// C11, from the pins of the core side: the last request that a cache has taken is the one that it works on
logic        mon_dopen, mon_dwe, mon_fopen, mon_awq;
logic [31:0] mon_da, mon_fa;
always @(posedge clk) if (!rst_n) begin
  mon_dopen <= 1'b0;
  mon_fopen <= 1'b0;
  mon_awq   <= 1'b0;
end else begin
  if (`CSYS.u_dcache.req_valid_i && `CSYS.u_dcache.req_ready_o) begin
    mon_dopen <= 1'b1;
    mon_dwe   <= `CSYS.u_dcache.req_we_i;
    mon_da    <= `CSYS.u_dcache.req_addr_i;
  end else if (`CSYS.u_dcache.rsp_valid_o) mon_dopen <= 1'b0;
  if (`CSYS.u_icache.req_valid_i && `CSYS.u_icache.req_ready_o) begin
    mon_fopen <= 1'b1;
    mon_fa    <= `CSYS.u_icache.req_addr_i;
  end else if (`CSYS.u_icache.rsp_valid_o) mon_fopen <= 1'b0;
  if (`CSYS.u_icache.inv_valid_i && !(mon_dopen && mon_dwe && mon_da[31] && (`CSYS.u_icache.inv_line_i == mon_da[31:2+MON_OFF])))
    mon_bad("C11 inv, and no store waits for it", {`CSYS.u_icache.inv_line_i, {(2+MON_OFF){1'b0}}});
  if (`CSYS.u_dcache.cln_valid_i && !(mon_fopen && mon_fa[31] && (`CSYS.u_dcache.cln_line_i == mon_fa[31:2+MON_OFF])))
    mon_bad("C11 a clean, and no fetch waits for it", {`CSYS.u_dcache.cln_line_i, {(2+MON_OFF){1'b0}}});
  mon_awq <= `CSYS.axi_awvalid_o && !`CSYS.axi_awready_i;
  if (`CSYS.axi_awvalid_o && !mon_awq && !`CSYS.axi_wvalid_o) mon_bad("C11 a write address without its data", `CSYS.axi_awaddr_o);
end
for (genvar w = 0; w < I_WAYS; w++) begin : g_mon_inew
  logic [MON_II-1:0] s;
  assign s = mon_ira[2+MON_OFF +: MON_II];
  always @(posedge clk) if (rst_n && mon_inew && (mon_ivic == 1'(w)) &&
                            !(`CSYS.u_icache.g_way[w].valid_q[s] && (`CSYS.u_icache.g_way[w].u_tag.mem[s] == mon_ira[31 -: 30-MON_OFF-MON_II])))
    mon_bad("C10 the instruction cache has not kept a line", mon_ira);
end
for (genvar w = 0; w < D_WAYS; w++) begin : g_mon_dnew
  logic [MON_DI-1:0] s;
  assign s = mon_dra[2+MON_OFF +: MON_DI];
  always @(posedge clk) if (rst_n && mon_dnew && (mon_dvic == 1'(w)) && !(mon_dval[w][s] && (mon_dtag[w][s] == mon_dra)))
    mon_bad("C10 the data cache has not kept a line", mon_dra);
end

// --- Situations ---------------------------------------------------------------------------------
localparam int MON_N = 30;
int mon_hits [0:MON_N-1];
initial for (int i = 0; i < MON_N; i++) mon_hits[i] = 0;

function automatic string mon_name(input int i);
  case (i)
    0:  mon_name = "inv finds the line in the instruction cache";
    1:  mon_name = "inv during CLEAN for the same line";
    2:  mon_name = "a store refused for an error on its own word";
    3:  mon_name = "inv during FILL for the same line";
    4:  mon_name = "inv in the cycle of the last beat of the line";
    5:  mon_name = "inv holds up a REPLAY";
    6:  mon_name = "fetch of a stale line taken after inv";
    7:  mon_name = "fetch waits for its beat";
    8:  mon_name = "fetch served from a word that came earlier";
    9:  mon_name = "fetch taken with the beat of its word";
    10: mon_name = "fetch taken with the last beat of its line";
    11: mon_name = "fetch of another line waits for the fill";
    12: mon_name = "clean of a dirty line";
    13: mon_name = "clean waits for a line in the write unit";
    14: mon_name = "clean of a clean line";
    15: mon_name = "miss on the line in the write unit";
    16: mon_name = "dirty victim while the write unit is busy";
    17: mon_name = "clean of a dirty line while the write unit is busy";
    18: mon_name = "read of the word written at the same edge";
    19: mon_name = "store refused for an error on another word";
    20: mon_name = "load answered, line not kept";
    21: mon_name = "both caches read at the same time";
    22: mon_name = "beats of both caches mixed";
    23: mon_name = "store merged into a line from memory";
    24: mon_name = "clean waits for a miss of the data cache";
    25: mon_name = "first store to a clean line it had already";
    26: mon_name = "uncached store waits for the write unit";
    27: mon_name = "a beat with an error, then a fetch of its word";
    28: mon_name = "a clean fails and leaves its line dirty";
    default: mon_name = "the write of a victim fails before a waiting clean gets to it";
  endcase
endfunction

// The states by number: LOOKUP 0; CLEAN 1, REQ 2, FILL 3, REPLAY 4; PROBE 1, MISS 2, REQ 3, FILL 4, WAIT 5
logic mon_im, mon_midq;
assign mon_im = `CSYS.u_icache.inv_miss;
`define IC `CSYS.u_icache
`define DC `CSYS.u_dcache
always @(posedge clk) if (rst_n) begin
  if (`IC.inv_cmp_q && (|`IC.way_match))                               mon_hits[0]  <= mon_hits[0] + 1;
  if (mon_im && (int'(`IC.state_q) == 1))                              mon_hits[1]  <= mon_hits[1] + 1;
  if (`DC.beat && `DC.s1_we_q && `DC.first_q && `DC.beat_err_i)        mon_hits[2]  <= mon_hits[2] + 1;
  if (mon_im && (int'(`IC.state_q) == 3))                              mon_hits[3]  <= mon_hits[3] + 1;
  if (mon_im && `IC.fill_last && !`IC.err_q && !`IC.stale_q)           mon_hits[4]  <= mon_hits[4] + 1;
  if (`IC.inv_rd && (int'(`IC.state_q) == 4))                          mon_hits[5]  <= mon_hits[5] + 1;
  if (`IC.take && (int'(`IC.state_q) == 3) && (`IC.stale_q || mon_im) &&
      (`IC.req_addr_i[31:2+MON_OFF] == `IC.miss_line_q))               mon_hits[6]  <= mon_hits[6] + 1;
  if ((int'(`IC.state_q) == 3) && `IC.s1_valid_q && `IC.s1_same && !`IC.rsp_valid_o) mon_hits[7] <= mon_hits[7] + 1;
  if ((int'(`IC.state_q) == 3) && `IC.s1_valid_q && `IC.s1_same && `IC.s1_got_q) mon_hits[8] <= mon_hits[8] + 1;
  if (`IC.take && `IC.beat && !`IC.beat_last_i && (`IC.req_addr_i[31:2] == {`IC.miss_line_q, `IC.word_q})) mon_hits[9] <= mon_hits[9] + 1;
  if (`IC.take && `IC.fill_last && `IC.miss_line_q[31] && (`IC.req_addr_i[31:2+MON_OFF] == `IC.miss_line_q)) mon_hits[10] <= mon_hits[10] + 1;
  if ((int'(`IC.state_q) == 3) && `IC.s1_valid_q && `IC.fill_last && (`IC.s1_addr_q[31:2+MON_OFF] != `IC.miss_line_q)) mon_hits[11] <= mon_hits[11] + 1;
  if (`DC.go && `DC.s1_cln_q)                                          mon_hits[12] <= mon_hits[12] + 1;
  if ((int'(`DC.state_q) == 0) && `DC.s1_valid_q && `DC.s1_cln_q && !(`DC.hit && `DC.hit_dirty) && `DC.s1_line_out) mon_hits[13] <= mon_hits[13] + 1;
  if ((int'(`DC.state_q) == 0) && `DC.s1_valid_q && `DC.s1_cln_q && `DC.hit && !`DC.hit_dirty) mon_hits[14] <= mon_hits[14] + 1;
  if ((int'(`DC.state_q) == 2) && !`DC.s1_cln_q && `DC.s1_addr_q[31] && `DC.s1_line_out) mon_hits[15] <= mon_hits[15] + 1;
  if ((int'(`DC.state_q) == 2) && !`DC.s1_cln_q && `DC.evict_q && `DC.wr_busy_i) mon_hits[16] <= mon_hits[16] + 1;
  if ((int'(`DC.state_q) == 2) && `DC.s1_cln_q && `DC.wr_busy_i)       mon_hits[17] <= mon_hits[17] + 1;
  if (`DC.take && `DC.store_now && (`DC.req_addr_i[31:2] == `DC.s1_addr_q[31:2])) mon_hits[18] <= mon_hits[18] + 1;
  if (`DC.beat && `DC.s1_we_q && `DC.beat_last_i && `DC.err_q && !`DC.beat_err_i) mon_hits[19] <= mon_hits[19] + 1;
  if (`DC.beat && !`DC.s1_we_q && `DC.s1_addr_q[31] && `DC.beat_last_i && (`DC.err_q || `DC.beat_err_i)) mon_hits[20] <= mon_hits[20] + 1;
  if ((int'(`IC.state_q) == 3) && (int'(`DC.state_q) == 4))            mon_hits[21] <= mon_hits[21] + 1;
  if (`IC.beat && !`IC.beat_last_i)      mon_midq <= 1'b1;
  else if (`IC.beat && `IC.beat_last_i)  mon_midq <= 1'b0;
  if (mon_midq && `DC.beat)                                            mon_hits[22] <= mon_hits[22] + 1;
  if (`DC.install && `DC.s1_we_q)                                          mon_hits[23] <= mon_hits[23] + 1;
  if (`DC.cln_valid_i && !`DC.s1_cln_q && (int'(`DC.state_q) == 4))    mon_hits[24] <= mon_hits[24] + 1;
  if ((int'(`DC.state_q) == 1) && `DC.inv_ack_i)                       mon_hits[25] <= mon_hits[25] + 1;
  if ((int'(`DC.state_q) == 2) && !`DC.s1_addr_q[31] && `DC.s1_we_q && `DC.wr_busy_i) mon_hits[26] <= mon_hits[26] + 1;
  if ((int'(`IC.state_q) == 3) && `IC.s1_valid_q && `IC.s1_same && `IC.fill_last && !`IC.rsp_valid_o) mon_hits[27] <= mon_hits[27] + 1;
  if ((int'(`DC.state_q) == 5) && `DC.s1_cln_q && `DC.evict_q && `DC.wr_done_i && `DC.wr_err_i) mon_hits[28] <= mon_hits[28] + 1;
  if (`DC.wr_done_i && `DC.wr_err_i && `DC.cln_valid_i && (`DC.cln_line_i == `DC.wr_line_i) && !`DC.cln_ack_o) mon_hits[29] <= mon_hits[29] + 1;
end else mon_midq <= 1'b0;
`undef IC
`undef DC

task automatic mon_report(input bit names);
  int zero;
  zero = 0;
  for (int i = 0; i < MON_N; i++) begin
    if (names) $display("SITUATION %0d %0d %s", i, mon_hits[i], mon_name(i));
    if (mon_hits[i] == 0) zero++;
  end
  $display("TB situations: %0d of %0d met", MON_N - zero, MON_N);
endtask
