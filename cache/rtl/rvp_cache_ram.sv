// rvp_cache_ram: memory with one read and one write port for tags or data (docs/cache.md section 5).
//
// Both ports are synchronous. The read data stay until the next read. A read of the word that is
// written at the same edge returns the new bytes: the array itself would return the old ones, so
// the written bytes are kept next to it for one read. The contents are not reset.

module rvp_cache_ram #(
  parameter int unsigned LANES  = 4,          // write enables
  parameter int unsigned LANE_W = 8,          // bits per write enable
  parameter int unsigned DEPTH  = 512
) (
  input  logic                      clk_i,

  input  logic                      re_i,
  input  logic [$clog2(DEPTH)-1:0]  raddr_i,
  output logic [LANES*LANE_W-1:0]   rdata_o,

  input  logic [LANES-1:0]          we_i,
  input  logic [$clog2(DEPTH)-1:0]  waddr_i,
  input  logic [LANES*LANE_W-1:0]   wdata_i
);

  logic [LANES*LANE_W-1:0] mem [0:DEPTH-1];
  logic [LANES*LANE_W-1:0] array_q, new_q;
  logic [LANES-1:0]        sel_q;             // lanes that come from new_q

  always_ff @(posedge clk_i) begin
    for (int unsigned i = 0; i < LANES; i++) begin
      if (we_i[i]) mem[waddr_i][i*LANE_W +: LANE_W] <= wdata_i[i*LANE_W +: LANE_W];
    end
    if (re_i) begin
      array_q <= mem[raddr_i];
      new_q   <= wdata_i;
      sel_q   <= (raddr_i == waddr_i) ? we_i : '0;
    end
  end

  always_comb begin
    for (int unsigned i = 0; i < LANES; i++) begin
      rdata_o[i*LANE_W +: LANE_W] = sel_q[i] ? new_q[i*LANE_W +: LANE_W] : array_q[i*LANE_W +: LANE_W];
    end
  end

endmodule
