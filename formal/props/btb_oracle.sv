// Stands in for rvp_btb in the proofs of rvp_core: a module of the same name whose answers are free in
// every cycle. It may name any address for any instruction, change its mind from one cycle to
// the next, and never learns. What is proven with it holds for every number of entries and for
// any content, also one that the real buffer can never have. What the buffer itself does is
// proven with btb_props.sv.
//
// An address outside the 16 KiB block of the instruction is more than the real buffer can say.

module rvp_btb #(
  parameter int unsigned ENTRIES = 16
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [31:2] rd_seq_i,
  output logic        rd_hit_o,
  output logic [31:2] rd_target_o,
  input  logic        wr_valid_i,
  input  logic [31:2] wr_seq_i,
  input  logic        wr_jumped_i,
  input  logic        wr_right_i,
  input  logic        wr_taken_i,
  input  logic [31:2] wr_target_i
);
  (* anyseq *) logic        any_hit;
  (* anyseq *) logic [31:2] any_target;
  assign rd_hit_o    = any_hit;
  assign rd_target_o = any_target;
endmodule
