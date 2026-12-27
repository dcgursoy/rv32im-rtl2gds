// tb_fpga_top: the placed and routed netlist with its delays, on a board that has nothing but an
// oscillator (fpga/README.md). For Vivado's simulator; fpga/build.tcl writes the netlist and the delays.
// It passes if the program that was built into the netlist sets the "passed" LED.

`timescale 1ns / 1ps

module tb_fpga_top;
  logic       clk100 = 1'b0, button_n = 1'b1, tx;
  logic [3:0] led;

  always #5 clk100 = !clk100;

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

  initial begin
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
