// uart_monitor: prints what comes over a serial line (8 data bits, no parity, one stop bit).
//
// It measures in time, not in clock cycles of the design. The length of every start bit that is followed by
// a 1 has to be right within 1 %, so a wrong divider in the transmitter is an error even where a receiver
// could still read the characters. While abort_i is 1 a character may be cut off without an error.

module uart_monitor #(
  parameter real BAUD = 115_200.0
) (
  input logic rx_i,
  input logic abort_i
);
  timeunit 1ns;
  timeprecision 1ps;

  localparam real BIT = 1.0e9 / BAUD;

  int         errors = 0, count = 0;
  logic [7:0] data;
  bit         cut;

  realtime    fall = 0;
  bit         in_start = 1'b0;

  always @(posedge abort_i) cut = 1'b1;

  // Runs next to the reader below: the start bit ends where the line rises, if bit 0 is a 1.
  always @(posedge rx_i) if (in_start) begin
    in_start = 1'b0;
    if (!cut && $realtime - fall < BIT * 1.5 && ($realtime - fall < BIT * 0.99 || $realtime - fall > BIT * 1.01)) begin
      errors++;
      $display("\nTB ERROR: a start bit of %0.0f ns instead of %0.0f ns", $realtime - fall, BIT);
    end
  end

  initial forever begin
    @(negedge rx_i);
    cut = abort_i;
    fall = $realtime;
    in_start = 1'b1;
    #(BIT * 0.5);
    if (rx_i !== 1'b0 && !cut) begin
      errors++;
      $display("\nTB ERROR: a start bit of less than half a bit");
    end
    for (int i = 0; i < 8; i++) begin
      #(BIT);
      data[i] = rx_i;
    end
    #(BIT);
    if (!cut) begin
      if (rx_i !== 1'b1 || $isunknown(data)) begin
        errors++;
        $display("\nTB ERROR: framing");
      end else begin
        count++;
        if (data != 8'h0D) $write("%c", data);
      end
    end
  end
endmodule
