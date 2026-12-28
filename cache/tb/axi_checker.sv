// axi_checker: AXI4 rules on the pins of the manager port (docs/cache.md section 2).
//
// An ordinary module on the pins, like tb/bus_checker.sv, used in simulation and in the proofs. The
// manager's rules are assertions. The subordinate's are assertions on the testbench's memory, or
// with SUB_ASSUME = 1 assumptions of a proof.
//
//   X1  valid and payload stay until the handshake            X4  beats and WLAST
//   X3  valids low in reset and in the first cycle after it   X5  legal bursts, no 4 KiB crossing
//   X6  one read per ID and one write outstanding
// and, because it is the only thing this design sends: write strobes only on the lanes of the size.

module axi_checker #(
  parameter int unsigned LINE_WORDS = 8,
  parameter bit          SUB_ASSUME = 1'b0
) (
  input logic        clk_i, rst_ni,
  input logic        arvalid_i, arready_i, arid_i,
  input logic [31:0] araddr_i,
  input logic [7:0]  arlen_i,
  input logic [2:0]  arsize_i,
  input logic [1:0]  arburst_i,
  input logic [3:0]  arcache_i,
  input logic [2:0]  arprot_i,
  input logic        rvalid_i, rready_i, rid_i,
  input logic [31:0] rdata_i,
  input logic [1:0]  rresp_i,
  input logic        rlast_i,
  input logic        awvalid_i, awready_i, awid_i,
  input logic [31:0] awaddr_i,
  input logic [7:0]  awlen_i,
  input logic [2:0]  awsize_i,
  input logic [1:0]  awburst_i,
  input logic [3:0]  awcache_i,
  input logic [2:0]  awprot_i,
  input logic        wvalid_i, wready_i,
  input logic [31:0] wdata_i,
  input logic [3:0]  wstrb_i,
  input logic        wlast_i,
  input logic        bvalid_i, bready_i, bid_i,
  input logic [1:0]  bresp_i
);

  localparam int unsigned OFF_W = $clog2(LINE_WORDS);

  // A simulated flop takes its asynchronous reset at an edge, so before the first clock edge the pins
  // can hold anything (tb/tb_top.sv).
  logic powered = 1'b0;
  always @(posedge clk_i) powered <= 1'b1;

  // What was presented and not taken in the last cycle
  logic        ar_held_q, r_held_q, aw_held_q, w_held_q, b_held_q, first_q;
  logic [52:0] ar_q, aw_q;
  logic [35:0] r_q;
  logic [36:0] w_q;
  logic [2:0]  b_q;

  // Outstanding transactions
  logic [1:0]  rd_open_q;                 // per ID
  logic [7:0]  rd_left_q [0:1];           // beats after the next one
  logic        aw_open_q, wdone_q;        // address taken; last data beat taken; both until the response
  logic [7:0]  aw_len_q, w_cnt_q;         // data beats taken so far
  logic [3:0]  lanes_q;

  function automatic logic [3:0] lanes(input logic [1:0] a, input logic [2:0] size);
    case (size)
      3'd0:    lanes = 4'b0001 << a;
      3'd1:    lanes = a[1] ? 4'b1100 : 4'b0011;
      default: lanes = 4'b1111;
    endcase
  endfunction

  // A line, as WRAP or INCR, or one beat of at most a word with an aligned address
  function automatic logic legal(input logic [31:0] a, input logic [7:0] len, input logic [2:0] size, input logic [1:0] burst,
                                 input logic [3:0] attr, input logic wrap);
    if (len == 8'd0) begin
      legal = (burst == 2'b01) && (attr == 4'b0000) && !a[31] &&
              ((size == 3'd0) || ((size == 3'd1) && !a[0]) || ((size == 3'd2) && (a[1:0] == 2'b00)));
    end else begin
      legal = (len == 8'(LINE_WORDS - 1)) && (size == 3'd2) && (attr == 4'b1111) && a[31] &&
              (wrap ? ((burst == 2'b10) && (a[1:0] == 2'b00)) : ((burst == 2'b01) && (a[1+OFF_W:0] == '0)));
    end
  endfunction

  logic ar_hs, r_hs, aw_hs, w_hs, b_hs;
  assign ar_hs = arvalid_i && arready_i;
  assign r_hs  = rvalid_i && rready_i;
  assign aw_hs = awvalid_i && awready_i;
  assign w_hs  = wvalid_i && wready_i;
  assign b_hs  = bvalid_i && bready_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      first_q      <= 1'b1;
      ar_held_q    <= 1'b0;
      r_held_q     <= 1'b0;
      aw_held_q    <= 1'b0;
      w_held_q     <= 1'b0;
      b_held_q     <= 1'b0;
      ar_q         <= '0;
      aw_q         <= '0;
      r_q          <= '0;
      w_q          <= '0;
      b_q          <= '0;
      rd_open_q    <= 2'b00;
      rd_left_q[0] <= '0;
      rd_left_q[1] <= '0;
      aw_open_q    <= 1'b0;
      wdone_q      <= 1'b0;
      aw_len_q     <= '0;
      w_cnt_q      <= '0;
      lanes_q      <= 4'b1111;
    end else begin
      first_q   <= 1'b0;
      ar_held_q <= arvalid_i && !arready_i;
      r_held_q  <= rvalid_i && !rready_i;
      aw_held_q <= awvalid_i && !awready_i;
      w_held_q  <= wvalid_i && !wready_i;
      b_held_q  <= bvalid_i && !bready_i;
      ar_q      <= {arid_i, araddr_i, arlen_i, arsize_i, arburst_i, arcache_i, arprot_i};
      aw_q      <= {awid_i, awaddr_i, awlen_i, awsize_i, awburst_i, awcache_i, awprot_i};
      r_q       <= {rid_i, rdata_i, rresp_i, rlast_i};
      w_q       <= {wdata_i, wstrb_i, wlast_i};
      b_q       <= {bid_i, bresp_i};
      if (r_hs) begin
        rd_left_q[rid_i] <= rd_left_q[rid_i] - 8'd1;
        if (rlast_i) rd_open_q[rid_i] <= 1'b0;
      end
      if (ar_hs) begin
        rd_open_q[arid_i] <= 1'b1;
        rd_left_q[arid_i] <= arlen_i;
      end
      if (b_hs) begin
        aw_open_q <= 1'b0;
        wdone_q   <= 1'b0;
        w_cnt_q   <= '0;
      end
      if (aw_hs) begin
        aw_open_q <= 1'b1;
        aw_len_q  <= awlen_i;
        lanes_q   <= lanes(awaddr_i[1:0], awsize_i);
      end
      if (w_hs) begin
        w_cnt_q <= w_cnt_q + 8'd1;
        if (wlast_i) wdone_q <= 1'b1;
      end
    end
  end

  // The data beats may come before the address. Length and lanes are checked as soon as both are known.
  logic [7:0] wlen_now;
  logic [3:0] lanes_now;
  assign wlen_now  = aw_open_q ? aw_len_q : awlen_i;
  assign lanes_now = aw_open_q ? lanes_q : lanes(awaddr_i[1:0], awsize_i);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_x1_ar: assert (!ar_held_q || (arvalid_i && (ar_q == {arid_i, araddr_i, arlen_i, arsize_i, arburst_i, arcache_i, arprot_i})));
      a_x1_aw: assert (!aw_held_q || (awvalid_i && (aw_q == {awid_i, awaddr_i, awlen_i, awsize_i, awburst_i, awcache_i, awprot_i})));
      a_x1_w:  assert (!w_held_q || (wvalid_i && (w_q == {wdata_i, wstrb_i, wlast_i})));
      a_x3:    assert (!first_q || !(arvalid_i || awvalid_i || wvalid_i));
      a_x4:    assert (!wvalid_i || !(awvalid_i || aw_open_q) || (wlast_i == (w_cnt_q == wlen_now)));
      a_wlone: assert (!wvalid_i || awvalid_i || aw_open_q);        // this design never sends data ahead of the address valid
      a_strb:  assert (!wvalid_i || !(awvalid_i || aw_open_q) || (((wstrb_i & ~lanes_now) == 4'b0000) && (wstrb_i != 4'b0000)));
      a_x5_ar: assert (!arvalid_i || legal(araddr_i, arlen_i, arsize_i, arburst_i, arcache_i, 1'b1));
      a_x5_aw: assert (!awvalid_i || legal(awaddr_i, awlen_i, awsize_i, awburst_i, awcache_i, 1'b0));
      a_prot:  assert ((!arvalid_i || (arprot_i == {!arid_i, 2'b01})) && (!awvalid_i || ((awprot_i == 3'b001) && awid_i)));
      a_ifull: assert (!arvalid_i || arid_i || (arsize_i == 3'd2));
      a_x6_ar: assert (!arvalid_i || !rd_open_q[arid_i]);
      a_x6_aw: assert (!awvalid_i || !aw_open_q);
      a_x6_w:  assert (!wvalid_i || !wdone_q);
    end else begin
      a_x3_reset: assert (!powered || !(arvalid_i || awvalid_i || wvalid_i));
    end
  end

  // The subordinate: responses only to what was asked for, all beats, stable until taken
  logic s_x1_r, s_x1_b, s_r, s_b, s_reset;
  assign s_x1_r  = !r_held_q || (rvalid_i && (r_q == {rid_i, rdata_i, rresp_i, rlast_i}));
  assign s_x1_b  = !b_held_q || (bvalid_i && (b_q == {bid_i, bresp_i}));
  assign s_r     = !rvalid_i || (rd_open_q[rid_i] && (rlast_i == (rd_left_q[rid_i] == 8'd0)));
  assign s_b     = !bvalid_i || (aw_open_q && wdone_q && bid_i);
  assign s_reset = !rvalid_i && !bvalid_i;

  if (SUB_ASSUME) begin : g_assume
    always @(posedge clk_i) begin
      if (rst_ni) begin
        m_x1_r: assume (s_x1_r);
        m_x1_b: assume (s_x1_b);
        m_r:    assume (s_r);
        m_b:    assume (s_b);
      end
    end
  end else begin : g_assert
    always @(posedge clk_i) begin
      if (rst_ni) begin
        a_sub_x1_r: assert (s_x1_r);
        a_sub_x1_b: assert (s_x1_b);
        a_sub_r:    assert (s_r);
        a_sub_b:    assert (s_b);
      end else begin
        a_sub_reset: assert (!powered || s_reset);
      end
    end
  end

endmodule
