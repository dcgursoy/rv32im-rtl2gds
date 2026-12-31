// rvp_btb: the branch target buffer (docs/predictor.md section 2).
//
// A small table of taken branches and JALs, read by IF and written by EX. What it answers is a
// hint and nothing else: EX compares the address at which IF went on with the right one, so
// any content is safe. That is why tags and targets may be cut short, and why FENCE.I does not
// clear it.
//
// Everything is addressed with the address behind an instruction, A + 4, which is what IF has in
// a register when it needs the answer. PCs are word addresses, bits 31:2.

module rvp_btb #(
  parameter int unsigned ENTRIES = 16
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // read, combinational
  input  logic [31:2] rd_seq_i,
  output logic        rd_hit_o,
  output logic [31:2] rd_target_o,

  // write: what an instruction turned out to do, once for each one that EX resolves
  input  logic        wr_valid_i,
  input  logic [31:2] wr_seq_i,
  input  logic        wr_jumped_i,         // IF went on at a predicted address behind it
  input  logic        wr_right_i,          // and at the right one; only with wr_taken_i
  input  logic        wr_taken_i,          // it is a branch that is taken or a JAL
  input  logic [31:2] wr_target_i          // to this address
);

  localparam int unsigned IW    = $clog2(ENTRIES);
  localparam int unsigned TAG_W = 8;
  localparam int unsigned TGT_W = 12;

  if ((ENTRIES < 4) || (ENTRIES > 64) || ((ENTRIES & (ENTRIES - 1)) != 0)) begin : g_bad_entries
    $error("rvp_btb: ENTRIES must be 4, 8, 16, 32 or 64");
  end

  logic [ENTRIES-1:0]     valid_q, strong_q;
  logic [TAG_W+TGT_W-1:0] data_q [ENTRIES];  // tag and target; without a reset, valid guards them

  logic [IW-1:0]          rd_idx, wr_idx;
  logic [TAG_W-1:0]       rd_tag, wr_tag, tag;
  logic [TGT_W-1:0]       target;

  assign rd_idx = rd_seq_i[2 +: IW];
  assign rd_tag = rd_seq_i[2+IW +: TAG_W];
  assign wr_idx = wr_seq_i[2 +: IW];
  assign wr_tag = wr_seq_i[2+IW +: TAG_W];

  assign {tag, target} = data_q[rd_idx];
  assign rd_hit_o      = valid_q[rd_idx] && (tag == rd_tag);
  assign rd_target_o   = {rd_seq_i[31:2+TGT_W], target};

  // A target in another block cannot be told from here. Such a transfer is not entered, because it would
  // send IF to a wrong address every time.
  logic near, confirm, enter, drop, replace;

  assign near    = wr_target_i[31:2+TGT_W] == wr_seq_i[31:2+TGT_W];
  assign confirm = wr_valid_i && wr_taken_i && wr_right_i;
  assign enter   = wr_valid_i && wr_taken_i && !wr_right_i && near;
  assign drop    = wr_valid_i && wr_jumped_i && !confirm && !enter;

  // An entry whose last prediction was right survives one instruction that speaks against it, be it its own
  // branch that is not taken or another branch that wants the place.
  assign replace = enter && !strong_q[wr_idx];

  always_ff @(posedge clk_i) begin
    if (replace) data_q[wr_idx] <= {wr_tag, wr_target_i[2 +: TGT_W]};
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      valid_q  <= '0;
      strong_q <= '0;
    end else if (confirm) begin
      strong_q[wr_idx] <= 1'b1;
    end else if (enter || drop) begin
      strong_q[wr_idx] <= 1'b0;
      if (!strong_q[wr_idx]) valid_q[wr_idx] <= enter;
    end
  end

  // Address bits above the tag are not kept: see the head of this file.
  logic unused;
  assign unused = &{1'b0, rd_seq_i, wr_seq_i};

endmodule
