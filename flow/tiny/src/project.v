// Tiny Tapeout wrapper of TINY (docs/spec.md section 10): connects the pins of the shuttle's
// template to rvp_tiny_sys, one to one. No logic here.
//
// SPDX-License-Identifier: Apache-2.0

`default_nettype none

module tt_um_dcgursoy_rv32e (
    input  wire [7:0] ui_in,    // GPIO inputs; [7] also the read-sample option, [6] the external interrupt
    output wire [7:0] uo_out,   // GPIO outputs
    input  wire [7:0] uio_in,   // QSPI Pmod
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,   // 1 = output
    input  wire       ena,      // always 1 while the design is powered
    input  wire       clk,
    input  wire       rst_n
);

  wire rst_sync_n;

  rvp_tiny_sys #(
      .FETCH_DEPTH(@DEPTH@),
      .CLK_HZ     (@CLOCK_HZ@)
  ) u_sys (
      .clk_i      (clk),
      .rst_ni     (rst_n),
      .rst_sync_no(rst_sync_n),
      .ui_in_i    (ui_in),
      .uo_out_o   (uo_out),
      .uio_in_i   (uio_in),
      .uio_out_o  (uio_out),
      .uio_oe_o   (uio_oe)
  );

  wire _unused = &{ena, rst_sync_n, 1'b0};

endmodule

`default_nettype wire
