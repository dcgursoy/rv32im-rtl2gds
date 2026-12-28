// rvp_dcache: the data cache (docs/cache.md sections 3 to 5).
//
// Write-back, write-allocate, direct mapped or 2-way, one miss at a time. A request is taken into
// S1 and answered in the next cycle on a hit. Uncached accesses go to the bus one by one.
//
// Two rules keep the instruction cache right. A line becomes dirty only after the instruction cache
// has dropped it (inv). And the instruction cache reads a line from memory only after its clean request
// has gone through S1 here, which answers when the line is neither dirty nor on its way to memory.

module rvp_dcache #(
  parameter int unsigned SETS       = 64,
  parameter int unsigned WAYS       = 2,
  parameter int unsigned LINE_WORDS = 8
) (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  // from the core (docs/spec.md section 4.4)
  input  logic                           req_valid_i,
  output logic                           req_ready_o,
  input  logic [31:0]                    req_addr_i,
  input  logic                           req_we_i,
  input  logic [3:0]                     req_strb_i,
  input  logic [31:0]                    req_wdata_i,
  output logic                           rsp_valid_o,
  output logic [31:0]                    rsp_rdata_o,
  output logic                           rsp_err_o,

  // to the instruction cache: drop this line
  output logic                           inv_valid_o,
  output logic [31:2+$clog2(LINE_WORDS)] inv_line_o,
  input  logic                           inv_ack_i,

  // from the instruction cache: memory has to be up to date for this line
  input  logic                           cln_valid_i,
  input  logic [31:2+$clog2(LINE_WORDS)] cln_line_i,
  output logic                           cln_ack_o,
  output logic                           cln_err_o,      // with cln_ack_o: the line could not be written

  // to rvp_axi_rd
  output logic                           rd_valid_o,
  input  logic                           rd_ready_i,
  output logic                           rd_line_o,
  output logic [31:0]                    rd_addr_o,
  output logic [2:0]                     rd_size_o,
  input  logic                           beat_valid_i,
  input  logic [31:0]                    beat_data_i,
  input  logic                           beat_err_i,
  input  logic                           beat_last_i,

  // to rvp_axi_wr
  output logic                           wr_start_o,
  output logic                           wr_line_o,
  output logic [31:0]                    wr_addr_o,
  output logic [2:0]                     wr_size_o,
  output logic [3:0]                     wr_strb_o,
  output logic [31:0]                    wr_data_o,
  output logic                           wr_word_valid_o,
  output logic [$clog2(LINE_WORDS)-1:0]  wr_word_idx_o,
  output logic [31:0]                    wr_word_data_o,
  input  logic                           wr_busy_i,
  input  logic [31:2+$clog2(LINE_WORDS)] wr_line_i,
  input  logic                           wr_done_i,
  input  logic                           wr_err_i
);

  localparam int unsigned OFF_W = $clog2(LINE_WORDS);
  localparam int unsigned IDX_W = $clog2(SETS);
  localparam int unsigned LO    = 2 + OFF_W;             // lowest bit of a line address
  localparam int unsigned TAG_W = 32 - LO - IDX_W;

  if ((WAYS != 1) && (WAYS != 2)) begin : g_bad_ways
    $error("rvp_dcache: WAYS must be 1 or 2");
  end
  if ((SETS < 2) || ((SETS & (SETS - 1)) != 0)) begin : g_bad_sets
    $error("rvp_dcache: SETS must be a power of two from 2");
  end
  if ((LINE_WORDS != 2) && (LINE_WORDS != 4) && (LINE_WORDS != 8) && (LINE_WORDS != 16)) begin : g_bad_line
    $error("rvp_dcache: LINE_WORDS must be 2, 4, 8 or 16");
  end

  typedef enum logic [2:0] {LOOKUP, PROBE, MISS, REQ, FILL, WAIT} state_t;

  state_t            state_q;
  logic              up_q;                               // 0 in reset, where ready has to be 0 (rule P8)

  // The request in S1. The address stays until the next one is taken, also after a load has been
  // answered with its beat: until then it names the line that is coming in.
  logic              s1_valid_q, s1_cln_q, s1_we_q;
  logic [31:0]       s1_addr_q;
  logic [3:0]        s1_strb_q;
  logic [31:0]       s1_wdata_q;

  logic              way_q, evict_q, err_q;
  logic              first_q;                            // the next beat is the first one: the word of S1
  logic              inv_pend_q;                         // inv has not been answered yet
  logic              cln_lost_q;                         // the line of the waiting clean could not be written
  logic [TAG_W-1:0]  vic_tag_q;
  logic [OFF_W-1:0]  word_q;                             // word of the next beat

  // --- The ways ---------------------------------------------------------------------------------
  logic              take, cln_take, rd_now;
  logic [LO+IDX_W-1:2] rd_addr;                          // set and word
  logic [IDX_W-1:0]  s1_set;
  logic [TAG_W-1:0]  s1_tag;
  logic [WAYS-1:0]   way_valid, way_dirty, way_match;
  logic [TAG_W-1:0]  way_tag   [0:WAYS-1];
  logic [31:0]       way_rdata [0:WAYS-1];
  logic              victim, hit, hit_way, hit_dirty;
  logic              beat, install, go, store_now, store_way;
  logic              copy_q, copied_q;                   // reading the victim; its word is at the memory's output
  logic [OFF_W:0]    copy_cnt_q;
  logic [OFF_W-1:0]  copy_word_q, copied_word_q;

  assign s1_set  = s1_addr_q[LO +: IDX_W];
  assign s1_tag  = s1_addr_q[31 -: TAG_W];
  assign rd_now  = take || cln_take;
  // While a clean waits no request of the core is taken, so the choice need not wait for cln_take, which depends
  // on the comparison of S1. That was the slowest path on the FPGA.
  always_comb begin
    if (copy_q)           rd_addr = {s1_set, copy_word_q};
    else if (cln_valid_i) rd_addr = {cln_line_i[LO +: IDX_W], OFF_W'(0)};
    else                  rd_addr = req_addr_i[LO+IDX_W-1:2];
  end

  // The bytes of a store that missed go into the line with the first beat, which is its word.
  logic [31:0] fill_data;
  always_comb begin
    fill_data = beat_data_i;
    for (int unsigned i = 0; i < 4; i++) begin
      if (s1_we_q && first_q && s1_strb_q[i]) fill_data[8*i +: 8] = s1_wdata_q[8*i +: 8];
    end
  end

  for (genvar w = 0; w < WAYS; w++) begin : g_way
    logic [SETS-1:0] valid_q, dirty_q;
    logic [3:0]      we;
    logic            mine;                               // way_q is this one

    assign mine = (way_q == 1'(w));

    rvp_cache_ram #(.LANES(1), .LANE_W(TAG_W), .DEPTH(SETS)) u_tag (
      .clk_i,
      .re_i   (rd_now),
      .raddr_i(rd_addr[LO +: IDX_W]),
      .rdata_o(way_tag[w]),
      .we_i   (install && mine),
      .waddr_i(s1_set),
      .wdata_i(s1_tag)
    );

    always_comb begin
      we = 4'b0000;
      if (store_now && (store_way == 1'(w)))    we = s1_strb_q;
      if (beat && s1_addr_q[31] && mine)        we = 4'b1111;
    end

    rvp_cache_ram #(.LANES(4), .LANE_W(8), .DEPTH(SETS * LINE_WORDS)) u_data (
      .clk_i,
      .re_i   (rd_now || copy_q),
      .raddr_i(rd_addr),
      .rdata_o(way_rdata[w]),
      .we_i   (we),
      .waddr_i({s1_set, (state_q == FILL) ? word_q : s1_addr_q[2 +: OFF_W]}),
      .wdata_i((state_q == FILL) ? fill_data : s1_wdata_q)
    );

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        valid_q <= '0;
        dirty_q <= '0;
      end else begin
        if (go && mine && s1_addr_q[31] && !s1_cln_q) begin                // the victim leaves
          valid_q[s1_set] <= 1'b0;
          dirty_q[s1_set] <= 1'b0;
        end
        // A cleaned line stays, and stays dirty until memory has it: if the write fails, the next clean
        // tries it again instead of taking memory for up to date.
        if ((state_q == WAIT) && s1_cln_q && evict_q && mine && wr_done_i && !wr_err_i) dirty_q[s1_set] <= 1'b0;
        if (install && mine) begin
          valid_q[s1_set] <= 1'b1;
          dirty_q[s1_set] <= s1_we_q;
        end
        if (store_now && (store_way == 1'(w))) dirty_q[s1_set] <= 1'b1;
      end
    end

    assign way_valid[w] = valid_q[s1_set];
    assign way_dirty[w] = dirty_q[s1_set];
    assign way_match[w] = way_valid[w] && (way_tag[w] == s1_tag);
  end

  // --- S1 ---------------------------------------------------------------------------------------
  if (WAYS == 2) begin : g_two
    logic [SETS-1:0] lru_q;                              // the way to replace next
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        lru_q <= '0;
      end else begin
        if ((state_q == LOOKUP) && s1_valid_q && !s1_cln_q && hit) lru_q[s1_set] <= !hit_way;
        if (install) lru_q[s1_set] <= !way_q;
      end
    end
    assign hit_way = way_match[1];
    assign victim  = !way_valid[0] ? 1'b0 : (!way_valid[1] ? 1'b1 : lru_q[s1_set]);
  end else begin : g_one
    assign hit_way = 1'b0;
    assign victim  = 1'b0;
  end

  logic s1_line_out;                                     // the line of S1 is on its way to memory
  logic s1_done;                                         // S1 is answered in this cycle

  assign hit         = s1_addr_q[31] && (|way_match);
  assign hit_dirty   = |(way_match & way_dirty);
  assign beat        = (state_q == FILL) && beat_valid_i;
  assign s1_line_out = wr_busy_i && (wr_line_i == s1_addr_q[31:LO]);

  always_comb begin
    s1_done     = 1'b0;
    rsp_err_o   = 1'b0;
    rsp_rdata_o = way_rdata[hit_way];
    case (state_q)
      LOOKUP: begin
        if (s1_cln_q) s1_done = s1_valid_q && !(hit && hit_dirty) && !s1_line_out;
        else          s1_done = s1_valid_q && hit && (!s1_we_q || hit_dirty);
      end
      PROBE: s1_done = inv_ack_i;
      FILL: begin
        rsp_rdata_o = beat_data_i;
        if (s1_we_q) begin                               // a line that cannot be read cannot take a store
          s1_done   = beat && beat_last_i;
          rsp_err_o = err_q || beat_err_i;
        end else begin                                   // the first beat is the word S1 waits for
          s1_done   = beat && s1_valid_q;
          rsp_err_o = beat_err_i;
        end
      end
      WAIT: begin
        s1_done   = !wr_busy_i || wr_done_i;
        rsp_err_o = wr_done_i && wr_err_i;
      end
      default: ;
    endcase
  end

  assign rsp_valid_o = s1_done && !s1_cln_q;
  assign cln_ack_o   = s1_done && s1_cln_q;
  assign cln_err_o   = rsp_err_o || cln_lost_q;

  // The core has one request outstanding at most. So while S1 holds one that is not answered in this
  // cycle nothing is presented, and ready can do without the result of the comparison.
  assign req_ready_o = up_q && (state_q == LOOKUP) && !cln_valid_i && !(s1_valid_q && s1_cln_q);
  assign cln_take    = up_q && (state_q == LOOKUP) && cln_valid_i && (!s1_valid_q || (s1_done && !s1_cln_q));
  assign take        = req_valid_i && req_ready_o;

  assign store_now   = !s1_cln_q && s1_we_q && s1_done && ((state_q == LOOKUP) || (state_q == PROBE));
  assign store_way   = (state_q == PROBE) ? way_q : hit_way;
  assign inv_valid_o = inv_pend_q;
  assign inv_line_o  = s1_addr_q[31:LO];

  // --- Miss -------------------------------------------------------------------------------------
  logic       to_wr;                                     // this one needs the write unit
  logic [2:0] s1_size;

  assign to_wr   = evict_q || (!s1_addr_q[31] && s1_we_q);
  assign go      = (state_q == MISS) && !(wr_busy_i && (to_wr || s1_line_out));
  assign install = beat && beat_last_i && s1_addr_q[31] && !err_q && !beat_err_i;

  always_comb begin
    case (s1_strb_q)
      4'b1111:          s1_size = 3'd2;
      4'b0011, 4'b1100: s1_size = 3'd1;
      default:          s1_size = 3'd0;
    endcase
  end

  assign rd_valid_o = (state_q == REQ);
  assign rd_line_o  = s1_addr_q[31];
  assign rd_addr_o  = s1_addr_q[31] ? {s1_addr_q[31:2], 2'b00} : s1_addr_q;
  assign rd_size_o  = s1_addr_q[31] ? 3'd2 : s1_size;

  assign wr_start_o      = go && to_wr;
  assign wr_line_o       = s1_addr_q[31];
  assign wr_addr_o       = s1_addr_q[31] ? {vic_tag_q, s1_set, {LO{1'b0}}} : s1_addr_q;
  assign wr_size_o       = s1_addr_q[31] ? 3'd2 : s1_size;
  assign wr_strb_o       = s1_addr_q[31] ? 4'b1111 : s1_strb_q;
  assign wr_data_o       = s1_wdata_q;
  assign wr_word_valid_o = copied_q;
  assign wr_word_idx_o   = copied_word_q;
  assign wr_word_data_o  = way_rdata[way_q];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      up_q          <= 1'b0;
      state_q       <= LOOKUP;
      s1_valid_q    <= 1'b0;
      s1_cln_q      <= 1'b0;
      s1_we_q       <= 1'b0;
      s1_addr_q     <= '0;
      s1_strb_q     <= '0;
      s1_wdata_q    <= '0;
      way_q         <= 1'b0;
      evict_q       <= 1'b0;
      err_q         <= 1'b0;
      first_q       <= 1'b0;
      inv_pend_q    <= 1'b0;
      cln_lost_q    <= 1'b0;
      vic_tag_q     <= '0;
      word_q        <= '0;
      copy_q        <= 1'b0;
      copied_q      <= 1'b0;
      copy_cnt_q    <= '0;
      copy_word_q   <= '0;
      copied_word_q <= '0;
    end else begin
      up_q <= 1'b1;

      if (take || cln_take) begin
        s1_valid_q <= 1'b1;
        s1_cln_q   <= cln_take;
        s1_we_q    <= !cln_take && req_we_i;
        s1_addr_q  <= cln_take ? {cln_line_i, {LO{1'b0}}} : req_addr_i;
        s1_strb_q  <= req_strb_i;
        s1_wdata_q <= req_wdata_i;
      end else if (s1_done) begin
        s1_valid_q <= 1'b0;
      end

      // The victim goes to the write unit in the order in which the beats will come.
      copied_q      <= copy_q;
      copied_word_q <= copy_word_q;
      if (copy_q) begin
        copy_word_q <= copy_word_q + OFF_W'(1);
        copy_cnt_q  <= copy_cnt_q + (OFF_W+1)'(1);
        if (copy_cnt_q == (OFF_W+1)'(LINE_WORDS - 1)) copy_q <= 1'b0;
      end

      if (beat) begin
        word_q  <= word_q + OFF_W'(1);
        err_q   <= err_q || beat_err_i;
        first_q <= 1'b0;
      end

      if (inv_ack_i) inv_pend_q <= 1'b0;

      // The write of a victim can fail while a clean of that line waits for S1 or is being compared. The
      // line is in no cache then, and the clean has to be answered with the error all the same.
      if (cln_ack_o)                                                               cln_lost_q <= 1'b0;
      else if (wr_done_i && wr_err_i && cln_valid_i && (cln_line_i == wr_line_i)) cln_lost_q <= 1'b1;

      case (state_q)
        LOOKUP: if (s1_valid_q && !s1_done) begin
          way_q     <= (|way_match) ? hit_way : victim;
          vic_tag_q <= way_tag[(|way_match) ? hit_way : victim];
          evict_q   <= s1_addr_q[31] && (hit || !s1_cln_q) && way_valid[(|way_match) ? hit_way : victim] &&
                       way_dirty[(|way_match) ? hit_way : victim];
          word_q    <= s1_addr_q[2 +: OFF_W];
          err_q     <= 1'b0;
          first_q   <= 1'b1;
          // A store, hit or miss, will make the line dirty: the instruction cache has to drop it. It
          // answers in two cycles, long before a line can have come from memory.
          inv_pend_q <= !s1_cln_q && s1_we_q && s1_addr_q[31];
          if (s1_cln_q && !(hit && hit_dirty))  state_q <= WAIT;
          else if (!s1_cln_q && hit)            state_q <= PROBE;
          else                                  state_q <= MISS;
        end
        PROBE: if (inv_ack_i) state_q <= LOOKUP;
        MISS: if (go) begin
          if (evict_q) begin
            copy_q      <= 1'b1;
            copy_cnt_q  <= '0;
            copy_word_q <= word_q;
          end
          if (s1_cln_q || (!s1_addr_q[31] && s1_we_q)) state_q <= WAIT;
          else                                         state_q <= REQ;
        end
        REQ: if (rd_ready_i) state_q <= FILL;
        FILL: if (beat && beat_last_i) state_q <= LOOKUP;
        default: if (s1_done) state_q <= LOOKUP;         // WAIT
      endcase
    end
  end

`ifdef RVP_ASSERT
  logic [LINE_WORDS-1:0] uncopied_q;                     // words of the victim that have not been read yet
  logic [OFF_W-1:0]      start_q;                        // the word a line starts with
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      uncopied_q <= '0;
      start_q    <= '0;
    end else begin
      if (wr_start_o && wr_line_o) uncopied_q <= '1;
      if (copy_q) uncopied_q[copy_word_q] <= 1'b0;
      if (state_q == LOOKUP) start_q <= s1_addr_q[2 +: OFF_W];
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_one_match:  assert (!((state_q == LOOKUP) && s1_valid_q) || ((way_match & (way_match - WAYS'(1))) == '0));
      a_dirty:      assert ((way_dirty & ~way_valid) == '0);
      a_overwrite:  assert (!(beat && s1_addr_q[31]) || !uncopied_q[word_q]);
      a_copy_port:  assert (!(copy_q && rd_now));
      a_beat:       assert (!beat_valid_i || (state_q == FILL));
      a_last:       assert (!beat || !s1_addr_q[31] || (beat_last_i == (word_q + OFF_W'(1) == start_q)));
      a_inv_done:   assert (!install || !inv_pend_q);
      a_one_req:    assert (!take || !s1_valid_q || s1_done);
      a_lost:       assert (!cln_lost_q || cln_valid_i);
      a_probe:      assert ((state_q != PROBE) || (s1_valid_q && s1_we_q && !s1_cln_q));
    end
  end
`endif

endmodule
