// Self-checking testbench for sv_subset.sv, written so that both Verilator (--binary
// --timing) and Icarus Verilog (-g2012) can run it unchanged. Prints SELFTEST PASS or FAIL.
`timescale 1ns / 1ps

module sv_subset_tb;
  logic         clk = 1'b0;
  logic         rst_n = 1'b0;
  logic         start = 1'b0;
  logic [st_pkg::W-1:0] data = '0;
  st_pkg::item_t item;
  logic         done;
  logic [st_pkg::W-1:0] rdata;
  int           errors = 0;

  st_top #(
    .STEPS (3),
    .ROTATE(1'b1)
  ) dut (
    .clk_i  (clk),
    .rst_ni (rst_n),
    .start_i(start),
    .data_i (data),
    .item_o (item),
    .done_o (done),
    .rdata_o(rdata)
  );

  always #5 clk = ~clk;

  task automatic run_one(input logic [st_pkg::W-1:0] value, input logic [st_pkg::W-1:0] expect_value);
    @(negedge clk);
    data  = value;
    start = 1'b1;
    @(negedge clk);
    start = 1'b0;
    // three rotate steps, then the DONE cycle
    repeat (3) @(negedge clk);
    if (!done) begin
      $display("FAIL: done not set for input %02x", value);
      errors++;
    end
    if (item.data !== expect_value) begin
      $display("FAIL: input %02x gave %02x, expected %02x", value, item.data, expect_value);
      errors++;
    end
    // the result is written to register data[1:0] in the DONE cycle; read it back
    data = expect_value;
    @(negedge clk);
    if (rdata !== expect_value) begin
      $display("FAIL: register read %02x, expected %02x", rdata, expect_value);
      errors++;
    end
    if (item.valid !== 1'b0) begin
      $display("FAIL: item still valid after DONE");
      errors++;
    end
  endtask

  initial begin
    repeat (2) @(negedge clk);
    rst_n = 1'b1;
    run_one(8'h01, 8'h08);   // rotate left by 3
    run_one(8'h81, 8'h0c);
    run_one(8'hf0, 8'h87);
    if (errors == 0) $display("SELFTEST PASS");
    else             $display("SELFTEST FAIL (%0d errors)", errors);
    $finish;
  end

  initial begin
    #5000;
    $display("SELFTEST FAIL (timeout)");
    $finish;
  end
endmodule
