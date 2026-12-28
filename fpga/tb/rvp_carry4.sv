// rvp_carry4: the carry chain cell CARRY4 with its own delay from each input to each output.
//
// Vivado's simulator (2025.2.1) reads these delays from the delay file and uses other ones: mostly that of the
// last line for all bits of a bus. explicit_delays.py therefore puts this module in the place of each
// CARRY4 of the netlist. All times are in ps.
//
//   DELAY[output][input] with the outputs {CO[3:0], O[3:0]} and the inputs {CYINIT, CI, DI[3:0], S[3:0]}
//   includes the wire that leads to the input. 16'hffff: the file has no such path, so the input must not change.
//   USED: the outputs that the file has a path to. The others are X.

`timescale 1ps / 1ps

module rvp_carry4 #(
  parameter logic [7:0]            USED  = '0,
  parameter logic [7:0][9:0][15:0] DELAY = '0
) (
  input  wire       CI, CYINIT,
  input  wire [3:0] DI, S,
  output wire [3:0] CO, O
);
  wire [9:0] in = {CYINIT, CI, DI, S};
  wire [7:0] out;
  assign {CO, O} = out;

  for (genvar j = 0; j < 8; j++) begin : g_out
    if (!USED[j]) begin : g_open
      assign out[j] = 1'bx;
    end else begin : g_used
      localparam int N = j % 4;                              // bit of the chain
      logic [9:0] x = '0;                                    // the inputs as this output sees them
      wire  [N:0] carry;                                     // carry into bit 0 to N

      for (genvar i = 0; i < 10; i++) begin : g_in
        if (i >= 8 || i % 4 < N || i == N || (i == N + 4 && j >= 4)) begin : g_path     // it matters for this output
          initial #1 x[i] = in[i];                           // a constant has no change that could wake up the next line
          if (DELAY[j][i] == 16'hffff) begin : g_none
            always @(in[i]) if ($time > 0) $display("TB ERROR: %m, input %0d changes and has no delay", i);
          end else begin : g_delay
            always @(in[i]) x[i] <= #(DELAY[j][i]) in[i];
          end
        end
      end

      assign carry[0] = x[8] | x[9];
      for (genvar k = 0; k < N; k++) begin : g_carry
        assign carry[k+1] = x[k] ? carry[k] : x[k+4];
      end
      if (j < 4) begin : g_sum
        assign out[j] = x[N] ^ carry[N];
      end else begin : g_co
        assign out[j] = x[N] ? carry[N] : x[N+4];
      end
    end
  end
endmodule
