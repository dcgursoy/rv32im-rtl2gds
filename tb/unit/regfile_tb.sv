// Unit test of rvp_regfile: random writes and reads against an array, the write-through path
// with its separate bypass data, x0, and the reset values when RF_RESET is 1.
module regfile_tb;
  parameter bit RV32E    = 1'b0;
  parameter bit RF_RESET = 1'b0;
  localparam int NREG = RV32E ? 16 : 32;

  logic clk = 1'b0, rst_n = 1'b0;
  logic we;
  logic [4:0]  waddr, ra1, ra2;
  logic [31:0] wdata, byp, rd1, rd2;
  logic [31:0] model [0:31];
  int errors = 0, checks = 0;

  rvp_regfile #(.RV32E(RV32E), .RF_RESET(RF_RESET)) dut (
    .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(waddr), .wdata_i(wdata), .byp_data_i(byp),
    .raddr1_i(ra1), .rdata1_o(rd1), .raddr2_i(ra2), .rdata2_o(rd2));

  always #5 clk = !clk;

  task automatic check_port(input logic [4:0] ra, input logic [31:0] got);
    logic [31:0] want;
    want = (ra == 0) ? 32'd0 : (we && (ra == waddr)) ? byp : model[ra];
    checks++;
    if (got !== want) begin
      errors++;
      if (errors < 20) $display("regfile_tb: x%0d got %h want %h (we %b x%0d)", ra, got, want, we, waddr);
    end
  endtask

  initial begin
    we = 0; waddr = 0; ra1 = 0; ra2 = 0; wdata = 0; byp = 0;
    for (int i = 0; i < 32; i++) model[i] = 32'd0;
    repeat (2) @(posedge clk);
    #1 rst_n = 1'b1;
    if (RF_RESET) begin
      for (int i = 0; i < NREG; i++) begin
        ra1 = i[4:0]; ra2 = 5'(NREG - 1 - i);
        #1 check_port(ra1, rd1); check_port(ra2, rd2);
      end
    end
    // First write every register, then random traffic.
    for (int n = 0; n < 20000; n++) begin
      @(negedge clk);
      we    = (n < 64) || ($urandom % 4 != 0);
      waddr = (n < 64) ? 5'(n % NREG) : 5'($urandom % NREG);
      if (waddr == 0) we = 1'b0;
      wdata = $urandom;
      byp   = ($urandom % 8 == 0) ? $urandom : wdata;
      ra1   = ($urandom % 4 == 0) ? waddr : 5'($urandom % NREG);
      ra2   = ($urandom % 4 == 0) ? waddr : 5'($urandom % NREG);
      #1;
      if (n >= 64) begin check_port(ra1, rd1); check_port(ra2, rd2); end
      @(posedge clk);
      if (we) model[waddr] = wdata;
    end
    if (errors == 0) $display("UNIT PASS regfile_tb RV32E=%0d RF_RESET=%0d: %0d checks", RV32E, RF_RESET, checks);
    else             $display("UNIT FAIL regfile_tb RV32E=%0d RF_RESET=%0d: %0d of %0d checks", RV32E, RF_RESET, errors, checks);
    $finish;
  end
endmodule
