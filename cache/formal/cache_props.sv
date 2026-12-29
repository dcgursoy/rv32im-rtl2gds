// Properties of rvp_cache_sys, the caches and the AXI4 port without the core (docs/cache.md). Read by the
// Yosys front end only and run by scripts/cache_props.sh.
//
// The design is the unmodified RTL with two sets, one or two ways and lines of two or four words. The core
// is replaced by any requests that keep its rules, the memory by any AXI4 subordinate that keeps its own.
//
// Assumed, in every group:
//   - the rules of the core, in the words of tb/bus_checker.sv: P2, P8, at most three fetches and one data
//     access outstanding. The script turns these assertions of the checker into assumptions (they are
//     proven on the core itself, docs/formal.md section 2, group rtl);
//   - fetch addresses are aligned, and the lanes of a data access belong to its address (m_lanes);
//   - the rules of the subordinate (cache/tb/axi_checker.sv with SUB_ASSUME = 1).
// An assumption may only bind what the core and the subordinate decide. One that a wrong output of the design could
// break would remove the very traces that show the fault (docs/bugs.md, entry 24).
//
// Names: p_ is a property; i_ is a statement about the registers that makes the induction close. Both are
// asserted and proven together, nothing with these names is assumed.
//
// Groups, chosen by macro:
//   (always)     the assertions in the RTL, the bus rules, the core-side rules, uncached accesses.
//   PROPS_COH    rule C1 for one arbitrary line, and no line in two ways.
//   PROPS_ERR    answers with an error, against the errors on the bus.
//   PROPS_DATA   the value of one arbitrary word. Reset only in the first cycle. With PROPS_COH.
//   PROPS_LIVE   every request is answered within a number of cycles, on a bus that answers.
//   PROPS_COVER  cases the assumptions have to leave reachable. PROPS_REACH_VALUE and PROPS_REACH_LIVE: deeper
//                ones, each looked for by a run of its own (x_, meant to fail). PROPS_FEW narrows a search.

module cache_props (
  input logic clk_i
);
  localparam int unsigned SETS = 2;
`ifdef CP_TWO_WAYS
  localparam int unsigned WAYS = 2;
`else
  localparam int unsigned WAYS = 1;
`endif
`ifdef CP_FOUR_WORDS
  localparam int unsigned LW = 4;
`else
  localparam int unsigned LW = 2;
`endif
  localparam int unsigned OFF_W = $clog2(LW);
  localparam int unsigned LO    = 2 + OFF_W;             // lowest bit of a line address, here the set
  localparam int unsigned TAG_W = 32 - LO - 1;

  // The states of the two caches
  localparam logic [2:0] D_LOOKUP = 3'd0, D_PROBE = 3'd1, D_MISS = 3'd2, D_REQ = 3'd3, D_FILL = 3'd4, D_WAIT = 3'd5;
  localparam logic [2:0] I_LOOKUP = 3'd0, I_CLEAN = 3'd1, I_REQ = 3'd2, I_FILL = 3'd3, I_REPLAY = 3'd4;

  // --- Free inputs ------------------------------------------------------------------------------
  (* anyseq *) logic        f_valid, m_valid, m_we;
  (* anyseq *) logic [31:2] f_addr;
  (* anyseq *) logic [31:0] m_addr, m_wdata;
  (* anyseq *) logic [3:0]  m_strb;
  (* anyseq *) logic        arready, rvalid, rid, rlast, awready, wready, bvalid, bid;
  (* anyseq *) logic [31:0] rdata;
  (* anyseq *) logic [1:0]  rresp, bresp;

  logic rst_ni;
`ifdef PROPS_ONE_RESET
  assign rst_ni = !$initstate;
`else
  (* anyseq *) logic rst_again;                          // the reset may come back at any time
  assign rst_ni = !$initstate && !rst_again;
