// rvp_icache: the instruction cache (docs/cache.md sections 4 and 6).
//
// Read only, direct mapped or 2-way, one miss at a time. A fetch is taken into S1 and answered in
// the next cycle on a hit. While a line comes in, fetches on the same line are served from it.
//
// inv: the data cache is about to store into a line that must not stay here. The line is dropped in
// two cycles whatever this cache is doing; a read of that line that is under way becomes stale.

module rvp_icache #(
  parameter int unsigned SETS       = 64,
  parameter int unsigned WAYS       = 2,
  parameter int unsigned LINE_WORDS = 8
) (
  input  logic                           clk_i,
  input  logic                           rst_ni,

  // from the core (docs/spec.md section 4.3)
  input  logic                           req_valid_i,
  output logic                           req_ready_o,
  input  logic [31:0]                    req_addr_i,
  output logic                           rsp_valid_o,
  output logic [31:0]                    rsp_rdata_o,
  output logic                           rsp_err_o,

  // from the data cache: drop this line
  input  logic                           inv_valid_i,
  input  logic [31:2+$clog2(LINE_WORDS)] inv_line_i,
  output logic                           inv_ack_o,

  // to the data cache: memory has to be up to date for this line
  output logic                           cln_valid_o,
  output logic [31:2+$clog2(LINE_WORDS)] cln_line_o,
  input  logic                           cln_ack_i,
  input  logic                           cln_err_i,      // with cln_ack_i: it could not be brought up to date

  // to rvp_axi_rd
  output logic                           rd_valid_o,
  input  logic                           rd_ready_i,
  output logic                           rd_line_o,
  output logic [31:0]                    rd_addr_o,
  input  logic                           beat_valid_i,
  input  logic [31:0]                    beat_data_i,
  input  logic                           beat_err_i,
  input  logic                           beat_last_i
);

  localparam int unsigned OFF_W = $clog2(LINE_WORDS);
  localparam int unsigned IDX_W = $clog2(SETS);
  localparam int unsigned LO    = 2 + OFF_W;             // lowest bit of a line address
  localparam int unsigned TAG_W = 32 - LO - IDX_W;

  if ((WAYS != 1) && (WAYS != 2)) begin : g_bad_ways
    $error("rvp_icache: WAYS must be 1 or 2");
  end
  if ((SETS < 2) || ((SETS & (SETS - 1)) != 0)) begin : g_bad_sets
    $error("rvp_icache: SETS must be a power of two from 2");
  end
  if ((LINE_WORDS != 2) && (LINE_WORDS != 4) && (LINE_WORDS != 8) && (LINE_WORDS != 16)) begin : g_bad_line
    $error("rvp_icache: LINE_WORDS must be 2, 4, 8 or 16");
  end

  typedef enum logic [2:0] {LOOKUP, CLEAN, REQ, FILL, REPLAY} state_t;

  state_t                state_q;
  logic                  up_q;                           // 0 in reset, where ready has to be 0 (rule P8)

  logic                  s1_valid_q, s1_got_q;           // got: the word had come in when S1 was taken
  logic [31:2]           s1_addr_q;

  logic [31:LO]          miss_line_q;                    // the line, or the uncached word's, being read
  logic                  way_q, err_q, stale_q;
  logic [OFF_W-1:0]      word_q;                         // word of the next beat
  logic [LINE_WORDS-1:0] got_q;                          // words that have come in without an error

  // --- The ways ---------------------------------------------------------------------------------
  logic              inv_rd, inv_cmp_q, inv_miss;        // inv reads the tags, then compares
  logic              take, rd_now;                       // S1 takes a fetch; the memories are read for S1
  logic              miss_start, beat, fill_last, install;
  logic [LO+IDX_W-1:2] rd_addr;                          // set and word
  logic [IDX_W-1:0]  tag_raddr, cmp_set;
  logic [TAG_W-1:0]  cmp_tag;
  logic [WAYS-1:0]   way_valid, way_match;
  logic [31:0]       way_rdata [0:WAYS-1];
  logic              victim, hit, hit_way;

  assign inv_rd    = inv_valid_i && !inv_cmp_q;
  assign rd_now    = take || ((state_q == REPLAY) && !inv_rd);
  assign rd_addr   = (state_q == REPLAY) ? s1_addr_q[LO+IDX_W-1:2] : req_addr_i[LO+IDX_W-1:2];
  assign tag_raddr = inv_rd ? inv_line_i[LO +: IDX_W] : rd_addr[LO +: IDX_W];

  // S1 is never compared in the cycle in which inv compares: inv has read the tags one cycle
  // earlier, and S1 can have done so only then. So both use the same comparators.
  assign cmp_set = inv_cmp_q ? inv_line_i[LO +: IDX_W] : s1_addr_q[LO +: IDX_W];
  assign cmp_tag = inv_cmp_q ? inv_line_i[31 -: TAG_W] : s1_addr_q[31 -: TAG_W];

  for (genvar w = 0; w < WAYS; w++) begin : g_way
    logic [SETS-1:0]  valid_q;
    logic [TAG_W-1:0] tag;

    rvp_cache_ram #(.LANES(1), .LANE_W(TAG_W), .DEPTH(SETS)) u_tag (
      .clk_i,
      .re_i   (inv_rd || rd_now),
      .raddr_i(tag_raddr),
      .rdata_o(tag),
      .we_i   (install && (way_q == 1'(w))),
      .waddr_i(miss_line_q[LO +: IDX_W]),
      .wdata_i(miss_line_q[31 -: TAG_W])
    );

    rvp_cache_ram #(.LANES(1), .LANE_W(32), .DEPTH(SETS * LINE_WORDS)) u_data (
      .clk_i,
      .re_i   (rd_now),
      .raddr_i(rd_addr),
      .rdata_o(way_rdata[w]),
      .we_i   (beat && miss_line_q[31] && (way_q == 1'(w))),
      .waddr_i({miss_line_q[LO +: IDX_W], word_q}),
      .wdata_i(beat_data_i)
    );

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        valid_q <= '0;
      end else begin
        if (inv_cmp_q && way_match[w])                      valid_q[cmp_set] <= 1'b0;
        if (miss_start && s1_addr_q[31] && (victim == 1'(w))) valid_q[cmp_set] <= 1'b0;
        if (install && (way_q == 1'(w)))                    valid_q[miss_line_q[LO +: IDX_W]] <= 1'b1;
      end
    end

    assign way_valid[w] = valid_q[cmp_set];
    assign way_match[w] = way_valid[w] && (tag == cmp_tag);
  end

  // --- S1 ---------------------------------------------------------------------------------------
  logic s1_same;                                         // S1 is on the line that is coming in

  if (WAYS == 2) begin : g_two
    logic [SETS-1:0] lru_q;                              // the way to replace next
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        lru_q <= '0;
      end else begin
        if ((state_q == LOOKUP) && s1_valid_q && hit) lru_q[cmp_set] <= !hit_way;
        if (install) lru_q[miss_line_q[LO +: IDX_W]] <= !way_q;
      end
    end
    assign hit_way = way_match[1];
    assign victim  = !way_valid[0] ? 1'b0 : (!way_valid[1] ? 1'b1 : lru_q[cmp_set]);
  end else begin : g_one
    assign hit_way = 1'b0;
    assign victim  = 1'b0;
  end

  assign hit     = s1_addr_q[31] && (|way_match);
  assign beat    = (state_q == FILL) && beat_valid_i;
  assign s1_same = s1_addr_q[31] && (s1_addr_q[31:LO] == miss_line_q) && !stale_q;

  always_comb begin
    rsp_valid_o = 1'b0;
    rsp_err_o   = 1'b0;
    rsp_rdata_o = way_rdata[(state_q == FILL) ? way_q : hit_way];
    if (state_q == LOOKUP) begin
      rsp_valid_o = s1_valid_q && hit;
    end else if (state_q == CLEAN) begin
      rsp_valid_o = cln_ack_i && cln_err_i;              // what memory holds is old: do not run it
      rsp_err_o   = 1'b1;
    end else if (state_q == FILL) begin
      if (s1_same && s1_got_q) begin
        rsp_valid_o = s1_valid_q;
      end else begin
        // the beat with S1's word; an uncached read has one beat, and S1 is waiting for it
        rsp_valid_o = s1_valid_q && beat_valid_i &&
                      (miss_line_q[31] ? (s1_same && (word_q == s1_addr_q[2 +: OFF_W])) : 1'b1);
        rsp_rdata_o = beat_data_i;
        rsp_err_o   = beat_err_i;
      end
    end
  end

  assign req_ready_o = up_q && !inv_rd && (!s1_valid_q || rsp_valid_o) &&
                       ((state_q == LOOKUP) || (state_q == FILL));
  assign take        = req_valid_i && req_ready_o;

  logic unused;
  assign unused = ^req_addr_i[1:0];                      // always 0

  // --- Miss -------------------------------------------------------------------------------------
  assign miss_start  = (state_q == LOOKUP) && s1_valid_q && !hit;
  assign fill_last   = beat && beat_last_i;
  assign inv_miss    = inv_cmp_q && (inv_line_i == miss_line_q);
  assign install     = fill_last && miss_line_q[31] && !err_q && !beat_err_i && !stale_q && !inv_miss;

  assign inv_ack_o   = inv_cmp_q;
  assign cln_valid_o = (state_q == CLEAN);
  assign cln_line_o  = miss_line_q;
  assign rd_valid_o  = (state_q == REQ);
  assign rd_line_o   = miss_line_q[31];
  assign rd_addr_o   = {s1_addr_q, 2'b00};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      up_q        <= 1'b0;
      state_q     <= LOOKUP;
      s1_valid_q  <= 1'b0;
      s1_got_q    <= 1'b0;
      s1_addr_q   <= '0;
      miss_line_q <= '0;
      way_q       <= 1'b0;
      err_q       <= 1'b0;
      stale_q     <= 1'b0;
      word_q      <= '0;
      got_q       <= '0;
      inv_cmp_q   <= 1'b0;
    end else begin
      up_q      <= 1'b1;
      inv_cmp_q <= inv_rd;

      if (take) begin
        s1_valid_q <= 1'b1;
        s1_addr_q  <= req_addr_i[31:2];
        s1_got_q   <= got_q[req_addr_i[2 +: OFF_W]] ||
                      (beat && !beat_err_i && (word_q == req_addr_i[2 +: OFF_W]));
      end else if (rsp_valid_o) begin
        s1_valid_q <= 1'b0;
      end

      // During CLEAN it is not needed: the store that sent inv and the clean go through the data cache
      // one after the other, so the clean is answered after the store and finds the line dirty.
      // REQ lasts one cycle, too short for a store behind the clean to have got as far as its inv.
      if (inv_miss && (state_q == FILL)) stale_q <= 1'b1;

      if (beat) begin
        word_q        <= word_q + OFF_W'(1);
        got_q[word_q] <= !beat_err_i;
        err_q         <= err_q || beat_err_i;
      end

      case (state_q)
        LOOKUP: if (miss_start) begin
          miss_line_q <= s1_addr_q[31:LO];
          way_q       <= victim;
          err_q       <= 1'b0;
          stale_q     <= 1'b0;
          word_q      <= s1_addr_q[2 +: OFF_W];
          got_q       <= '0;
          s1_got_q    <= 1'b0;
          if (s1_addr_q[31]) state_q <= CLEAN;
          else               state_q <= REQ;
        end
        CLEAN: if (cln_ack_i) begin
          if (cln_err_i) state_q <= LOOKUP;
          else           state_q <= REQ;
        end
        REQ: if (rd_ready_i) state_q <= FILL;
        FILL: if (fill_last) begin
          if (s1_valid_q && !rsp_valid_o) state_q <= REPLAY;
          else                            state_q <= LOOKUP;
        end
        default: if (!inv_rd) state_q <= LOOKUP;         // REPLAY
      endcase
    end
  end

`ifdef RVP_ASSERT
  // The word a line starts with, to check the number of beats
  logic [OFF_W-1:0] first_q;
  always_ff @(posedge clk_i) if (miss_start) first_q <= s1_addr_q[2 +: OFF_W];
  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_one_compare: assert (!(inv_cmp_q && (state_q == LOOKUP) && s1_valid_q));
      a_one_match:   assert (!(inv_cmp_q || ((state_q == LOOKUP) && s1_valid_q)) || ((way_match & (way_match - WAYS'(1))) == '0));
      a_req_short:   assert (!((state_q == REQ) && (inv_miss || !rd_ready_i) && miss_line_q[31]));
      a_beat:        assert (!beat_valid_i || (state_q == FILL));
      a_last:        assert (!beat || !miss_line_q[31] || (beat_last_i == (word_q + OFF_W'(1) == first_q)));
    end
  end
`endif

endmodule
