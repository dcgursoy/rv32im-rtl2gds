// rvp_fpga_start: starts and stops the FPGA system without harm to the block RAM (fpga/README.md).
//
// The core has asynchronous resets. When one is asserted, the addresses at the block RAM change in the
// middle of a cycle, and a 7-series block RAM that is enabled at such a moment can lose its contents
// (AMD UG473, address setup time). So the order is fixed here:
//   stop    bus_on_o falls first: no request is accepted and no RAM port is enabled any more. The
//           reset follows seven cycles later.
//   start   the reset is released, and seven cycles later, when the core has left it, bus_on_o rises.
// Both outputs come from flops, so the assertion of the reset is synchronous to the clock as well.
//
// run_i may change at any time (clock generator locked and button not pressed). It has to be 1 for
// STABLE_CYCLES before a start. A bounce that lasts longer than that is one more clean stop and start.
//
// These flops have no reset. They start with the values given here, which the FPGA's configuration
// loads; nothing in rtl/ relies on that.

module rvp_fpga_start #(
  parameter int unsigned STABLE_CYCLES = 16384
) (
  input  logic clk_i,
  input  logic run_i,
  output logic rst_no,
  output logic bus_on_o
);

  if (STABLE_CYCLES < 11) begin : g_bad_stable_cycles
    $error("rvp_fpga_start: STABLE_CYCLES must be at least 11: the shortest reset is 7 cycles shorter and has to last 4 (spec 4.8)");
  end

  localparam int unsigned CW = $clog2(STABLE_CYCLES + 1);

  (* ASYNC_REG = "TRUE" *) logic [1:0] sync_q;
  logic [CW-1:0] cnt_q;
  logic [7:0]    dly_q;
  logic          rst_q, bus_on_q, stable;

  // Plain "always" below, because the language does not allow a variable of an always_ff block to be
  // written by an initial block as well.
  initial begin
    sync_q   = '0;
    cnt_q    = '0;
    dly_q    = '0;
    rst_q    = 1'b0;
    bus_on_q = 1'b0;
  end

  assign stable = (cnt_q == CW'(STABLE_CYCLES));

  always @(posedge clk_i) begin
    sync_q <= {sync_q[0], run_i};
    if (!sync_q[1])   cnt_q <= '0;
    else if (!stable) cnt_q <= cnt_q + 1'b1;
    dly_q    <= {dly_q[6:0], stable};
    rst_q    <= |dly_q;
    bus_on_q <= &dly_q;
  end

  assign rst_no   = rst_q;
  assign bus_on_o = bus_on_q;

endmodule
