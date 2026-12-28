// rvp_bus_pins: the wires into a bus pin of a block RAM, with the delay of each, and setup and hold checks for
// each bit.
//
// Vivado's simulator (2025.2.1) reads both from the delay file and does not use them as one would expect:
// the wires of a bus have no delay, and of a bus only bit 0 is checked. explicit_delays.py therefore takes
// the delays and the limits of these pins out of the delay file and puts one of these modules in front of
// each bus pin of the RAMs in the netlist. All times are in ps. Every change arrives, however short it is, as with
// the other wires.

`timescale 1ps / 1ps

module rvp_bus_pins #(
  parameter int                     WIDTH       = 1,
  parameter logic [WIDTH-1:0][15:0] DELAY       = '0,
  parameter int                     CLOCK_DELAY = 0,
  parameter int                     SETUP       = 0,
  parameter int                     HOLD        = 0
) (
  input  wire              [WIDTH-1:0] I,
  input  wire                          C,          // clock at its driver
  input  wire                          EN,         // the checks apply to clock edges with EN = 1
  output logic             [WIDTH-1:0] O
);
  time  changed [WIDTH];
  time  clocked = 0;
  bit   seen = 1'b0;                               // there was a clock edge to hold for
  logic c_pin;

  for (genvar i = 0; i < WIDTH; i++) begin : g_bit
    initial #1 O[i] = I[i];                        // a constant has no change that could wake up the next line
    always @(I[i]) O[i] <= #(DELAY[i]) I[i];
    always @(O[i]) begin
      changed[i] = $time;
      if (seen && $time - clocked < HOLD) report("hold", i, $time - clocked, HOLD);
    end
  end

  always @(C) c_pin <= #(CLOCK_DELAY) C;
  always @(posedge c_pin) begin
    clocked = $time;
    seen    = (EN === 1'b1);
    if (seen) for (int i = 0; i < WIDTH; i++) if ($time - changed[i] < SETUP) report("setup", i, $time - changed[i], SETUP);
  end

  function automatic void report(input string what, input int i, input time got, input int need);
    $display("TB: timing violation in %m, bit %0d at %0t ps: %s of %0d ps, %0d needed", i, $time, what, got, need);
  endfunction
endmodule
