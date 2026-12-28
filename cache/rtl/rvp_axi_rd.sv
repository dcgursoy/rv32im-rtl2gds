// rvp_axi_rd: the read channels of the AXI4 port (docs/cache.md sections 2 and 7).
//
// One address register for both caches; the data cache goes first. Each cache has at most one read
// under way, so the ID alone says whose beat it is, in whatever order the bus sends them. Beats are
// registered once and then belong to the cache, which always takes them.

module rvp_axi_rd #(
  parameter int unsigned LINE_WORDS = 8
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // instruction cache
  input  logic        i_req_valid_i,
  output logic        i_req_ready_o,
  input  logic        i_req_line_i,           // 1: a line, starting with the word at the address
  input  logic [31:0] i_req_addr_i,
  output logic        i_beat_valid_o,

  // data cache
  input  logic        d_req_valid_i,
  output logic        d_req_ready_o,
  input  logic        d_req_line_i,
  input  logic [31:0] d_req_addr_i,
  input  logic [2:0]  d_req_size_i,
  output logic        d_beat_valid_o,

  // the beat, for the cache whose valid is 1
  output logic [31:0] beat_data_o,
  output logic        beat_err_o,
  output logic        beat_last_o,

  // AXI4
  output logic        arvalid_o,
  input  logic        arready_i,
  output logic        arid_o,                 // 0 instruction cache, 1 data cache
  output logic [31:0] araddr_o,
  output logic [7:0]  arlen_o,
  output logic [2:0]  arsize_o,
  output logic [1:0]  arburst_o,
  output logic [3:0]  arcache_o,
  output logic [2:0]  arprot_o,
  input  logic        rvalid_i,
  output logic        rready_o,
  input  logic        rid_i,
  input  logic [31:0] rdata_i,
  input  logic [1:0]  rresp_i,
  input  logic        rlast_i
);

  // --- Address ----------------------------------------------------------------------------------
  logic        up_q;                          // 0 in reset and in the cycle after it (rule X3)
  logic        arvalid_q, id_q, line_q;
  logic [31:0] addr_q;
  logic [2:0]  size_q;

  assign d_req_ready_o = up_q && !arvalid_q;
  assign i_req_ready_o = up_q && !arvalid_q && !d_req_valid_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      up_q      <= 1'b0;
      arvalid_q <= 1'b0;
      id_q      <= 1'b0;
      line_q    <= 1'b0;
      addr_q    <= '0;
      size_q    <= '0;
    end else begin
      up_q <= 1'b1;
      if (arvalid_q) begin
        if (arready_i) arvalid_q <= 1'b0;
      end else if (up_q && (d_req_valid_i || i_req_valid_i)) begin
        arvalid_q <= 1'b1;
        id_q      <= d_req_valid_i;
        line_q    <= d_req_valid_i ? d_req_line_i : i_req_line_i;
        addr_q    <= d_req_valid_i ? d_req_addr_i : i_req_addr_i;
        size_q    <= d_req_valid_i ? d_req_size_i : 3'd2;
      end
    end
  end

  assign arvalid_o = arvalid_q;
  assign arid_o    = id_q;
  assign araddr_o  = addr_q;
  assign arlen_o   = line_q ? 8'(LINE_WORDS - 1) : 8'd0;
  assign arsize_o  = size_q;
  assign arburst_o = line_q ? 2'b10 : 2'b01;       // WRAP, INCR
  assign arcache_o = line_q ? 4'b1111 : 4'b0000;   // write-back, device non-bufferable
  assign arprot_o  = {!id_q, 2'b01};               // instruction, secure, privileged

  // --- Beats ------------------------------------------------------------------------------------
  logic        beat_q, rid_q, err_q, last_q;
  logic [31:0] data_q;

  assign rready_o = up_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      beat_q <= 1'b0;
      rid_q  <= 1'b0;
      err_q  <= 1'b0;
      last_q <= 1'b0;
      data_q <= '0;
    end else begin
      beat_q <= rvalid_i && up_q;
      rid_q  <= rid_i;
      err_q  <= rresp_i[1];                        // SLVERR or DECERR
      last_q <= rlast_i;
      data_q <= rdata_i;
    end
  end

  assign i_beat_valid_o = beat_q && !rid_q;
  assign d_beat_valid_o = beat_q && rid_q;
  assign beat_data_o    = data_q;
  assign beat_err_o     = err_q;
  assign beat_last_o    = last_q;

  logic unused;
  assign unused = rresp_i[0];                      // tells apart what is the same here

endmodule
