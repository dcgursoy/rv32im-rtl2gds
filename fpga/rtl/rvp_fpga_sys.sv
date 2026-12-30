// rvp_fpga_sys: the core on an FPGA (fpga/README.md): rvp_full_top as it is in rtl/, block RAM for
// program and data, a serial transmitter, four LEDs. Nothing in here depends on the FPGA family, so the
// same file is simulated with Verilator; the clock generator is in rvp_fpga_top.
//
//   0x8000_0000  RAM, instructions and data
//   0x0200_0000  timer, inside rvp_full_top
//   0x1000_0000  serial port: a store sends its lowest byte, a load gives 1 while one is being sent
//   0x1000_0004  LEDs, bits 3:0
//   0x1000_0008  clock frequency in Hz, read only
//   else         access fault
//
// Every request is accepted at once and answered in the next cycle, as in the simulations that the
// benchmark results come from. The ready of both interfaces is a flop (spec section 4.2, timing note).

module rvp_fpga_sys #(
  parameter int unsigned CLK_HZ        = 75_000_000,
  parameter int unsigned BAUD          = 115_200,
  parameter int unsigned RAM_WORDS     = 32768,
  parameter              RAM_INIT      = "",
  parameter int unsigned STABLE_CYCLES = 16384,
  parameter int unsigned BTB_ENTRIES   = 0         // branch target buffer (docs/predictor.md)
) (
  input  logic       clk_i,
  input  logic       run_i,         // asynchronous; 0 stops and resets the system
  output logic       uart_tx_o,
  output logic [3:0] led_o
);

  localparam int unsigned AW = $clog2(RAM_WORDS);

  logic        rst_req_n, rst_n, bus_on;
  logic        imem_req_valid, imem_rsp_valid, imem_rsp_err;
  logic [31:0] imem_req_addr, imem_rsp_rdata;
  logic        dmem_req_valid, dmem_req_we, dmem_rsp_valid, dmem_rsp_err;
  logic [31:0] dmem_req_addr, dmem_req_wdata, dmem_rsp_rdata;
  logic [3:0]  dmem_req_strb;

  rvp_fpga_start #(
    .STABLE_CYCLES(STABLE_CYCLES)
  ) u_start (
    .clk_i,
    .run_i,
    .rst_no  (rst_req_n),
    .bus_on_o(bus_on)
  );

  rvp_full_top #(
    .BTB_ENTRIES(BTB_ENTRIES)
  ) u_full (
    .clk_i,
    .rst_ni          (rst_req_n),
    .rst_sync_no     (rst_n),
    .irq_ext_i       (1'b0),
    .imem_req_valid_o(imem_req_valid),
    .imem_req_ready_i(bus_on),
    .imem_req_addr_o (imem_req_addr),
    .imem_rsp_valid_i(imem_rsp_valid),
    .imem_rsp_rdata_i(imem_rsp_rdata),
    .imem_rsp_err_i  (imem_rsp_err),
    .dmem_req_valid_o(dmem_req_valid),
    .dmem_req_ready_i(bus_on),
    .dmem_req_addr_o (dmem_req_addr),
    .dmem_req_we_o   (dmem_req_we),
    .dmem_req_strb_o (dmem_req_strb),
    .dmem_req_wdata_o(dmem_req_wdata),
    .dmem_rsp_valid_i(dmem_rsp_valid),
    .dmem_rsp_rdata_i(dmem_rsp_rdata),
    .dmem_rsp_err_i  (dmem_rsp_err)
  );

  // --- Address decode -----------------------------------------------------------------------------
  logic i_take, d_take, i_ram, d_ram, d_dev;

  // The interfaces give byte addresses; everything here works in words and byte lanes.
  logic unused_addr;
  assign unused_addr = ^{imem_req_addr[1:0], dmem_req_addr[1:0]};

  assign i_take = imem_req_valid && bus_on;
  assign d_take = dmem_req_valid && bus_on;
  assign i_ram  = (imem_req_addr[31:AW+2] == (30-AW)'(32'h8000_0000 >> (AW + 2)));
  assign d_ram  = (dmem_req_addr[31:AW+2] == (30-AW)'(32'h8000_0000 >> (AW + 2)));
  assign d_dev  = (dmem_req_addr[31:4] == 28'h1000_000) && (dmem_req_addr[3:2] != 2'd3);

  // --- Memory -------------------------------------------------------------------------------------
  // Both ports are on whenever the bus is: a read that nobody asked for does no harm, and the enable of
  // the block RAM comes straight from the flop that rvp_fpga_start clears before a reset. The write enables
  // look at the request.
  logic [31:0] ram_rdata;

  rvp_fpga_ram #(
    .WORDS(RAM_WORDS),
    .INIT (RAM_INIT)
  ) u_ram (
    .clk_i,
    .a_en_i   (bus_on),
    .a_addr_i (imem_req_addr[AW+1:2]),
    .a_rdata_o(imem_rsp_rdata),
    .b_en_i   (bus_on),
    .b_we_i   (dmem_req_strb & {4{d_take && dmem_req_we && d_ram}}),
    .b_addr_i (dmem_req_addr[AW+1:2]),
    .b_wdata_i(dmem_req_wdata),
    .b_rdata_o(ram_rdata)
  );

  // --- Serial port and LEDs -----------------------------------------------------------------------
  logic       dev_we, tx_busy;
  logic [3:0] led_q;

  assign dev_we = d_take && d_dev && dmem_req_we && dmem_req_strb[0];
  assign led_o  = led_q;

  rvp_fpga_uart_tx #(
    .CLKS_PER_BIT((CLK_HZ + BAUD / 2) / BAUD)
  ) u_uart_tx (
    .clk_i,
    .rst_ni (rst_n),
    .valid_i(dev_we && (dmem_req_addr[3:2] == 2'd0)),
    .data_i (dmem_req_wdata[7:0]),
    .busy_o (tx_busy),
    .tx_o   (uart_tx_o)
  );

  // --- Responses ----------------------------------------------------------------------------------
  logic        d_ram_q;
  logic [31:0] dev_rdata_q;

  always_ff @(posedge clk_i or negedge rst_n) begin
    if (!rst_n) begin
      imem_rsp_valid <= 1'b0;
      imem_rsp_err   <= 1'b0;
      dmem_rsp_valid <= 1'b0;
      dmem_rsp_err   <= 1'b0;
      d_ram_q        <= 1'b0;
      dev_rdata_q    <= '0;
      led_q          <= '0;
    end else begin
      imem_rsp_valid <= i_take;
      imem_rsp_err   <= !i_ram;
      dmem_rsp_valid <= d_take;
      dmem_rsp_err   <= !d_ram && !d_dev;
      d_ram_q        <= d_ram;
      case (dmem_req_addr[3:2])
        2'd0:    dev_rdata_q <= {31'd0, tx_busy};
        2'd1:    dev_rdata_q <= {28'd0, led_q};
        default: dev_rdata_q <= CLK_HZ;
      endcase
      if (dev_we && (dmem_req_addr[3:2] == 2'd1)) led_q <= dmem_req_wdata[3:0];
    end
  end

  assign dmem_rsp_rdata = d_ram_q ? ram_rdata : dev_rdata_q;

endmodule
