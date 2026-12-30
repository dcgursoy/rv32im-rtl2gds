// Proof that rvp_btb is the buffer of docs/predictor.md section 2, in all five sizes at once. The statements
// are in btb_inside.svh.
//
// The proofs of the core do not need this: there btb_oracle.sv stands in for the buffer, and any answer is
// safe. Proven here is that the answers are the promised ones, so that the cycles that are saved are no
// accident. Nothing is assumed: every input is free in every cycle.

module btb_props (
  input logic        clk_i,
  input logic        rst_again,               // the reset may come back at any time
  input logic [31:2] rd_seq, wr_seq, wr_target,
  input logic        wr_valid, wr_jumped, wr_right, wr_taken
);
  logic rst_ni;
  assign rst_ni = !$initstate && !rst_again;

  for (genvar g = 2; g <= 6; g++) begin : g_size
    logic        hit;
    logic [31:2] target;
    rvp_btb #(
      .ENTRIES(1 << g)
    ) dut (
      .clk_i,
      .rst_ni,
      .rd_seq_i   (rd_seq),
      .rd_hit_o   (hit),
      .rd_target_o(target),
      .wr_valid_i (wr_valid),
      .wr_seq_i   (wr_seq),
      .wr_jumped_i(wr_jumped),
      .wr_right_i (wr_right),
      .wr_taken_i (wr_taken),
      .wr_target_i(wr_target)
    );
  end
endmodule
