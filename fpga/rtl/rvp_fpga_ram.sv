// rvp_fpga_ram: program and data memory of the FPGA system (fpga/README.md), in block RAM.
//
// Port A reads for the instruction interface, port B reads and writes for the data interface. Both
// answer in the next cycle. Port B returns the old word when it writes. That matters for port A: in a
// 7-series block RAM with one clock, a read on one port of the word that the other port writes gives
// the old word if the writing port works that way, and an undefined one otherwise. The core may fetch a
// word while it is stored (only FENCE.I orders the two), so fpga/build.tcl checks the mode it got.

module rvp_fpga_ram #(
  parameter int unsigned WORDS = 32768,      // a power of two
  parameter              INIT  = ""          // $readmemh file, 32-bit words from the first address on
) (
  input  logic                     clk_i,

  input  logic                     a_en_i,
  input  logic [$clog2(WORDS)-1:0] a_addr_i,
  output logic [31:0]              a_rdata_o,

  input  logic                     b_en_i,
  input  logic [3:0]               b_we_i,
  input  logic [$clog2(WORDS)-1:0] b_addr_i,
  input  logic [31:0]              b_wdata_i,
  output logic [31:0]              b_rdata_o
);

  (* ram_style = "block" *) logic [31:0] mem [0:WORDS-1];

  // Plain "always" for the write port, because the language does not allow a variable of an always_ff block
  // to be written by an initial block as well.
  initial if (INIT != "") $readmemh(INIT, mem);

  always_ff @(posedge clk_i) begin
    if (a_en_i) a_rdata_o <= mem[a_addr_i];
  end

  always @(posedge clk_i) begin
    if (b_en_i) begin
      for (int i = 0; i < 4; i++) begin
        if (b_we_i[i]) mem[b_addr_i][8*i +: 8] <= b_wdata_i[8*i +: 8];
      end
      b_rdata_o <= mem[b_addr_i];
    end
  end

endmodule
