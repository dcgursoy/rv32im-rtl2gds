// Stands in for rvp_btb in simulations (configuration btbx of scripts/sim.py), as formal/props/btb_oracle.sv does
// in the proofs: a module of the same name whose answers have little to do with the program. The real buffer
// is wrong only when two instructions share an entry and a tag, and those are 16 KiB apart with 16 entries;
// most test programs are shorter. With this one every program meets wrong predictions of every kind, at any moment.
//
// A new answer in every cycle: no hit, the address that this instruction really went to when it was here last (so that some
// predictions are right), an address close by, one somewhere in the 16 KiB, or one where there is no memory. The real
// buffer cannot say the last, the core must not mind.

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
  logic [31:0] dice_q;
  logic [31:2] last_q [64];             // by the low bits of the address, whoever was there last
  logic [63:0] known_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      known_q <= '0;
      dice_q  <= '0;
    end else begin
      dice_q <= $urandom;
      if (wr_valid_i && wr_taken_i) begin
        known_q[wr_seq_i[7:2]] <= 1'b1;
        last_q[wr_seq_i[7:2]]  <= wr_target_i;
      end
    end
  end

  always_comb begin
    rd_hit_o    = (dice_q[2:0] != 3'd0);
    rd_target_o = rd_seq_i;
    case (dice_q[2:0])
      3'd1, 3'd2, 3'd3, 3'd4: begin
        rd_hit_o    = known_q[rd_seq_i[7:2]];
        rd_target_o = last_q[rd_seq_i[7:2]];
      end
      3'd5:    rd_target_o = rd_seq_i + {{26{dice_q[7]}}, dice_q[6:3]};      // up to 16 words before or behind it
      3'd6:    rd_target_o = {rd_seq_i[31:14], dice_q[14:3]};
      3'd7:    rd_target_o = (dice_q[5:3] == 3'd0) ? {8'h40, dice_q[27:6]} : rd_seq_i + 30'(dice_q[4:3]);
      default: ;
    endcase
  end

  logic unused;
  assign unused = &{1'b0, wr_jumped_i, wr_right_i, wr_seq_i[31:8], dice_q[31:28]};
endmodule
