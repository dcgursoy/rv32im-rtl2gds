// rvp_fpga_top: the pins of an Artix-7 board with a 100 MHz oscillator (fpga/README.md): clock
// generator, reset button, serial line, four LEDs. The pin numbers are in fpga/boards/.
//
// The MMCM multiplies the 100 MHz by MULT8/8, which has to give 600 to 1200 MHz in this speed grade,
// and divides the product by DIV8/8.

module rvp_fpga_top #(
  parameter int unsigned MULT8       = 72,
  parameter int unsigned DIV8        = 96,
  parameter              RAM_INIT    = "",
  parameter int unsigned BTB_ENTRIES = 0
) (
  input  logic       clk100_i,
  input  logic       btn_rst_ni,          // 0 while the button is pressed
  output logic       uart_tx_o,
  output logic [3:0] led_o
);

  localparam longint unsigned CLK_HZ = 64'd100_000_000 * 64'(MULT8) / 64'(DIV8);

  logic clk_mmcm, clk, clk_fb, locked;

  MMCME2_BASE #(
    .CLKIN1_PERIOD   (10.0),
    .DIVCLK_DIVIDE   (1),
    .CLKFBOUT_MULT_F (MULT8 / 8.0),
    .CLKOUT0_DIVIDE_F(DIV8 / 8.0)
  ) u_mmcm (
    .CLKIN1   (clk100_i),
    .CLKFBIN  (clk_fb),
    .CLKFBOUT (clk_fb),
    .CLKFBOUTB(),
    .CLKOUT0  (clk_mmcm),
    .CLKOUT0B (),
    .CLKOUT1  (),
    .CLKOUT1B (),
    .CLKOUT2  (),
    .CLKOUT2B (),
    .CLKOUT3  (),
    .CLKOUT3B (),
    .CLKOUT4  (),
    .CLKOUT5  (),
    .CLKOUT6  (),
    .LOCKED   (locked),
    .PWRDWN   (1'b0),
    .RST      (1'b0)
  );

  BUFG u_bufg (
    .I(clk_mmcm),
    .O(clk)
  );

  rvp_fpga_sys #(
    .CLK_HZ     (32'(CLK_HZ)),
    .RAM_INIT   (RAM_INIT),
    .BTB_ENTRIES(BTB_ENTRIES)
  ) u_sys (
    .clk_i    (clk),
    .run_i    (locked && btn_rst_ni),
    .uart_tx_o,
    .led_o
  );

endmodule
