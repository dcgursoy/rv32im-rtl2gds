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
  logic [1:0]   cls;
  logic signed [41:0] prod;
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
    .rdata_o(rdata),
    .cls_o  (cls),
    .prod_o (prod)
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

  // The casez decode and the signed multiplication, checked against an if chain and against
  // 64-bit arithmetic.
  task automatic check_ops(input logic [st_pkg::W-1:0] value);
    logic [1:0]         exp_cls;
    logic signed [32:0] a;
    logic signed [8:0]  b;
    longint             la, lb, lp;
    data = value;
    #1;
    if (value[6:0] == 7'b0010011 || value[6:0] == 7'b0110011)      exp_cls = 2'd1;
    else if (value[6:0] == 7'b1100111 || value[6:0] == 7'b1101111) exp_cls = 2'd2;
    else if (value[6:0] == 7'b1100011)                             exp_cls = 2'd3;
    else                                                           exp_cls = 2'd0;
    a  = {item.data[st_pkg::W-1], item.data, 24'h5A5A5A};
    b  = {value[st_pkg::W-1], value};
    la = a;
    lb = b;
    lp = la * lb;
    if (cls !== exp_cls) begin
      $display("FAIL: decode of %02x gave %0d, expected %0d", value, cls, exp_cls);
      errors++;
    end
    if (prod !== lp[41:0]) begin
      $display("FAIL: product for %02x gave %011x, expected %011x", value, prod, lp[41:0]);
      errors++;
    end
  endtask

  task automatic check_ops_all;
    check_ops(8'h13);
    check_ops(8'hb3);
    check_ops(8'he7);
    check_ops(8'h6f);
    check_ops(8'h63);
    check_ops(8'h03);
    check_ops(8'hff);
    check_ops(8'h80);
  endtask

  initial begin
    repeat (2) @(negedge clk);
    rst_n = 1'b1;
    run_one(8'h01, 8'h08);   // rotate left by 3
    check_ops_all();         // multiplicand positive
    run_one(8'h81, 8'h0c);
    run_one(8'hf0, 8'h87);
    check_ops_all();         // multiplicand negative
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
