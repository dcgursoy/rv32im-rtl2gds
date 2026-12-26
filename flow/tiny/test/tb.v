// The chip on its board: the shuttle's pins of tt_um_dcgursoy_rv32e, the QSPI Pmod with the flash
// and the two RAMs, and the program of sw/tiny/selftest.S in the flash. test.py drives the clock,
// the reset and ui_in and watches uo_out. Runs on the RTL and on the gate-level netlist, so it
// looks at pins only.
`default_nettype none
`timescale 1ns / 1ps

module tb ();

  // Pins and memories only: a dump of the whole netlist over some 100,000 cycles would be large.
  initial begin
    $dumpfile("tb.fst");
    $dumpvars(1, tb);
    #1;
  end

  reg        clk;
  reg        rst_n;
  reg        ena;
  reg  [7:0] ui_in;
  wire [7:0] uio_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  tt_um_dcgursoy_rv32e user_project (
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

  // From the chip's flop to the memories and back to its input flop, each way in ns. test.py sets it.
  real delay = 5.0;

  reg [7:0] pad_o = 8'h00, pad_oe = 8'h00;
  // Each pin by itself: with the delays of the layout the pins leave their unknown state at power-up one
  // after the other, and a copy of all eight would pass on the unknown level of a pin that has not changed yet.
  genvar g;
  generate
    for (g = 0; g < 8; g = g + 1) begin : pads
      always @(uio_out[g]) pad_o[g]  <= #(delay) uio_out[g];
      always @(uio_oe[g])  pad_oe[g] <= #(delay) uio_oe[g];
    end
  endgenerate

  // The Pmod pulls its chip selects up.
  wire       cs0_n = pad_oe[0] ? pad_o[0] : 1'b1;
  wire       cs1_n = pad_oe[6] ? pad_o[6] : 1'b1;
  wire       cs2_n = pad_oe[7] ? pad_o[7] : 1'b1;
  wire       sck   = pad_oe[3] ? pad_o[3] : 1'b0;
  wire [3:0] sd;
  assign sd[0] = pad_oe[1] ? pad_o[1] : 1'bz;
  assign sd[1] = pad_oe[2] ? pad_o[2] : 1'bz;
  assign sd[2] = pad_oe[4] ? pad_o[4] : 1'bz;
  assign sd[3] = pad_oe[5] ? pad_o[5] : 1'bz;

  spi_flash_model #(.START_STATE(1)) flash (.cs_n(cs0_n), .sck(sck), .sd(sd));
  spi_psram_model #(.START_STATE(1)) ram_a (.cs_n(cs1_n), .sck(sck), .sd(sd));
  spi_psram_model #(.START_STATE(1)) ram_b (.cs_n(cs2_n), .sck(sck), .sd(sd));

  wire [7:0] board = {cs2_n, cs1_n, sd[3], sd[2], sck, sd[1], sd[0], cs0_n};
  reg  [7:0] board_late;
  always @(board) board_late <= #(delay) board;
  assign uio_in = board_late;

  // The chip starts without knowing the state of the memories, and a reset may cut any frame. The
  // models count what they ignore then, and report every other violation of the data sheets: from
  // the third frame of the RAMs and the second frame of the flash after a reset.
  integer ram_frames = 0, flash_frames = 0;
  always @(posedge cs1_n) if (rst_n) ram_frames = ram_frames + 1;
  always @(posedge cs0_n) if (rst_n) flash_frames = flash_frames + 1;
  always @(negedge rst_n) begin
    ram_frames   = 0;
    flash_frames = 0;
  end
  always @(ram_frames or flash_frames or rst_n) begin
    #1;
    flash.recovery = !rst_n || (flash_frames < 1);
    ram_a.recovery = !rst_n || (ram_frames < 2);
    ram_b.recovery = !rst_n || (ram_frames < 2);
  end

  wire [31:0] violations = flash.errors + ram_a.errors + ram_b.errors;

  // +pins=FILE writes the chip's outputs in the middle of every clock cycle after the first reset, to
  // compare the netlist with the RTL.
  reg [8*200:1] pins_file;
  integer       pins = 0;
  initial if ($value$plusargs("pins=%s", pins_file)) pins = $fopen(pins_file, "w");
  always @(negedge clk) if (pins != 0) $fdisplay(pins, "%b %b %b %b", rst_n, uo_out, uio_oe, uio_out);

  // Delays of the layout from the flow's SDF file; needs the simulator's option for specify blocks.
`ifdef SDF_FILE
  initial $sdf_annotate(`SDF_FILE, user_project);
`endif

  // Program: 32-bit words, little-endian.
  reg [31:0] image[0:1023];
  integer    i, k;
  initial begin
    for (i = 0; i < 1024; i = i + 1) image[i] = 32'hFFFFFFFF;
    $readmemh("selftest.hex", image);
    #2;
    for (i = 0; i < 1024; i = i + 1)
      for (k = 0; k < 4; k = k + 1) flash.poke(4 * i + k, image[i][8*k+:8]);
  end

  // test.py: 1 a flash with its quad-enable bit set, 0 one as it leaves the factory
  reg quad = 1'b1;
  always @(quad) flash.sr2[1] = quad;

endmodule

`default_nettype wire
