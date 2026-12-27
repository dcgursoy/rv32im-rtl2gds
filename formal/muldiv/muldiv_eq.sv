// Equivalence of rvp_muldiv with the reference muldiv_ref.sv at reduced operand width
// (docs/spec.md section 8.4, limit 1; docs/formal.md).
//
// The operation, the operands, the cycle in which the finished instruction leaves EX, and
// commit flushes are free. The properties are proven by induction with a k above the length of the
// operation, or by property-directed reachability where induction takes too long (steps() and
// engine in scripts/muldiv_eq.py), so the proof is not bounded: every completed operation
// in any sequence, with aborts in any cycle, has the right result after the right number of
// cycles.
module muldiv_eq #(
  parameter int unsigned MD_WIDTH = 8,
  parameter int unsigned MUL_STEP = 8
) (
  input logic                clk_i,
  input logic                rst_ni,
  input logic                valid_i,
  input logic [2:0]          op_i,
  input logic [MD_WIDTH-1:0] a_i,
  input logic [MD_WIDTH-1:0] b_i,
  input logic                ex_free_i,     // MEM does not wait
  input logic                flush_i
);
  localparam int unsigned W = MD_WIDTH;

  logic         done, adv;
  logic [W-1:0] y;

  assign adv = valid_i && done && ex_free_i;

  rvp_muldiv #(.MD_WIDTH(MD_WIDTH), .MUL_STEP(MUL_STEP)) dut (
    .clk_i, .rst_ni, .valid_i, .op_i, .a_i, .b_i, .adv_i(adv), .flush_i, .done_o(done), .result_o(y)
  );

  // --- The instruction in EX: it stays, with its operation, until it leaves or is flushed ------
  // The operand inputs stay free after the first cycle: the unit may read them only then.
  logic         busy_q;                     // valid_i has been 1 since the cycle before
  logic [2:0]   op_q;
  logic [W-1:0] a_q, b_q;
  logic [5:0]   age_q;                      // cycles the instruction has been in EX

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      busy_q <= 1'b0;
      op_q   <= '0;
      a_q    <= '0;
      b_q    <= '0;
      age_q  <= '0;
    end else begin
      busy_q <= valid_i && !adv && !flush_i;
      if (!busy_q) begin
        op_q  <= op_i;
        a_q   <= a_i;
        b_q   <= b_i;
        age_q <= 6'd1;
      end else if (age_q != 6'd63) begin
        age_q <= age_q + 6'd1;
      end
    end
  end

  logic first_q = 1'b1;
  always_ff @(posedge clk_i) first_q <= 1'b0;

  always @(*) begin
    m_reset: assume (rst_ni == !first_q);
    if (busy_q) m_stays: assume (valid_i && (op_i == op_q));
    // One run for each multiply operation and one for the four divide operations, so that each
    // solver call holds one reference function. The operation is fixed for the whole run;
    // sequences that mix them are covered by simulation.
`ifdef EQ_DIV
    m_op: assume (op_i[2]);
`else
    m_op: assume (op_i == `EQ_OP);
`endif
  end

  // --- Reference: section 3.1 -----------------------------------------------------------------
  logic [W-1:0] want;

  muldiv_ref #(.W(W), .MUL_STEP(MUL_STEP)) ref_i (.op_i(op_q), .a_i(a_q), .b_i(b_q), .y_o(want));

  // --- Properties -----------------------------------------------------------------------------
  logic [5:0] latency;
  assign latency = op_q[2] ? 6'(W + 3) : 6'(1 + W / MUL_STEP);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_result:  assert (!(busy_q && done) || (y == want));
      p_latency: assert (done == (busy_q && (age_q >= latency - 6'd1)));
      p_first:   assert (busy_q || !done);
      // Ties the state of the unit to the instruction; needed by the induction only.
      i_busy:    assert (busy_q == (dut_state != 3'd0));
      i_first:   assert (!(busy_q && !op_q[2] && (age_q == 6'd1)) ||
                         ((dut_hi == '0) && (dut_lo == b_q) &&
                          (dut_opb == {a_q[W-1] && (op_q[1:0] != 2'b11), a_q})));
      c_div:     cover (busy_q && done && op_q == 3'b100 && a_q[W-1] && !b_q[W-1] && b_q > 3);
      c_abort:   cover (busy_q && !done && flush_i);
      c_held:    cover (busy_q && done && !ex_free_i);
    end
  end

  (* hierconn *) wire [2:0] \dut.state_q ;
  wire [2:0] dut_state = \dut.state_q ;
  (* hierconn *) wire [W:0] \dut.hi_q ;
  (* hierconn *) wire [W-1:0] \dut.lo_q ;
  (* hierconn *) wire [W:0] \dut.opb_q ;
  wire [W:0]   dut_hi  = \dut.hi_q ;
  wire [W-1:0] dut_lo  = \dut.lo_q ;
  wire [W:0]   dut_opb = \dut.opb_q ;
endmodule
