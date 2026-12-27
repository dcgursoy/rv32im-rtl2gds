// bridge_pin_props: rules for the serial-memory pins of rvp_qspi_bridge, as assertions on the
// pad flops. An ordinary module, used by the simulation testbench and by the formal harness.
//
//   a_oe_ctl      chip selects and SCK are driven from the first cycle after reset
//   a_cs_excl     the flash and RAM A are never selected together
//   a_cs2         RAM B is selected only together with RAM A (the start-up reset frames)
//   a_sck_idle    SCK is low while no chip select is low
//   a_sck_edge    SCK is low in the cycle before and the cycle after any chip-select edge
//   a_cs_high     a chip select that went high stays high for at least two cycles
//   a_ram_low     RAM A's chip select is low for at most RAM_LOW_MAX cycles in a row
//                 (RAM_LOW_MAX = 0 leaves this one out)
//   a_ram_clocks  a RAM frame has the SCK pulses of a whole command: 8 + 6 + 6 + 8 for a read,
//                 8 + 6 + 2, 4 or 8 for a write of 1, 2 or 4 bytes, 2 or 8 for a reset command
//   a_sd23_oe     SD2 and SD3 share an output enable
//   a_oe_rst      nothing is driven in the first cycle after reset (the enables reset to 0)
//   a_oe_sd       the data lines are not driven before the chip selects have been high for a cycle

module bridge_pin_props #(
  parameter int unsigned RAM_LOW_MAX = 57
) (
  input logic       clk_i,
  input logic       rst_ni,
  input logic [7:0] uio_out_i,
  input logic [7:0] uio_oe_i
);
  logic cs0n, cs1n, cs2n, sck;
  assign cs0n = uio_out_i[0];
  assign cs1n = uio_out_i[6];
  assign cs2n = uio_out_i[7];
  assign sck  = uio_out_i[3];

  logic       first_q, second_q;       // first and second cycle after reset
  logic       p_cs0n, p_cs1n, p_cs2n, p_sck;
  logic [1:0] hi0_q, hi1_q, hi2_q;     // cycles high so far, saturating at 3
  logic [7:0] low1_q;                  // cycles RAM A's select has been low before this one
  logic [5:0] ck1_q;                   // SCK pulses since RAM A was selected

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      first_q  <= 1'b1;
      second_q <= 1'b0;
      p_cs0n  <= 1'b1;
      p_cs1n  <= 1'b1;
      p_cs2n  <= 1'b1;
      p_sck   <= 1'b0;
      hi0_q   <= 2'd3;
      hi1_q   <= 2'd3;
      hi2_q   <= 2'd3;
      low1_q  <= '0;
      ck1_q   <= '0;
    end else begin
      first_q  <= 1'b0;
      second_q <= first_q;
      p_cs0n  <= cs0n;
      p_cs1n  <= cs1n;
      p_cs2n  <= cs2n;
      p_sck   <= sck;
      hi0_q   <= !cs0n ? 2'd0 : ((hi0_q == 2'd3) ? 2'd3 : hi0_q + 2'd1);
      hi1_q   <= !cs1n ? 2'd0 : ((hi1_q == 2'd3) ? 2'd3 : hi1_q + 2'd1);
      hi2_q   <= !cs2n ? 2'd0 : ((hi2_q == 2'd3) ? 2'd3 : hi2_q + 2'd1);
      low1_q  <= cs1n ? 8'd0 : ((low1_q == 8'hFF) ? 8'hFF : low1_q + 8'd1);
      ck1_q   <= cs1n ? 6'd0 : ck1_q + 6'(sck && !p_sck && (ck1_q != 6'h3F));
    end
  end

  logic cs_edge;
  assign cs_edge = (cs0n != p_cs0n) || (cs1n != p_cs1n) || (cs2n != p_cs2n);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_oe_ctl:   assert (first_q || (uio_oe_i[0] && uio_oe_i[3] && uio_oe_i[6] && uio_oe_i[7]));
      a_oe_rst:   assert (!first_q || (uio_oe_i == 8'h00));
      a_oe_sd:    assert (!second_q || ({uio_oe_i[5:4], uio_oe_i[2:1]} == 4'h0));
      a_cs_excl:  assert (cs0n || cs1n);
      a_cs2:      assert (cs2n || !cs1n);
      a_sck_idle: assert (!(cs0n && cs1n && cs2n) || !sck);
      a_sck_edge: assert (!cs_edge || (!sck && !p_sck));
      a_cs0_high: assert (!(p_cs0n && !cs0n) || (hi0_q >= 2'd2));
      a_cs1_high: assert (!(p_cs1n && !cs1n) || (hi1_q >= 2'd2));
      a_cs2_high: assert (!(p_cs2n && !cs2n) || (hi2_q >= 2'd2));
      if (RAM_LOW_MAX != 0) a_ram_low: assert (cs1n || (low1_q < 8'(RAM_LOW_MAX)));
      a_ram_clocks: assert (!(cs1n && !p_cs1n) ||
                            (p_cs2n ? ((ck1_q == 6'd28) || (ck1_q == 6'd16) || (ck1_q == 6'd18) || (ck1_q == 6'd22))
                                    : ((ck1_q == 6'd2) || (ck1_q == 6'd8))));
      a_sd23_oe:  assert (uio_oe_i[4] == uio_oe_i[5]);
    end
  end
endmodule
