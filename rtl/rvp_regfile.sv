// rvp_regfile: integer register file (docs/spec.md sections 5.4 and 6).
//
// 31 registers, or 15 with RV32E; x0 has no storage. Two combinational read ports and one
// write port. A read of the register being written returns byp_data_i instead (write-through).
// The bypass data is a separate input on purpose: the core drives it with the MEM/WB result
// register, which differs from the write-port data while WB holds a CSR instruction. Section
// 5.4 explains why that difference is harmless.
//
// RF_RESET selects flops with or without an asynchronous reset (section 6). Without it the
// registers hold unknown values until they are written.

module rvp_regfile #(
  parameter bit RV32E    = 1'b0,
  parameter bit RF_RESET = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  // write port; the caller never asserts we_i with waddr_i = 0
  input  logic        we_i,
  input  logic [4:0]  waddr_i,
  input  logic [31:0] wdata_i,
  input  logic [31:0] byp_data_i,
  // read ports
  input  logic [4:0]  raddr1_i,
  output logic [31:0] rdata1_o,
  input  logic [4:0]  raddr2_i,
  output logic [31:0] rdata2_o
);

  localparam int unsigned AW   = RV32E ? 4 : 5;
  localparam int unsigned NREG = 1 << AW;

  logic [31:0] reg_q [1:NREG-1];

  // Upper address bits that an RV32E register file does not look at. The write address never has
  // them set, because the decoder makes a carrier of any instruction that names x16 to x31. The
  // read addresses are raw instruction bits and may have them set in a format that has no such
  // register field; the core then does not use the value read.
  logic unused_addr;
  assign unused_addr = ^{waddr_i, raddr1_i, raddr2_i};

  if (RF_RESET) begin : g_rst
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        for (int i = 1; i < NREG; i++) reg_q[i] <= '0;
      end else if (we_i) begin
        for (int i = 1; i < NREG; i++) begin
          if (waddr_i[AW-1:0] == AW'(i)) reg_q[i] <= wdata_i;
        end
      end
    end
  end else begin : g_norst
    logic unused_rst;
    assign unused_rst = rst_ni;
    always_ff @(posedge clk_i) begin
      if (we_i) begin
        for (int i = 1; i < NREG; i++) begin
          if (waddr_i[AW-1:0] == AW'(i)) reg_q[i] <= wdata_i;
        end
      end
    end
  end

  // Reads. The loop form gives x0 its constant 0 without a storage element.
  always_comb begin
    rdata1_o = '0;
    rdata2_o = '0;
    for (int i = 1; i < NREG; i++) begin
      if (raddr1_i[AW-1:0] == AW'(i)) rdata1_o = reg_q[i];
      if (raddr2_i[AW-1:0] == AW'(i)) rdata2_o = reg_q[i];
    end
    if (we_i && (raddr1_i != 5'd0) && (raddr1_i == waddr_i)) rdata1_o = byp_data_i;
    if (we_i && (raddr2_i != 5'd0) && (raddr2_i == waddr_i)) rdata2_o = byp_data_i;
  end

`ifdef RVP_ASSERT
  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_no_x0_write: assert (!(we_i && (waddr_i == 5'd0)));
      a_e_waddr:     assert (!(we_i && (int'(waddr_i) >= NREG)));
    end
  end
`endif

endmodule
