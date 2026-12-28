// tb_fpga_top: the placed and routed netlist with its delays, on a board that has nothing but an
// oscillator (fpga/README.md). For Vivado's simulator; fpga/build.tcl writes the netlist and the delays.
// It passes if the program that was built into the netlist sets the "passed" LED.

`timescale 1ns / 1ps

module tb_fpga_top;
  logic       clk100 = 1'b0, button_n = 1'b1, tx;
  logic [3:0] led;

  // +half=NS makes the oscillator faster than the design is built for: the control that the checks can fail.
  real half;
  initial begin
    if (!$value$plusargs("half=%f", half)) half = 5.0;
    forever #(half) clk100 = !clk100;
  end

  rvp_fpga_top dut (
    .clk100_i  (clk100),
    .btn_rst_ni(button_n),
    .uart_tx_o (tx),
    .led_o     (led)
  );

  uart_monitor u_monitor (
    .rx_i   (tx),
    .abort_i(led === 4'bxxxx)
  );

  // A run takes hours: progress.txt says how far it is. +limit_us=N ends it early.
  int limit_us, progress;
  initial begin
    if (!$value$plusargs("limit_us=%d", limit_us)) limit_us = 0;
    progress = $fopen("progress.txt", "w");
    forever begin
      #100_000 $fdisplay(progress, "%0d us: %0d characters, led=%b", int'($realtime / 1000.0), u_monitor.count, led);
      $fflush(progress);
      if (limit_us != 0 && $realtime >= limit_us * 1000.0) begin
        $display("\nTB: stopped after %0d us", limit_us);
        $finish;
      end
    end
  end

  // The start takes 16384 cycles and then a few microseconds. The program sets the first LED at once, so a
  // design that is dead or full of unknown values is noticed here and not after hours of simulation.
  initial begin
    #400_000;
    if (led !== 4'd1) begin
      $display("\nTB FAIL the program has not started, led=%b", led);
      $finish;
    end
    #40_000_000 $display("\nTB FAIL timeout, led=%b", led);
    $finish;
  end

  // The LED pins have different delays, and the self-test shows other patterns for a moment. So a value
  // counts when it is still there after a microsecond.
  always @(led) begin
    #1000;
    if (led === 4'd2 || led === 4'd4) begin
      if (led === 4'd2 && u_monitor.errors == 0) $display("TB PASS time=%0t characters=%0d", $time, u_monitor.count);
      else $display("TB FAIL led=%b errors=%0d", led, u_monitor.errors);
      $finish;
    end
  end
endmodule
