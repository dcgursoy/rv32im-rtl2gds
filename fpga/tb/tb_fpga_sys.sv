// tb_fpga_sys: runs a program on the FPGA system under Verilator (fpga/README.md) and shows what it
// sends over the serial line.
//
// Plusargs:
//   +hex=FILE      memory image, the same file that goes into the FPGA
//   +press=N       press the reset button in cycle N, whatever is going on, and expect a clean new start
//   +timeout=N     watchdog in cycles (default 5,000,000)
//
// The run passes if the program sets the "passed" LED and nothing complained: the serial line, the
// protocol checker on both core interfaces, and the rule that the block RAM is left alone for some cycles
// before a reset is asserted and until it is released.

module tb_fpga_sys;
  timeunit 1ns;
  timeprecision 1ps;

  parameter int unsigned CLK_HZ = 75_000_000;

  localparam real HALF = 0.5e9 / CLK_HZ;

  string      hexfile;
  longint     cycle = 0, timeout = 5_000_000, press = 0;
  int         errors = 0, quiet = 0;
  logic       clk = 1'b0, button_n = 1'b1;
  bit         started_again = 1'b0;
  logic       tx;
  logic [3:0] led;

  always #(HALF) clk = !clk;

  rvp_fpga_sys #(
    .CLK_HZ       (CLK_HZ),
    .STABLE_CYCLES(100)
  ) dut (
    .clk_i    (clk),
    .run_i    (button_n),
    .uart_tx_o(tx),
    .led_o    (led)
  );

  uart_monitor u_monitor (
    .rx_i   (tx),
    .abort_i(!button_n)
  );

  bus_checker #(.MAX_OUT(3), .PAYLOAD_W(32)) u_icheck (
    .clk_i        (clk),
    .rst_ni       (dut.rst_n),
    .req_valid_i  (dut.imem_req_valid),
    .req_ready_i  (dut.bus_on),
    .req_payload_i(dut.imem_req_addr),
    .rsp_valid_i  (dut.imem_rsp_valid),
    .outstanding_o()
  );
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69)) u_dcheck (
    .clk_i        (clk),
    .rst_ni       (dut.rst_n),
    .req_valid_i  (dut.dmem_req_valid),
    .req_ready_i  (dut.bus_on),
    .req_payload_i({dut.dmem_req_addr, dut.dmem_req_we, dut.dmem_req_strb, dut.dmem_req_wdata}),
    .rsp_valid_i  (dut.dmem_rsp_valid),
    .outstanding_o()
  );

  initial begin
    if (!$value$plusargs("hex=%s", hexfile)) begin
      $display("TB ERROR: +hex=FILE is required");
      $finish;
    end
    void'($value$plusargs("timeout=%d", timeout));
    void'($value$plusargs("press=%d", press));
    $readmemh(hexfile, dut.u_ram.mem);
  end

  // Every flop starts with a random value here, and one that is born in reset takes its reset value at the
  // first clock edge. In the FPGA it has that value from the configuration on. The checkers start then.
  initial begin
    $assertoff;
    @(posedge clk);
    @(negedge clk);
    $asserton;
  end

  // The button is not synchronous to the clock. It stays down for longer than a character takes.
  initial begin
    #1;
    if (press > 0) begin
      wait (cycle >= press);
      #(HALF * 0.77) button_n = 1'b0;
      #(100_000.0) button_n = 1'b1;
      started_again = 1'b1;
      $display("\nTB button pressed in cycle %0d", press);
    end
  end

  always @(posedge clk) begin
    cycle <= cycle + 1;
    if (dut.u_ram.a_en_i || dut.u_ram.b_en_i) begin
      quiet <= 0;
      if (!dut.rst_n || !dut.rst_req_n) begin
        errors++;
        $display("TB ERROR cycle %0d: the block RAM is enabled in reset", cycle);
      end
    end else quiet <= quiet + 1;
    if ((led == 4'd2 || led == 4'd4) && (press == 0 || started_again)) begin
      if (led == 4'd2 && errors + u_monitor.errors == 0) $display("TB PASS cycles=%0d characters=%0d", cycle, u_monitor.count);
      else $display("TB FAIL led=%b errors=%0d cycles=%0d", led, errors + u_monitor.errors, cycle);
      $finish;
    end
    if (cycle > timeout) begin
      $display("\nTB FAIL timeout after %0d cycles", cycle);
      $finish;
    end
  end

  always @(negedge dut.rst_req_n) if (cycle > 0 && quiet < 4) begin
    errors++;
    $display("TB ERROR cycle %0d: reset only %0d cycles after the last access to the block RAM", cycle, quiet);
  end
endmodule
