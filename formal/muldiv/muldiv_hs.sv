// Handshake of rvp_muldiv at the full width of 32 bits (docs/spec.md section 8.4).
//
// Start, busy, done, hold and abort, for every sequence of operations: the operation, the
// cycle in which the finished instruction leaves EX, and commit flushes are free. Proven by
// induction, so the statements hold at any depth. What the unit computes is not looked at.
module muldiv_hs #(
  parameter int unsigned MUL_STEP = 8
) (
  input logic        clk_i,
  input logic        rst_ni,
  input logic        valid_i,
  input logic [2:0]  op_i,
  input logic [31:0] a_i,
  input logic [31:0] b_i,
  input logic        ex_free_i,             // MEM does not wait
  input logic        flush_i
);
  logic        done, adv;
  logic [31:0] y;

  assign adv = valid_i && done && ex_free_i;

  rvp_muldiv #(.MD_WIDTH(32), .MUL_STEP(MUL_STEP)) dut (
    .clk_i, .rst_ni, .valid_i, .op_i, .a_i, .b_i, .adv_i(adv), .flush_i, .done_o(done), .result_o(y)
  );

  // The instruction in EX stays, with its operation, until it leaves or is flushed.
  logic       busy_q;                       // it was there in the last cycle already
  logic [2:0] op_q;
  logic [6:0] age_q;                        // cycles it has spent in EX before this one

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      busy_q <= 1'b0;
      op_q   <= '0;
      age_q  <= '0;
    end else begin
      busy_q <= valid_i && !adv && !flush_i;
      op_q   <= op_i;
      if (!valid_i || adv || flush_i) age_q <= '0;
      else if (age_q != 7'd126)       age_q <= age_q + 7'd1;
    end
  end

  logic first_q = 1'b1;
  always_ff @(posedge clk_i) first_q <= 1'b0;

  always @(*) begin
    m_reset: assume (rst_ni == !first_q);
    if (busy_q) m_stays: assume (valid_i && (op_i == op_q));
  end

  // Section 5.11: cycles in EX when MEM does not wait.
  logic [6:0] latency;
  assign latency = op_i[2] ? 7'd35 : 7'(1 + 32 / MUL_STEP);

  (* hierconn *) wire [2:0] \dut.state_q ;
  (* hierconn *) wire [4:0] \dut.cnt_q ;
  wire [2:0] state = \dut.state_q ;
  wire [4:0] cnt   = \dut.cnt_q ;

  always @(posedge clk_i) begin
    if (rst_ni) begin
      // Done in the last cycle of the latency table and from then on until the instruction
      // leaves; never without an instruction, and never early because of an operation before it.
      p_done:   assert (done == (valid_i && (age_q + 7'd1 >= latency)));
      // An abort, like an instruction that leaves, puts the unit back to its starting state.
      p_idle:   assert ((state == 3'd0) == !busy_q);
      // The counter follows the age. Needed by the induction only.
      i_age:    assert ((age_q == 7'd0) == !busy_q);
      i_mul:    assert (!(busy_q && !op_q[2]) || ((state == 3'd1) &&
                        ((age_q >= latency - 7'd1) ? (cnt == 5'd0) : (7'(cnt) == latency - 7'd1 - age_q))));
      i_div:    assert (!(busy_q && op_q[2]) ||
                        ((age_q == 7'd1) ? (state == 3'd2) :
                         (age_q >= 7'd34) ? (state == 3'd4) :
                         ((state == 3'd3) && (7'(cnt) == 7'd33 - age_q))));
    end
  end
endmodule
