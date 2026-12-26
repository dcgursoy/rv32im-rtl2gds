// rvp_rst_sync: two-flop reset synchroniser (docs/spec.md sections 4.8 and 6).
//
// Asserted at once, released at the second clock edge after the pad. A module of its own, so
// that the timing constraints and the netlist checks can find the two flops by name.

module rvp_rst_sync (
  input  logic clk_i,
  input  logic rst_pad_ni,
  output logic rst_sync_no
);
  logic meta_q, sync_q;

  always_ff @(posedge clk_i or negedge rst_pad_ni) begin
    if (!rst_pad_ni) begin
      meta_q <= 1'b0;
      sync_q <= 1'b0;
    end else begin
      meta_q <= 1'b1;
      sync_q <= meta_q;
    end
  end

  assign rst_sync_no = sync_q;
endmodule