`endif

  // --- The design and the two checkers ----------------------------------------------------------
  logic        f_ready, f_rsp, f_rerr, m_ready, m_rsp, m_rerr, wb_err;
  logic [31:0] f_rdata, m_rdata;
  logic        arvalid, arid, rready, awvalid, awid, wvalid, wlast, bready;
  logic [31:0] araddr, awaddr, wdata;
  logic [7:0]  arlen, awlen;
  logic [2:0]  arsize, arprot, awsize, awprot;
  logic [1:0]  arburst, awburst;
  logic [3:0]  arcache, awcache, wstrb;
  logic [7:0]  f_out, m_out;                             // requests transferred and not answered

  rvp_cache_sys #(.I_SETS(SETS), .I_WAYS(WAYS), .D_SETS(SETS), .D_WAYS(WAYS), .LINE_WORDS(LW)) dut (
    .clk_i, .rst_ni,
    .imem_req_valid_i(f_valid), .imem_req_ready_o(f_ready), .imem_req_addr_i({f_addr, 2'b00}),
    .imem_rsp_valid_o(f_rsp), .imem_rsp_rdata_o(f_rdata), .imem_rsp_err_o(f_rerr),
    .dmem_req_valid_i(m_valid), .dmem_req_ready_o(m_ready), .dmem_req_addr_i(m_addr), .dmem_req_we_i(m_we),
    .dmem_req_strb_i(m_strb), .dmem_req_wdata_i(m_wdata),
    .dmem_rsp_valid_o(m_rsp), .dmem_rsp_rdata_o(m_rdata), .dmem_rsp_err_o(m_rerr), .wb_err_o(wb_err),
    .axi_arvalid_o(arvalid), .axi_arready_i(arready), .axi_arid_o(arid), .axi_araddr_o(araddr), .axi_arlen_o(arlen),
    .axi_arsize_o(arsize), .axi_arburst_o(arburst), .axi_arcache_o(arcache), .axi_arprot_o(arprot),
    .axi_rvalid_i(rvalid), .axi_rready_o(rready), .axi_rid_i(rid), .axi_rdata_i(rdata), .axi_rresp_i(rresp), .axi_rlast_i(rlast),
    .axi_awvalid_o(awvalid), .axi_awready_i(awready), .axi_awid_o(awid), .axi_awaddr_o(awaddr), .axi_awlen_o(awlen),
    .axi_awsize_o(awsize), .axi_awburst_o(awburst), .axi_awcache_o(awcache), .axi_awprot_o(awprot),
    .axi_wvalid_o(wvalid), .axi_wready_i(wready), .axi_wdata_o(wdata), .axi_wstrb_o(wstrb), .axi_wlast_o(wlast),
    .axi_bvalid_i(bvalid), .axi_bready_o(bready), .axi_bid_i(bid), .axi_bresp_i(bresp));

  axi_checker #(.LINE_WORDS(LW), .SUB_ASSUME(1'b1)) u_axi (
    .clk_i, .rst_ni,
    .arvalid_i(arvalid), .arready_i(arready), .arid_i(arid), .araddr_i(araddr), .arlen_i(arlen), .arsize_i(arsize),
    .arburst_i(arburst), .arcache_i(arcache), .arprot_i(arprot),
    .rvalid_i(rvalid), .rready_i(rready), .rid_i(rid), .rdata_i(rdata), .rresp_i(rresp), .rlast_i(rlast),
    .awvalid_i(awvalid), .awready_i(awready), .awid_i(awid), .awaddr_i(awaddr), .awlen_i(awlen), .awsize_i(awsize),
    .awburst_i(awburst), .awcache_i(awcache), .awprot_i(awprot),
    .wvalid_i(wvalid), .wready_i(wready), .wdata_i(wdata), .wstrb_i(wstrb), .wlast_i(wlast),
    .bvalid_i(bvalid), .bready_i(bready), .bid_i(bid), .bresp_i(bresp));

  // P4, P5 and P8 of the caches are assertions, P2, P8 and the limits of the core become assumptions.
  bus_checker #(.MAX_OUT(3), .PAYLOAD_W(32)) u_fchk (
    .clk_i, .rst_ni, .req_valid_i(f_valid), .req_ready_i(f_ready), .req_payload_i({f_addr, 2'b00}),
    .rsp_valid_i(f_rsp), .outstanding_o(f_out));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69)) u_mchk (
    .clk_i, .rst_ni, .req_valid_i(m_valid), .req_ready_i(m_ready), .req_payload_i({m_addr, m_we, m_strb, m_wdata}),
    .rsp_valid_i(m_rsp), .outstanding_o(m_out));

  function automatic logic lanes_ok(input logic [1:0] a, input logic [3:0] strb);
    case (strb)
      4'b0001, 4'b0011, 4'b1111: lanes_ok = (a == 2'd0);
      4'b0010:                   lanes_ok = (a == 2'd1);
      4'b0100, 4'b1100:          lanes_ok = (a == 2'd2);
      4'b1000:                   lanes_ok = (a == 2'd3);
      default:                   lanes_ok = 1'b0;
    endcase
  endfunction
  function automatic logic [3:0] lanes(input logic [1:0] a, input logic [2:0] size);
    case (size)
      3'd0:    lanes = 4'b0001 << a;
      3'd1:    lanes = a[1] ? 4'b1100 : 4'b0011;
      default: lanes = 4'b1111;
    endcase
  endfunction
  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] data, input logic [3:0] strb);
    merge = {strb[3] ? data[31:24] : old[31:24], strb[2] ? data[23:16] : old[23:16],
             strb[1] ? data[15:8] : old[15:8], strb[0] ? data[7:0] : old[7:0]};
  endfunction

  always @(posedge clk_i) begin
    if (rst_ni) m_lanes: assume (!m_valid || lanes_ok(m_addr[1:0], m_strb));
  end

  // --- The requests as the pins show them -------------------------------------------------------
  logic        f_take, m_take, ar_hs, r_hs, aw_hs, w_hs, b_hs;
  logic [31:2] fq_addr;                                  // the last fetch transferred
  logic [31:0] mq_addr, mq_wdata;                        // the last data access transferred
  logic        mq_we;
  logic [3:0]  mq_strb;
  logic [1:0]  n_ar, n_aw, n_w;                          // single transfers since then, up to 3
  logic [1:0]  n_fr;                                     // single reads for the fetch since it was transferred, up to 3

  assign f_take = f_valid && f_ready;
  assign m_take = m_valid && m_ready;
  assign ar_hs  = arvalid && arready;
  assign r_hs   = rvalid && rready;
  assign aw_hs  = awvalid && awready;
  assign w_hs   = wvalid && wready;
  assign b_hs   = bvalid && bready;

`include "cache_views.sv"

  logic [31:0] e_waddr_q, wr_addr;                       // the write whose data beats are being sent
  logic        e_wline_q, wr_line;
  assign wr_addr = k_aw_open ? e_waddr_q : awaddr;
  assign wr_line = k_aw_open ? e_wline_q : (awlen != 8'd0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fq_addr <= '0;
      {mq_addr, mq_wdata, mq_we, mq_strb} <= '0;
      {n_ar, n_aw, n_w, n_fr} <= '0;
      e_waddr_q <= '0;
      e_wline_q <= 1'b0;
    end else begin
      if (ar_hs && !arid && (arlen == 8'd0) && (n_fr != 2'd3)) n_fr <= n_fr + 2'd1;
      if (f_take) {fq_addr, n_fr} <= {f_addr, 2'd0};
      if (ar_hs && arid && (arlen == 8'd0) && (n_ar != 2'd3)) n_ar <= n_ar + 2'd1;
      if (aw_hs && (awlen == 8'd0) && (n_aw != 2'd3))         n_aw <= n_aw + 2'd1;
      if (w_hs && !wr_line && (n_w != 2'd3))                  n_w  <= n_w + 2'd1;
      if (m_take) begin
        {mq_addr, mq_wdata, mq_we, mq_strb} <= {m_addr, m_wdata, m_we, m_strb};
        {n_ar, n_aw, n_w} <= '0;
      end
      if (aw_hs) begin
        e_waddr_q <= awaddr;
        e_wline_q <= (awlen != 8'd0);
      end
    end
  end

  logic [31:0] e_ra0_q, e_ra1_q;                         // the reads under way: address, line, size
  logic        e_rl0_q, e_rl1_q;
  logic [2:0]  e_rz1_q;
  logic [31:2] r_word;                                   // the word of a read beat
  assign r_word = rid ? (e_rl1_q ? {e_ra1_q[31:LO], e_ra1_q[2 +: OFF_W] + OFF_W'(8'(LW - 1) - k_left1)} : e_ra1_q[31:2])
                      : (e_rl0_q ? {e_ra0_q[31:LO], e_ra0_q[2 +: OFF_W] + OFF_W'(8'(LW - 1) - k_left0)} : e_ra0_q[31:2]);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {e_ra0_q, e_ra1_q, e_rl0_q, e_rl1_q, e_rz1_q} <= '0;
    end else begin
      if (ar_hs && !arid) {e_ra0_q, e_rl0_q} <= {araddr, arlen != 8'd0};
      if (ar_hs && arid)  {e_ra1_q, e_rl1_q, e_rz1_q} <= {araddr, arlen != 8'd0, arsize};
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      // One at a time
      p_one_fetch: assert (f_out <= 8'd1);
      p_one_data:  assert (m_out <= 8'd1);
      // Rule X2, as far as a trace can show it: the write data are offered together with the address, not after its handshake.
      p_x2_w:      assert (!awvalid || wvalid || k_wdone);
      // Uncached accesses: each reaches the bus once, as the instruction asked for it, and nothing else does.
      p_dev_ar:    assert (!(arvalid && arid && (arlen == 8'd0)) ||
                           ((m_out == 8'd1) && !mq_we && (araddr == mq_addr) && (lanes(araddr[1:0], arsize) == mq_strb) && (n_ar == 2'd0)));
      p_dev_aw:    assert (!(awvalid && (awlen == 8'd0)) || ((m_out == 8'd1) && mq_we && (awaddr == mq_addr) &&
                                                             (lanes(awaddr[1:0], awsize) == mq_strb) && (n_aw == 2'd0)));
      p_dev_w:     assert (!(wvalid && !wr_line) || ((m_out == 8'd1) && mq_we && (wstrb == mq_strb) && (wdata == mq_wdata) &&
                           (n_w == 2'd0)));
      p_dev_once:  assert (!(m_rsp && !mq_addr[31]) || (mq_we ? ((n_aw == 2'd1) && (n_w == 2'd1) && (n_ar == 2'd0)) :
                                                                ((n_aw == 2'd0) && (n_w == 2'd0) && (n_ar == 2'd1))));
      p_dev_none:  assert (!(m_rsp && mq_addr[31]) || ((n_aw == 2'd0) && (n_w == 2'd0) && (n_ar == 2'd0)));
      // A line is read only for the request that waits, starting with its word; so is a word fetched.
      p_line_ar:   assert (!(arvalid && arid && (arlen != 8'd0)) || ((m_out == 8'd1) && (araddr[31:2] == mq_addr[31:2])));
      p_fetch_ar:  assert (!(arvalid && !arid) || ((f_out == 8'd1) && (araddr == {fq_addr, 2'b00})));
      // An uncached fetch is read once, a cached one never word by word.
      p_dev_fetch: assert (!f_rsp || (n_fr == {1'b0, !fq_addr[31]}));
    end
  end

  // --- The registers of the design (i_) ---------------------------------------------------------
  function automatic logic [OFF_W-1:0] dist(input logic [OFF_W-1:0] word, input logic [OFF_W-1:0] start);
    dist = word - start;                                 // place of a word in the order of the beats
  endfunction

  logic              d_set, i_set, m_set;                // the sets of the requests in S1, and of the line being fetched
  logic [31:LO]      d_line;
  logic [OFF_W-1:0]  d_off, i_off, d_n, i_n;             // d_n, i_n: beats the cache has taken so far
  logic              d_cached;
  logic              d_ar, d_open, d_b, d_last, i_ar, i_open, i_b, i_last;     // where a read is: AR, bus, beat register
  logic [WAYS-1:0]   d_here, d_other, i_here;            // the way holds the line of S1; of the line being fetched
  logic [WAYS-1:0]   d_mine, i_mine;                     // the way chosen
  logic [OFF_W:0]    d_copies;                           // words of the victim that have been read
  logic              w_sending;                          // all words are there
  logic [7:0]        w_len;

  assign d_line    = d_s1_addr[31:LO];
  assign d_set     = d_s1_addr[LO];
  assign d_off     = d_s1_addr[2 +: OFF_W];
  assign d_cached  = d_s1_addr[31];
  assign i_set     = i_s1_addr[LO];
  assign i_off     = i_s1_addr[2 +: OFF_W];
  assign m_set     = i_line[LO];
  assign d_n       = dist(d_word, d_off);
  assign i_n       = dist(i_word, i_first);
  assign d_ar      = r_arvalid && r_id;
  assign i_ar      = r_arvalid && !r_id;
  assign d_open    = k_rd_open[1];
  assign i_open    = k_rd_open[0];
  assign d_b       = r_beat && r_rid;
  assign i_b       = r_beat && !r_rid;
  assign d_last    = d_b && r_last;
  assign i_last    = i_b && r_last;
  assign d_copies  = d_copy ? d_copy_cnt : (OFF_W+1)'(LW);
  assign w_sending = w_busy && (!w_line || (w_loaded == (OFF_W+1)'(LW)));
  assign w_len     = w_line ? 8'(LW - 1) : 8'd0;
  for (genvar w = 0; w < WAYS; w++) begin : g_w
    assign d_here[w] = d_val[w][d_set] && (d_tag[w][d_set] == d_line[31:LO+1]);
    assign i_here[w] = i_val[w][m_set] && (i_tag[w][m_set] == i_line[31:LO+1]);
    assign d_mine[w] = (d_way == 1'(w));
    assign i_mine[w] = (i_way == 1'(w));
  end

  logic d_busy, i_busy;                                  // the cache is reading, or about to
  assign d_busy = (d_state == D_MISS) || (d_state == D_REQ) || (d_state == D_FILL);
  assign i_busy = (i_state == I_CLEAN) || (i_state == I_REQ) || (i_state == I_FILL);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_up_same:   assert ((d_up == i_up) && (r_up == i_up) && (w_up == i_up) && (k_first == !i_up));
      i_up_idle:   assert (i_up || ((d_state == D_LOOKUP) && (i_state == I_LOOKUP) && !d_s1_valid && !i_s1_valid && !w_busy &&
                                    !r_arvalid && !r_beat && (k_rd_open == 2'b00)));

      // Data cache: what S1 holds in each state
      i_d_state:   assert (d_state <= D_WAIT);
      i_d_way:     assert (|d_mine);
      i_d_count:   assert (m_out == {7'd0, d_s1_valid && !d_s1_cln});
      i_d_req:     assert (!(d_s1_valid && !d_s1_cln) || ({d_s1_addr, d_s1_we, d_s1_strb} == {mq_addr, mq_we, mq_strb}));
      i_d_wdata:   assert (!(d_s1_valid && d_s1_we) || (d_s1_wdata == mq_wdata));
      i_d_cln:     assert (!d_s1_cln || (!d_s1_we && (!d_s1_valid || d_cached)));
      i_d_lanes:   assert (!((d_s1_valid || (d_state != D_LOOKUP)) && !d_s1_cln) || lanes_ok(d_s1_addr[1:0], d_s1_strb));
      i_d_probe:   assert ((d_state != D_PROBE) || (d_s1_valid && d_s1_we && !d_s1_cln && d_cached && d_inv));
      i_d_miss:    assert ((d_state != D_MISS) || (d_s1_valid && (!d_s1_cln || d_evict) && (!d_evict || d_cached)));
      i_d_areq:    assert ((d_state != D_REQ) || (d_s1_valid && !d_s1_cln && (d_cached || !d_s1_we)));
      i_d_fill:    assert ((d_state != D_FILL) || (!d_s1_cln && (d_cached || !d_s1_we) && (d_s1_valid == (d_s1_we || d_first))));
      i_d_wait:    assert ((d_state != D_WAIT) || (d_s1_valid && (d_s1_cln || (!d_cached && d_s1_we))));
      i_d_inv:     assert (!d_inv || (d_s1_valid && d_s1_we && d_cached &&
                                      ((d_state == D_PROBE) || (d_state == D_MISS) || ((d_state == D_REQ) && i_inv_cmp))));
      i_d_start:   assert (((d_state == D_LOOKUP) && !d_copy) || (d_start == d_off));
      i_d_word:    assert (!((d_state == D_MISS) || (d_state == D_REQ)) || ((d_word == d_off) && d_first && !d_err));
      i_d_first:   assert ((d_state != D_FILL) || (d_first == (d_n == '0)));
      i_d_noerr:   assert (!((d_state == D_FILL) && d_first) || !d_err);
      // Lines and tags
      i_d_dirty:   assert (((d_dir[0] & ~d_val[0]) == 2'b00) && ((d_dir[WAYS-1] & ~d_val[WAYS-1]) == 2'b00));
      i_d_evict:   assert (!((d_state == D_MISS) && d_evict) || (d_dir[d_way][d_set] && (d_vic_tag == d_tag[d_way][d_set])));
      i_d_clean:   assert (!((d_state == D_MISS) && !d_evict && d_cached) || !d_dir[d_way][d_set]);
      i_d_cmiss:   assert (!((d_state == D_MISS) && d_s1_cln) || d_here[d_way]);
      i_d_absent:  assert (!(d_busy && d_cached && !d_s1_cln) || (d_here == '0));
      i_d_drop:    assert (!(((d_state == D_REQ) || (d_state == D_FILL)) && d_cached) || !d_val[d_way][d_set]);
      i_d_hit:     assert ((d_state != D_PROBE) || (d_here[d_way] && !d_dir[d_way][d_set]));

      // The read of the data cache: its address waits, or it is on the bus, or its last beat is in the register
      i_rd_one:    assert (({1'b0, d_ar} + {1'b0, d_open} + {1'b0, d_last}) == {1'b0, d_state == D_FILL});
      i_rd_beat:   assert (!d_b || r_last || d_open);
      i_rd_ar:     assert (!d_ar || ((r_line == d_cached) && (r_addr == (d_cached ? {d_s1_addr[31:2], 2'b00} : d_s1_addr)) &&
                                     (lanes(r_addr[1:0], r_size) == (d_cached ? 4'b1111 : d_s1_strb)) && (d_n == '0) && !d_b));
      i_rd_size:   assert (!r_arvalid || ((r_size <= 3'd2) && (!r_line || (r_size == 3'd2)) && (r_id || (r_size == 3'd2))));
      i_rd_left:   assert (!(d_open && d_cached) || ({1'b0, k_left1} + 9'(d_n) + 9'(d_b) == 9'(LW - 1)));
      i_rd_single: assert (!((d_state == D_FILL) && !d_cached) || ((d_n == '0) && (!d_open || ((k_left1 == 8'd0) && !d_b))));
      i_rd_end:    assert (!(d_last && d_cached) || (d_n == OFF_W'(LW - 1)));

      // The same of the instruction cache
      i_ri_one:    assert (({1'b0, i_ar} + {1'b0, i_open} + {1'b0, i_last}) == {1'b0, i_state == I_FILL});
      i_ri_beat:   assert (!i_b || r_last || i_open);
      i_ri_ar:     assert (!i_ar || ((r_line == i_line[31]) && (r_addr == {i_line, i_first, 2'b00}) && i_s1_valid &&
                                     (i_s1_addr == {i_line, i_first}) && (i_n == '0) && !i_b));
      i_ri_left:   assert (!(i_open && i_line[31]) || ({1'b0, k_left0} + 9'(i_n) + 9'(i_b) == 9'(LW - 1)));
      i_ri_single: assert (!((i_state == I_FILL) && !i_line[31]) || ((i_n == '0) && (!i_open || ((k_left0 == 8'd0) && !i_b))));
      i_ri_end:    assert (!(i_last && i_line[31]) || (i_n == OFF_W'(LW - 1)));

      // Instruction cache
      i_i_state:   assert (i_state <= I_REPLAY);
      i_i_way:     assert (|i_mine);
      i_i_nread:   assert (!i_s1_valid || (n_fr == ((i_state == I_FILL) ? {1'b0, !i_line[31] && !i_ar} : 2'd0)));
      i_i_count:   assert (f_out == {7'd0, i_s1_valid});
      i_i_req:     assert (!i_s1_valid || (i_s1_addr == fq_addr));
      i_i_start:   assert (!((i_state == I_CLEAN) || (i_state == I_REQ)) ||
                           (i_s1_valid && (i_s1_addr == {i_line, i_first}) && (i_word == i_first) && (i_got == '0) && !i_s1_got && !i_err && !i_stale));
      i_i_clean:   assert ((i_state != I_CLEAN) || i_line[31]);
      i_i_areq:    assert (!((i_state == I_REQ) && i_line[31]) || ((d_state == D_LOOKUP) && !d_s1_valid && !r_arvalid &&
                           !i_inv_cmp && i_up));
      i_i_single:  assert (!((i_state == I_FILL) && !i_line[31]) || (i_s1_valid && (i_s1_addr == {i_line, i_first}) && !i_stale));
      i_i_served:  assert (!((i_state == I_FILL) && i_s1_valid && i_s1_got) || i_got[i_off]);
      i_i_replay:  assert ((i_state != I_REPLAY) || i_s1_valid);
      i_i_absent:  assert (!(i_busy && i_line[31]) || ((i_here == '0) && !i_val[i_way][m_set]));
      i_i_inv:     assert (!i_inv_cmp || d_inv);
      i_i_cmp:     assert (!(i_inv_cmp && (i_state == I_LOOKUP) && i_s1_valid));
      // A clean is in S1 of the data cache only while the instruction cache waits for it
      i_c_link:    assert (!(d_s1_valid && d_s1_cln) || ((i_state == I_CLEAN) && (i_line == d_line)));

      // The write unit
      i_w_idle:    assert (w_busy || (!w_aw && !w_w && !w_b && !k_aw_open && !k_wdone && !d_copy && !d_copied));
      i_w_cnt0:    assert ((w_busy && !w_b) || (k_w_cnt == 8'd0));
      i_w_load:    assert (!(w_busy && !w_sending) || (!w_aw && !w_w && !w_b && !k_aw_open && !k_wdone &&
                           (k_w_cnt == 8'd0) && (w_beat == '0)));
      i_w_words:   assert (!(w_busy && w_line) || ((OFF_W+2)'(w_loaded) + (OFF_W+2)'(d_copied) + (d_copy ?
                           (OFF_W+2)'(LW) - (OFF_W+2)'(d_copy_cnt) : '0)
                                                   == (OFF_W+2)'(LW)));
      i_w_single:  assert (!(w_busy && !w_line) || ((w_loaded == '0) && (!w_w || (w_beat == '0)) && !d_copy && !d_copied));
      i_w_done:    assert (!w_b || (w_busy && !w_aw && !w_w && !k_aw_open && !k_wdone));
      i_w_aw:      assert (!(w_sending && !w_b) || (w_aw != k_aw_open));
      i_w_w:       assert (!(w_sending && !w_b) || (w_w != k_wdone));
      i_w_beat:    assert (!w_w || (k_w_cnt == 8'(w_beat)));
      i_w_len:     assert (!k_aw_open || ((k_aw_len == w_len) && (k_lanes == lanes(w_addr[1:0], w_size))));
      i_w_eaddr:   assert (!k_aw_open || ((e_waddr_q == w_addr) && (e_wline_q == w_line)));
      i_w_addr:    assert (!w_busy || ((w_line == w_addr[31]) && (w_size <= 3'd2) && (lanes(w_addr[1:0], w_size) == w_strb) &&
                                       lanes_ok(w_addr[1:0], w_strb) && (!w_line || ((w_size == 3'd2) && (w_addr[LO-1:0] == '0)))));
      i_w_dev:     assert ((w_busy && !w_line) == ((d_state == D_WAIT) && !d_s1_cln));
      i_w_store:   assert (!(w_busy && !w_line) || ((w_addr == d_s1_addr) && (w_strb == d_s1_strb) && (w_buf[0] == d_s1_wdata)));
      i_w_clean:   assert (!((d_state == D_WAIT) && d_s1_cln && w_busy) || (w_addr[31:LO] == d_line));
      // Copying the victim, ahead of the beats
      i_v_state:   assert (!(d_copy || d_copied) || (w_line && d_cached && d_evict && (w_addr[LO] == d_set) &&
                                                     ((d_state == D_REQ) || (d_state == D_FILL) || (d_state == D_WAIT))));
      i_v_count:   assert (!d_copy || ((d_copy_cnt < (OFF_W+1)'(LW)) && (d_copy_word == d_off + OFF_W'(d_copy_cnt)) &&
                           (d_copied == (d_copy_cnt != '0))));
      i_v_word:    assert (!d_copied || (d_copied_word == d_off + OFF_W'(d_copies) - OFF_W'(1)));
      i_v_ahead:   assert (!((d_copy || d_copied) && (d_state == D_FILL)) ||
                           ((OFF_W+2)'(d_copies) >= (OFF_W+2)'(d_n) + (d_ar ? (OFF_W+2)'(1) : d_b ? (OFF_W+2)'(3) : (OFF_W+2)'(2))));
      i_rd_addr:   assert (!d_open || ((e_ra1_q == (d_cached ? {d_s1_addr[31:2], 2'b00} : d_s1_addr)) && (e_rl1_q == d_cached) &&
                                      (d_cached || (lanes(e_ra1_q[1:0], e_rz1_q) == d_s1_strb))));
      i_ri_addr:   assert (!i_open || ((e_ra0_q == {i_line, i_first, 2'b00}) && (e_rl0_q == i_line[31])));
      // Uncached accesses on the bus
      i_dev_n0:    assert (!(d_s1_valid && !d_s1_cln && (d_state != D_WAIT) && (d_state != D_FILL)) || ((n_ar == '0) &&
                           (n_aw == '0) && (n_w == '0)));
      i_dev_rd:    assert (!((d_state == D_FILL) && d_s1_valid) || ((n_ar == {1'b0, !d_cached && !d_ar}) && (n_aw == '0) &&
                           (n_w == '0)));
      i_dev_wr:    assert (!((d_state == D_WAIT) && !d_s1_cln) || ((n_ar == '0) && (n_aw == {1'b0, !w_aw}) &&
                           (n_w == {1'b0, !w_w})));
    end
  end

  for (genvar x = 0; x < LW; x++) begin : g_x
    always @(posedge clk_i) begin
      if (rst_ni) begin
        i_i_got:    assert (!((i_state == I_FILL) && i_got[x]) || (dist(OFF_W'(x), i_first) < i_n));
        i_i_notgot: assert (!((i_state == I_FILL) && !i_got[x] && (dist(OFF_W'(x), i_first) < i_n)) || i_err);
        i_uncopied: assert (d_uncopied[x] == (d_copy && ((OFF_W+1)'(dist(OFF_W'(x), d_off)) >= d_copy_cnt)));
      end
    end
  end
  for (genvar w = 0; w < WAYS; w++) begin : g_tag
    always @(posedge clk_i) begin
      if (rst_ni) begin
        // The tags that are compared are those of the set
        i_d_tag:   assert (!((d_state == D_LOOKUP) && d_s1_valid) || (d_tag_out[w] == d_tag[w][d_set]));
        i_i_tag:   assert (!((i_state == I_LOOKUP) && i_s1_valid) || (i_tag_out[w] == i_tag[w][i_set]));
        i_inv_tag: assert (!i_inv_cmp || (i_tag_out[w] == i_tag[w][d_set]));
        // Only addresses of the cached half are kept
        i_d_half:  assert ((!d_val[w][0] || d_tag[w][0][TAG_W-1]) && (!d_val[w][1] || d_tag[w][1][TAG_W-1]));
        i_i_half:  assert ((!i_val[w][0] || i_tag[w][0][TAG_W-1]) && (!i_val[w][1] || i_tag[w][1][TAG_W-1]));
      end
    end
  end
  // No line in two ways
  for (genvar s = 0; s < SETS; s++) begin : g_s
    if (WAYS == 2) begin : g_two
      always @(posedge clk_i) begin
        if (rst_ni) begin
          p_d_twice: assert (!(d_val[0][s] && d_val[WAYS-1][s] && (d_tag[0][s] == d_tag[WAYS-1][s])));
          p_i_twice: assert (!(i_val[0][s] && i_val[WAYS-1][s] && (i_tag[0][s] == i_tag[WAYS-1][s])));
        end
      end
    end
  end

`ifdef PROPS_COH
  // --- Rule C1 for one arbitrary word and its line ----------------------------------------------
  (* anyconst *) logic [31:2] a;
  logic [31:LO]      al;
  logic [OFF_W-1:0]  ao;
  logic              as;                                 // its set
  logic [WAYS-1:0]   da_here, da_mod, ia_here;           // the way holds the line; and it is dirty
  logic              da_dirty, wa_line, ia_reads;

  assign al = a[31:LO];
  assign ao = a[2 +: OFF_W];
  assign as = a[LO];
  for (genvar w = 0; w < WAYS; w++) begin : g_a
    assign da_here[w] = d_val[w][as] && (d_tag[w][as] == al[31:LO+1]);
    assign da_mod[w]  = da_here[w] && d_dir[w][as];
    assign ia_here[w] = i_val[w][as] && (i_tag[w][as] == al[31:LO+1]);
  end
  assign da_dirty = (da_mod != '0);
  assign wa_line  = w_busy && w_line && (w_addr[31:LO] == al);                                  // on its way to memory
  assign ia_reads = ((i_state == I_REQ) || (i_state == I_FILL)) && (i_line == al) && !i_stale;  // may still serve fetches

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_c1:      assert (!(((ia_here != '0) || (ia_reads && a[31])) && (da_dirty || wa_line)));
      // A line on its way to memory is not in the data cache, unless a clean sent it there and waits, and it is
      // not read; after its inv a store that missed is alone with its line; a clean that waits for the write unit either
      // sent the line itself, which stays dirty until memory has it, or the line has left as a victim
      i_c_out:   assert (!((da_here != '0) && wa_line) || ((d_state == D_WAIT) && d_s1_cln && (d_line == al)));
      i_c_read:  assert (!(((d_state == D_REQ) || (d_state == D_FILL)) && (d_line == al)) || !wa_line);
      i_c_store: assert (!(d_busy && d_s1_we && d_cached && !d_inv && (d_line == al)) || ((ia_here == '0) && !ia_reads));
      i_c_wait:  assert (!((d_state == D_WAIT) && d_s1_cln && d_evict) || (w_busy && w_line && d_here[d_way] &&
                         d_dir[d_way][d_set]));
      i_c_left:  assert (!((d_state == D_WAIT) && d_s1_cln && !d_evict && (d_line == al)) || (d_here == '0));
    end
  end
`endif

`ifdef PROPS_ERR
  // --- Errors (docs/cache.md section 3) ---------------------------------------------------------
  // What the bus answered since the request
  logic e_first_q, e_any_q, e_resp_q;                    // data access: error on the first beat, on any beat, on its uncached store
  logic e_fetch_q;                                       // fetch: on a beat with its word
  logic e_told_q, e_told;                                // on the write of its line, while the instruction cache waits for that
  logic e_wb1_q, e_wb2_q;                                // on the write of some line
  logic e_berr_q;                                        // in the last cycle, on the write of line e_bline_q
  logic [31:LO] e_bline_q;
  logic f_isw;
  assign f_isw = (r_word == (f_take ? f_addr : fq_addr));
  // It waits from the first cycle of its clean to the answer. The caches know the response one cycle after the bus. It is
  // taken from the pins here: a register of the design would be wrong together with the design.
  assign e_told = e_told_q || (e_berr_q && (i_state == I_CLEAN) && (i_line == e_bline_q));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {e_first_q, e_any_q, e_resp_q, e_fetch_q, e_told_q, e_wb1_q, e_wb2_q, e_berr_q} <= '0;
      e_bline_q <= '0;
    end else begin
      if (m_take) {e_first_q, e_any_q, e_resp_q} <= '0;
      if (r_hs && rid && rresp[1]) begin
        e_any_q <= 1'b1;
        if (k_left1 == (e_rl1_q ? 8'(LW - 1) : 8'd0)) e_first_q <= 1'b1;
      end
      if (b_hs && !wr_line) e_resp_q <= bresp[1];
      e_fetch_q <= (e_fetch_q && !f_take) || (r_hs && !rid && rresp[1] && f_isw);
      e_told_q  <= e_told && !f_rsp;
      e_wb1_q   <= e_wb1_q || (b_hs && bresp[1] && wr_line);
      e_wb2_q   <= e_wb1_q;
      e_berr_q  <= b_hs && bresp[1] && wr_line;
      e_bline_q <= wr_addr[31:LO];
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      // A load has the error of its beat, a store that of any beat of its line or of its response. A fetch has none
      // that the bus did not have, and it has the one of its line if that could not be written while it waited.
      p_err_data: assert (!m_rsp || (m_rerr == (!mq_we ? e_first_q : mq_addr[31] ? e_any_q : e_resp_q)));
      p_err_fetch: assert (!(f_rsp && f_rerr) || e_fetch_q || e_told);
      p_err_back: assert (!(f_rsp && e_told) || f_rerr);
      p_err_wb:   assert (wb_err == e_wb2_q);
      // The registers
      i_e_none:   assert (!(d_s1_valid && !d_s1_cln && (d_state != D_FILL) && (d_state != D_WAIT)) || (!e_first_q &&
                          !e_any_q && !e_resp_q));
      i_e_fill:   assert (!((d_state == D_FILL) && d_s1_valid) || ((e_any_q == (d_err || (d_b && r_err))) && (!d_first ||
                          (e_first_q == (d_b && r_err)))));
      i_e_wait:   assert (!((d_state == D_WAIT) && !d_s1_cln) || (e_resp_q == (w_b && w_err)));
      i_e_fetch:  assert (!(i_b && r_err && i_s1_valid && (i_s1_addr == {i_line, i_word})) || e_fetch_q);
      i_e_told:   assert ((e_told_q == d_lost) && (!d_lost || (i_state == I_CLEAN)));
      i_e_wb:     assert (e_wb1_q == (wb_err || (w_b && w_err && w_line)));
      i_e_resp:   assert (e_berr_q == (w_b && w_err && w_line));
      i_e_line:   assert (!e_berr_q || (e_bline_q == w_addr[31:LO]));
    end
  end
`endif

`ifdef PROPS_DATA
  // --- The value of word a ----------------------------------------------------------------------
  // The subordinate keeps this one word. A write changes it at any moment from the transfer of its data
  // beat to its response, or not at all if the response is an error. A read beat returns the value of any
  // moment from the transfer of the address to the beat; on lanes that were not asked for, with an error
  // response, and for every other word, it returns anything.
  (* anyseq *) logic commit, sample0, sample1;           // when that is
  (* anyconst *) logic [31:0] init;                      // what it holds at the start
  logic [31:0] mem_q, pw_data_q, rs0_q, rs1_q;           // the word; the write that is under way; samples for the two IDs
  logic        pw_q;
  logic [3:0]  pw_strb_q;
  logic [31:2] w_word;                                   // the word of this beat
  logic        r_isa, w_isa;
  logic [3:0]  r_lanes;
  logic [31:0] rs_now;

  assign r_isa   = (r_word == a);
  assign r_lanes = (rid && !e_rl1_q) ? lanes(e_ra1_q[1:0], e_rz1_q) : 4'b1111;
  assign rs_now  = rid ? rs1_q : rs0_q;
  assign w_word  = wr_line ? {wr_addr[31:LO], wr_addr[2 +: OFF_W] + OFF_W'(k_w_cnt)} : wr_addr[31:2];
  assign w_isa   = (w_word == a);

  function automatic logic same(input logic [31:0] x, input logic [31:0] y, input logic [3:0] strb);
    same = (merge(32'd0, x, strb) == merge(32'd0, y, strb));
  endfunction

  always @(posedge clk_i) begin
    if (rst_ni) m_rword: assume (!rvalid || !r_isa || rresp[1] || same(rdata, rs_now, r_lanes) || same(rdata, mem_q, r_lanes));
  end

  // The word as the program sees it: the last store that was answered without an error
  logic [31:0] arch_q, arch_new;                         // now; and with the store that is waiting for its answer
  logic        st_a;                                     // that store is to this word
  // A victim that cannot be written is lost (docs/cache.md section 3): from then on nothing is said about the word. A line
  // that a clean sent to memory is not lost, so there everything holds also after an error.
  logic        lost_q, vic_q;                            // that happened to the line of the word; the line that is written is a victim
  assign arch_new = merge(arch_q, mq_wdata, mq_strb);
  assign st_a     = (m_out != 8'd0) && mq_we && (mq_addr[31:2] == a);

  // A fetch may return any value the word had between the request and the answer. That is stated for one
  // arbitrary value: if it is returned, the word had it.
  (* anyconst *) logic [31:0] val;
  logic had_q, had_now;                                  // it had this value since the request of the fetch
  logic quiet_q, quiet;                                  // no store to it was under way since then
  logic ft_a;
  assign ft_a    = (f_out != 8'd0) && (fq_addr == a);
  assign had_now = had_q || (arch_q == val) || (st_a && (arch_new == val));
  assign quiet   = quiet_q && !st_a;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mem_q  <= init;
      arch_q <= init;
      {pw_q, pw_data_q, pw_strb_q, rs0_q, rs1_q} <= '0;
      {lost_q, vic_q, had_q, quiet_q} <= '0;
    end else begin
      // the subordinate
      if (pw_q && (commit || (b_hs && !bresp[1]))) begin
        mem_q <= merge(mem_q, pw_data_q, pw_strb_q);
        pw_q  <= 1'b0;
      end
      if (b_hs) pw_q <= 1'b0;
      if (w_hs && w_isa) begin
        pw_q      <= 1'b1;
        pw_data_q <= wdata;
        pw_strb_q <= wstrb;
      end
      if ((ar_hs && !arid) || sample0) rs0_q <= mem_q;
      if ((ar_hs && arid) || sample1)  rs1_q <= mem_q;
      // the program; after an uncached store with an error the word is what the subordinate made of it
      if (m_rsp && st_a) begin
        if (!m_rerr)    arch_q <= arch_new;
        else if (!a[31]) arch_q <= mem_q;
      end
      if (b_hs && bresp[1] && wr_line && (wr_addr[31:LO] == al) && vic_q) lost_q <= 1'b1;
      if (!w_busy) vic_q <= !d_s1_cln;                   // in the cycle in which the write unit gets a line S1 is the reason
      had_q   <= f_take ? ((arch_q == val) || (st_a && (arch_new == val))) : had_now;
      quiet_q <= f_take ? !st_a : quiet;
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      // A load without an error returns the last store, byte for byte. A fetch without an error returns a value
      // the word had while it waited; if no store to it was under way since the request, the last store.
      p_load:     assert (!(m_rsp && !m_rerr && !mq_we && (mq_addr[31:2] == a) && !lost_q) || same(m_rdata, arch_q, mq_strb));
      p_fetch:    assert (!(f_rsp && !f_rerr && ft_a && !lost_q && (f_rdata == val)) || had_now);
      p_fencei:   assert (!(f_rsp && !f_rerr && ft_a && !lost_q && quiet) || (f_rdata == arch_q));
    end
  end

  // --- Where the value is (i_) ------------------------------------------------------------------
  logic              d_isa, i_isa, d_onl, i_onl;         // S1 holds word a; S1's line, the line being fetched, is that of a
  logic [WAYS-1:0]   d_rama_ok, d_outa_ok, i_rama_ok;
  logic [OFF_W-1:0]  d_da, i_da;                         // place of word a in the order of the beats
  logic              wa_sent, ws_a, ws_sent;             // its beat of the line has been sent; an uncached store to it is in the write unit
  logic [31:0]       fill_a;                             // what a line that is coming in holds for it
  logic              ok;

  assign ok      = !lost_q;
  assign d_isa   = (d_s1_addr[31:2] == a);
  assign i_isa   = (i_s1_addr == a);
  assign d_onl   = (d_line == al);
  assign i_onl   = (i_line == al);
  assign d_da    = dist(ao, d_off);
  assign i_da    = dist(ao, i_first);
  assign wa_sent = w_b || k_wdone || (k_w_cnt > 8'(ao));
  assign ws_a    = w_busy && !w_line && (w_addr[31:2] == a);
  assign ws_sent = w_b || k_wdone;
  assign fill_a  = (d_s1_we && d_isa) ? arch_new : arch_q;

  always @(posedge clk_i) begin
    if (rst_ni) begin
      // Memory is up to date unless the line is dirty or on its way
      i_m_same:   assert (!(ok && !da_dirty && !wa_line && !ws_a) || (mem_q == arch_q));
      i_m_lost:   assert (!lost_q || a[31]);
      i_m_fail:   assert (!(wa_line && w_b && w_err) || (lost_q || !vic_q));
      i_m_vic:    assert (!(w_busy && w_line) || (vic_q == !((d_state == D_WAIT) && d_s1_cln && d_evict)));
      i_m_write:  assert (!pw_q || (w_sending && !w_b && ((wa_line && wa_sent) || (ws_a && ws_sent))));
      // On its way: still in the data memory, or read from it, or in the buffer, or sent
      i_m_copy:   assert (!(ok && wa_line && d_copy && ((OFF_W+1)'(d_da) >= d_copy_cnt)) || (d_ram[d_way][{as, ao}] == arch_q));
      i_m_read:   assert (!(ok && wa_line && d_copied && (d_copied_word == ao)) || (d_out[d_way] == arch_q));
      i_m_buf:    assert (!(ok && wa_line && (w_sending || ((OFF_W+1)'(d_da) < w_loaded))) || (w_buf[ao] == arch_q));
      i_m_sent:   assert (!(ok && wa_line && w_sending && wa_sent && !(w_b && w_err)) || (pw_q ? ((pw_data_q == arch_q) &&
                          (pw_strb_q == 4'b1111)) : (mem_q == arch_q)));
      // An uncached store to it
      i_m_store:  assert (!ws_a || (st_a && (ws_sent ? (pw_q ? ((mem_q == arch_q) && (pw_data_q == mq_wdata) &&
                          (pw_strb_q == mq_strb)) :
                                                               ((mem_q == arch_new) || (w_b && w_err && (mem_q == arch_q)))) :
                                                       (!pw_q && (mem_q == arch_q)))));
      // The read of the data cache
      i_m_rs1:    assert (!(ok && d_open && d_onl) || (rs1_q == arch_q));
      i_m_beat1:  assert (!(ok && d_b && !r_err && d_onl && (d_word == ao)) || same(r_data, arch_q, d_cached ?
                          4'b1111 : d_s1_strb));
      i_m_fill1:  assert (!(ok && (d_state == D_FILL) && d_onl && d_cached && !d_err && (d_da < d_n)) ||
                          (d_ram[d_way][{as, ao}] == fill_a));
      // The read of the instruction cache
      i_m_rs0:    assert (!(ok && i_open && i_onl && a[31] && !i_stale) || (rs0_q == arch_q));
      i_m_beat0:  assert (!(ok && i_b && !r_err && i_onl && (i_word == ao) && a[31] && !i_stale) || (r_data == arch_q));
      i_m_fill0:  assert (!(ok && (i_state == I_FILL) && i_onl && a[31] && !i_stale && i_got[ao]) ||
                          (i_ram[i_way][{as, ao}] == arch_q));
      i_m_got:    assert (!((i_state == I_FILL) && i_s1_valid && i_s1_got && i_isa && i_onl) ||
                          (i_out[i_way] == i_ram[i_way][{as, ao}]));
      // An uncached fetch of it
      i_m_urs:    assert (!(i_open && !a[31] && (i_line == al) && (i_first == ao)) || ((!(rs0_q == val) || had_now) &&
                          (!quiet || (rs0_q == arch_q))));
      i_m_ubeat:  assert (!(i_b && !r_err && !a[31] && (i_line == al) && (i_first == ao)) ||
                          ((!(r_data == val) || had_now) && (!quiet || (r_data == arch_q))));
    end
  end
  for (genvar w = 0; w < WAYS; w++) begin : g_m
    always @(posedge clk_i) begin
      if (rst_ni) begin
        i_m_dline: assert (!(ok && da_here[w]) || (d_ram[w][{as, ao}] == arch_q));
        i_m_iline: assert (!(ok && ia_here[w]) || (i_ram[w][{as, ao}] == arch_q));
        i_m_dout:  assert (!((d_state == D_LOOKUP) && d_s1_valid && ({d_set, d_off} == {as, ao})) ||
                           (d_out[w] == d_ram[w][{as, ao}]));
        i_m_iout:  assert (!((i_state == I_LOOKUP) && i_s1_valid && ({i_set, i_off} == {as, ao})) ||
                           (i_out[w] == i_ram[w][{as, ao}]));
      end
    end
  end
`endif

`ifdef PROPS_COVER
  // --- The assumptions leave these cases (with PROPS_DATA) --------------------------------------
  logic c_told_q, c_wait_q, c_split_q;                   // since the fetch in S1 was taken: its line was stored to; it waited for another line
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {c_told_q, c_wait_q, c_split_q} <= '0;
    end else begin
      c_told_q  <= !f_take && (c_told_q || (i_inv_cmp && i_s1_valid && (d_line == i_s1_addr[31:LO])));
      c_wait_q  <= !f_take && (c_wait_q || ((i_state == I_FILL) && i_s1_valid && (i_s1_addr[31:LO] != i_line)));
      c_split_q <= i_b ? !i_last : c_split_q;
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      // data cache
      c_load_hit:    cover (m_rsp && !m_rerr && !mq_we && (d_state == D_LOOKUP) && (arch_q != init) && (mq_addr[31:2] == a));
      c_store_merge: cover (m_rsp && !m_rerr && mq_we && (d_state == D_FILL));
      c_probe:       cover (m_rsp && (d_state == D_PROBE));
      c_victim:      cover (d_ar && wa_line && !d_s1_cln);                               // a dirty line leaves while the new one is read
      c_victim_wait: cover ((d_state == D_MISS) && !d_s1_cln && d_evict && w_busy);
      c_back_again:  cover ((d_state == D_MISS) && !d_s1_cln && d_cached && w_busy && w_line && (w_addr[31:LO] == d_line));
      // clean and inv
      c_clean_dirty: cover ((d_state == D_WAIT) && d_s1_cln && w_b && !w_err);
      c_clean_out:   cover ((d_state == D_LOOKUP) && d_s1_valid && d_s1_cln && w_busy && (w_addr[31:LO] == d_line));
      c_clean_waits: cover ((i_state == I_CLEAN) && d_s1_valid && !d_s1_cln && (d_state == D_FILL));
      c_inv_hit:     cover (i_inv_cmp && (ia_here != '0) && (d_line == al));
      c_inv_clean:   cover (i_inv_cmp && (i_state == I_CLEAN) && (d_line == i_line));
      c_inv_fill:    cover (i_inv_cmp && (i_state == I_FILL) && (d_line == i_line));
      c_inv_last:    cover (i_inv_cmp && (i_state == I_FILL) && (d_line == i_line) && i_last && !r_err && !i_err && !i_stale);
      c_told_served: cover (f_rsp && !f_rerr && c_told_q);
      // instruction cache
      c_served_got:  cover (f_rsp && (i_state == I_FILL) && i_s1_got);
      c_other_line:  cover (f_rsp && !f_rerr && c_wait_q);
      // both on the bus
      c_both_read:   cover (d_open && i_open);
      c_mixed:       cover (d_b && c_split_q);
      c_both_wait:   cover ((i_state == I_CLEAN) && (d_state == D_MISS) && w_busy);
      // the uncached half
      c_dev_load:    cover (m_rsp && !m_rerr && !mq_we && !mq_addr[31]);
      c_dev_store:   cover (m_rsp && !m_rerr && mq_we && !mq_addr[31]);
      c_dev_fetch:   cover (f_rsp && !f_rerr && !fq_addr[31]);
      // errors
      c_err_load:    cover (m_rsp && m_rerr && !mq_we && mq_addr[31]);
      c_err_store:   cover (m_rsp && m_rerr && mq_we && mq_addr[31] && !e_first_q);       // on another word of the line
      c_err_dev:     cover (m_rsp && m_rerr && mq_we && !mq_addr[31]);
      c_err_fetch:   cover (f_rsp && f_rerr && e_fetch_q && !e_told);
      c_err_clean:   cover (f_rsp && f_rerr && !e_told_q && d_evict && !e_fetch_q);       // its own clean failed
      c_err_victim:  cover (f_rsp && f_rerr && e_told_q);                                 // the line had left before, and that failed
      c_err_wb:      cover (wb_err);
    end
  end
`endif

`ifdef PROPS_FEW
  // For a search only: reads that never wait and have no errors, few addresses and few values. A case or a
  // counterexample that is found with it is one all the same.
  always @(posedge clk_i) begin
    if (rst_ni) begin
      m_fast: assume (arready && !rresp[1] && (rvalid == (k_rd_open != 2'b00)));
      m_few:  assume ((a == 30'h2000_0000) && (f_addr == a) && m_addr[31] && (m_addr[30:LO+2] == '0) && (m_strb == 4'b1111) &&
                      (init == 32'd0) && (m_wdata == 32'd1) && (rdata[31:1] == '0));
    end
  end
`endif

`ifdef PROPS_REACH_VALUE
  // Cases that lie deep, each looked for by a run of its own. An x_ statement is meant to fail: its counterexample is
  // the case. A word that was stored comes back from memory with a load, and with a fetch; and with a fetch after its
  // line could not be written the first time.
  logic x_failed_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) x_failed_q <= 1'b0;
    else         x_failed_q <= x_failed_q || (b_hs && bresp[1] && wr_line && (wr_addr[31:LO] == al));
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      x_new_load:  assert (!(m_rsp && !m_rerr && !mq_we && (mq_addr[31:2] == a) && (d_state == D_FILL) && (arch_q != init)));
      x_new_fetch: assert (!(f_rsp && !f_rerr && ft_a && quiet && (arch_q != init)));
      x_retry:     assert (!(f_rsp && !f_rerr && ft_a && quiet && (arch_q != init) && x_failed_q && !lost_q));
    end
  end
`endif

`ifdef PROPS_LIVE
  // --- Every request is answered ----------------------------------------------------------------
  // Assumed: the bus takes a valid after at most RW cycles of waiting, and offers each beat of a read, and the
  // response of a write, after at most RL cycles without it. Offers: whether the design takes it is not assumed.
  // A beat that the design does not take stays on the channel (X1), and as long as it does the bus owes nothing to the other ID.
  // And at most ND data accesses are transferred while one fetch waits (m_fair). Without that a program that keeps storing into the line it fetches
  // from could hold up the fetch for ever; the core cannot, because the stores come out of fetches.
  //
  // The proof has for each request a number of cycles that are left at most, computed from the state. It
  // gets smaller by one in every cycle, so the time waited and the time left together never exceed the limit.
  localparam int unsigned RW = `CP_RW, RL = `CP_RL, ND = `CP_ND;
  localparam int unsigned AX = RW + 1;                   // cycles for an address or a data beat
  localparam int unsigned BX = RL + 1;                   // cycles for a beat of a read, or for a write response
  typedef logic [11:0] cnt_t;

  cnt_t c_ar, c_aw, c_w, c_r0, c_r1, c_b;                // cycles waited so far
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {c_ar, c_aw, c_w, c_r0, c_r1, c_b} <= '0;
    end else begin
      c_ar <= (arvalid && !arready) ? c_ar + cnt_t'(1) : '0;
      c_aw <= (awvalid && !awready) ? c_aw + cnt_t'(1) : '0;
      c_w  <= (wvalid && !wready) ? c_w + cnt_t'(1) : '0;
      c_r0 <= (i_open && !(r_hs && !rid)) ? c_r0 + cnt_t'(1) : '0;
      c_r1 <= (d_open && !(r_hs && rid)) ? c_r1 + cnt_t'(1) : '0;
      c_b  <= (k_aw_open && k_wdone && !b_hs) ? c_b + cnt_t'(1) : '0;
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      m_l_ar: assume ((c_ar < cnt_t'(RW)) || !arvalid || arready);
      m_l_aw: assume ((c_aw < cnt_t'(RW)) || !awvalid || awready);
      m_l_w:  assume ((c_w < cnt_t'(RW)) || !wvalid || wready);
      m_l_r0: assume ((c_r0 < cnt_t'(RL)) || !i_open || (rvalid && (!rid || k_r_held)));
      m_l_r1: assume ((c_r1 < cnt_t'(RL)) || !d_open || (rvalid && (rid || k_r_held)));
      m_l_b:  assume ((c_b < cnt_t'(RL)) || !(k_aw_open && k_wdone) || bvalid);
    end
  end

  // A request waits from the cycle in which it is presented, or from the answer to the one before if
  // that is later, to its answer.
  logic f_wait, m_wait;
  cnt_t t_f, t_m, nd;                                    // cycles waited; data accesses transferred meanwhile
  assign f_wait = f_valid || (f_out != 8'd0);
  assign m_wait = m_valid || (m_out != 8'd0);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {t_f, t_m, nd} <= '0;
    end else begin
      t_m <= (m_wait && !m_rsp) ? t_m + cnt_t'(1) : '0;
      t_f <= (f_wait && !f_rsp) ? t_f + cnt_t'(1) : '0;
      nd  <= (f_wait && !f_rsp) ? nd + cnt_t'(m_take) : '0;
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) m_fair: assume (!f_wait || (nd + cnt_t'(m_take) <= cnt_t'(ND)));
  end

  // Longest times
  localparam int unsigned W_LINE = (LW + 1) + LW * AX + BX + 1;       // write unit: a line, with its copy; one word
  localparam int unsigned W_WORD = AX + BX + 1;
  localparam int unsigned R_LINE = AX + LW * BX + 1;                  // a read, from the address to the last beat
  localparam int unsigned R_WORD = AX + BX + 1;                       // to the first beat
  localparam int unsigned D_ANY  = W_LINE + 1 + AX + 1 + R_LINE;      // data cache: a data access in S1
  localparam int unsigned D_CLN  = W_LINE + 1 + W_LINE;               // a clean
  localparam int unsigned D_OWN  = 1 + 1 + 1 + AX + 1 + R_LINE;       // a request with the write unit idle, from its transfer
  localparam int unsigned F_READ = 1 + R_WORD;                        // instruction cache: REQ and FILL to the first beat
  localparam int unsigned F_ONCE = 1 + D_ANY + 1 + D_CLN + F_READ;    // a miss, from S1
  localparam int unsigned F_MORE = R_LINE + 2 + F_ONCE;               // each time a store takes the line away
  localparam int unsigned M_MAX  = ((R_LINE + 2 > W_LINE) ? R_LINE + 2 : W_LINE) + 1 + W_LINE + D_OWN;
  localparam int unsigned F_MAX  = (ND + 2) * F_MORE + 1;

  function automatic cnt_t larger(input cnt_t x, input cnt_t y);
    larger = (x > y) ? x : y;
  endfunction

  // Cycles left, this one included
  cnt_t ax_left, w_left, r0_left, r1_left, d_left, m_left, f_left, f_more, w_beats;
  assign ax_left = r_arvalid ? cnt_t'(AX) - c_ar : '0;
  assign w_beats = (w_line ? cnt_t'(LW) : cnt_t'(1)) - cnt_t'(w_beat);
  always_comb begin                                      // until the write unit is idle
    if (!w_busy)                    w_left = '0;
    else if (w_b)                   w_left = cnt_t'(1);
    else if (!w_sending)            w_left = (d_copy ? cnt_t'(LW) - cnt_t'(d_copy_cnt) : '0) + cnt_t'(1 + LW * AX + BX + 1);
    else if (k_aw_open && k_wdone)  w_left = cnt_t'(BX) - c_b + cnt_t'(1);
    else                            w_left = larger(w_aw ? cnt_t'(AX) - c_aw : '0, w_w ? cnt_t'(AX) * w_beats - c_w : '0) + cnt_t'(BX + 1);
  end
  always_comb begin                                      // until the last beat of a read has been taken
    if (d_ar)        r1_left = cnt_t'(AX) - c_ar + (d_cached ? cnt_t'(LW * BX) : cnt_t'(BX)) + cnt_t'(1);
    else if (d_open) r1_left = cnt_t'(BX) - c_r1 + cnt_t'(k_left1) * cnt_t'(BX) + cnt_t'(1);
    else             r1_left = cnt_t'(1);
    if (i_ar)        r0_left = cnt_t'(AX) - c_ar + (i_line[31] ? cnt_t'(LW * BX) : cnt_t'(BX)) + cnt_t'(1);
    else if (i_open) r0_left = cnt_t'(BX) - c_r0 + cnt_t'(k_left0) * cnt_t'(BX) + cnt_t'(1);
    else             r0_left = cnt_t'(1);
  end
  always_comb begin                                      // until the data cache is done with S1 and with its fill
    case (d_state)
      D_PROBE: d_left = i_inv_cmp ? cnt_t'(1) : cnt_t'(2);
      D_MISS:  d_left = w_left + cnt_t'(1) + (d_s1_cln ? cnt_t'(W_LINE) : (!d_cached && d_s1_we) ? cnt_t'(W_WORD) : cnt_t'(AX + 1 + R_LINE));
      D_REQ:   d_left = ax_left + cnt_t'(1 + R_LINE);
      D_FILL:  d_left = r1_left;
      D_WAIT:  d_left = w_busy ? w_left : cnt_t'(1);
      default: d_left = d_s1_valid ? larger(cnt_t'(1), w_left) + cnt_t'(1) + (d_s1_cln ? cnt_t'(W_LINE) : cnt_t'(AX + 1 + R_LINE)) : '0;
    endcase
  end
  always_comb begin                                      // until the answer to a data access
    if (d_s1_valid && !d_s1_cln)       m_left = d_left;
    else if (d_s1_valid)               m_left = d_left + cnt_t'(D_OWN);                                   // behind a clean
    else if (d_state == D_FILL)        m_left = larger(r1_left + cnt_t'(2), w_left) + cnt_t'(1 + W_LINE + D_OWN);  // and one more clean
    else if (i_state == I_CLEAN)       m_left = larger(cnt_t'(2), w_left) + cnt_t'(1 + W_LINE + D_OWN);
    else                               m_left = larger(cnt_t'(2), w_left) + cnt_t'(D_OWN - 2) + (d_up ? '0 : cnt_t'(1));
  end

  logic i_same, i_held;                                  // S1 is on the line that is coming in; inv takes this cycle
  cnt_t i_place;                                         // beats before the one with the word of S1
  assign i_same  = (i_s1_addr[31:LO] == i_line) && !i_stale;
  assign i_held  = d_inv && !i_inv_cmp;
  assign i_place = cnt_t'(dist(i_off, i_first));
  // Each store that is under way or may still come can take the line away from the fetch once
  assign f_more  = cnt_t'(ND) - nd + cnt_t'(d_s1_valid && d_s1_we && !d_s1_cln && ((d_state == D_LOOKUP) || d_inv));
  always_comb begin                                      // until the answer to a fetch, if no store does that
    case (i_state)
      I_CLEAN: f_left = ((d_s1_valid && d_s1_cln) ? d_left : d_left + cnt_t'(1 + D_CLN)) + cnt_t'(F_READ);
      I_REQ:   f_left = (r_arvalid ? ax_left : (d_state == D_REQ) ? cnt_t'(1 + AX) : '0) + cnt_t'(F_READ);
      I_FILL:
        if (!i_s1_valid || !i_same || (!i_s1_got && (i_place < cnt_t'(i_n))))
          f_left = r0_left + cnt_t'(2 + F_ONCE);
        else if (i_s1_got || (i_b && (i_place == cnt_t'(i_n))))
          f_left = cnt_t'(1);
        else if (i_ar)
          f_left = cnt_t'(AX) - c_ar + (i_place + cnt_t'(1)) * cnt_t'(BX) + cnt_t'(1);
        else
          f_left = cnt_t'(BX) - c_r0 + (i_place - cnt_t'(i_n) - cnt_t'(i_b)) * cnt_t'(BX) + cnt_t'(1);
      default: f_left = ((i_state == I_LOOKUP) && i_s1_valid) ? cnt_t'(F_ONCE) :
                        cnt_t'(1 + F_ONCE) + cnt_t'(i_held) + (i_up ? '0 : cnt_t'(1));
    endcase
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_live_fetch: assert (!f_wait || (t_f < cnt_t'(F_MAX)));
      i_l_fetch:    assert (!f_wait || (t_f + f_left + f_more * cnt_t'(F_MORE) <= cnt_t'(F_MAX)));
      i_l_fair:     assert ((nd <= cnt_t'(ND)) && (f_wait || ((t_f == '0) && (nd == '0))));
      p_live_data:  assert (!m_wait || (t_m < cnt_t'(M_MAX)));
`ifdef PROPS_REACH_LIVE
      x_slow_data:  assert (t_m < cnt_t'(`CP_SLOW));     // meant to fail: a request that waits that long
      x_slow_fetch: assert (t_f < cnt_t'(`CP_SLOW));
`endif
      i_l_wait:     assert ((c_ar <= cnt_t'(RW)) && (c_aw <= cnt_t'(RW)) && (c_w <= cnt_t'(RW)) &&
                            (c_r0 <= cnt_t'(RL)) && (c_r1 <= cnt_t'(RL)) && (c_b <= cnt_t'(RL)));
      i_l_held:     assert (!k_r_held);                    // the caches take every beat at once
      i_l_idle:     assert ((r_arvalid || (c_ar == '0)) && (w_aw || (c_aw == '0)) && (w_w || (c_w == '0)) &&
                            (i_open || (c_r0 == '0)) && (d_open || (c_r1 == '0)) && ((k_aw_open && k_wdone) || (c_b == '0)));
      i_l_write:    assert (w_left <= cnt_t'(W_LINE));
      i_l_data:     assert (!m_wait || (t_m + m_left <= cnt_t'(M_MAX)));
      i_l_start:    assert (m_wait || (t_m == '0));
    end
  end
`endif

endmodule
