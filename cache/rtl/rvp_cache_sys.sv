// rvp_cache_sys: the caches and the AXI4 port (docs/cache.md): the two memory interfaces of the core on
// one side, one AXI4 manager port on the other.

module rvp_cache_sys #(
  parameter int unsigned I_SETS     = 64,
  parameter int unsigned I_WAYS     = 2,
  parameter int unsigned D_SETS     = 64,
  parameter int unsigned D_WAYS     = 2,
  parameter int unsigned LINE_WORDS = 8
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // the core's interfaces (docs/spec.md sections 4.3 and 4.4)
  input  logic        imem_req_valid_i,
  output logic        imem_req_ready_o,
  input  logic [31:0] imem_req_addr_i,
  output logic        imem_rsp_valid_o,
  output logic [31:0] imem_rsp_rdata_o,
  output logic        imem_rsp_err_o,
  input  logic        dmem_req_valid_i,
  output logic        dmem_req_ready_o,
  input  logic [31:0] dmem_req_addr_i,
  input  logic        dmem_req_we_i,
  input  logic [3:0]  dmem_req_strb_i,
  input  logic [31:0] dmem_req_wdata_i,
  output logic        dmem_rsp_valid_o,
  output logic [31:0] dmem_rsp_rdata_o,
  output logic        dmem_rsp_err_o,

  output logic        wb_err_o,           // a line could not be written back; stays 1 until reset

  // AXI4 manager port. No output depends combinationally on an input.
  output logic        axi_arvalid_o,
  input  logic        axi_arready_i,
  output logic        axi_arid_o,
  output logic [31:0] axi_araddr_o,
  output logic [7:0]  axi_arlen_o,
  output logic [2:0]  axi_arsize_o,
  output logic [1:0]  axi_arburst_o,
  output logic [3:0]  axi_arcache_o,
  output logic [2:0]  axi_arprot_o,
  input  logic        axi_rvalid_i,
  output logic        axi_rready_o,
  input  logic        axi_rid_i,
  input  logic [31:0] axi_rdata_i,
  input  logic [1:0]  axi_rresp_i,
  input  logic        axi_rlast_i,
  output logic        axi_awvalid_o,
  input  logic        axi_awready_i,
  output logic        axi_awid_o,
  output logic [31:0] axi_awaddr_o,
  output logic [7:0]  axi_awlen_o,
  output logic [2:0]  axi_awsize_o,
  output logic [1:0]  axi_awburst_o,
  output logic [3:0]  axi_awcache_o,
  output logic [2:0]  axi_awprot_o,
  output logic        axi_wvalid_o,
  input  logic        axi_wready_i,
  output logic [31:0] axi_wdata_o,
  output logic [3:0]  axi_wstrb_o,
  output logic        axi_wlast_o,
  input  logic        axi_bvalid_i,
  output logic        axi_bready_o,
  input  logic        axi_bid_i,
  input  logic [1:0]  axi_bresp_i
);

  localparam int unsigned OFF_W = $clog2(LINE_WORDS);

  logic              inv_valid, inv_ack, cln_valid, cln_ack, cln_err;
  logic [31:2+OFF_W] inv_line, cln_line;
  logic              i_rd_valid, i_rd_ready, i_rd_line, i_beat_valid;
  logic [31:0]       i_rd_addr;
  logic              d_rd_valid, d_rd_ready, d_rd_line, d_beat_valid;
  logic [31:0]       d_rd_addr;
  logic [2:0]        d_rd_size;
  logic [31:0]       beat_data;
  logic              beat_err, beat_last;
  logic              wr_start, wr_line, wr_word_valid, wr_busy, wr_done, wr_err;
  logic [31:0]       wr_addr, wr_data, wr_word_data;
  logic [2:0]        wr_size;
  logic [3:0]        wr_strb;
  logic [OFF_W-1:0]  wr_word_idx;
  logic [31:2+OFF_W] wr_line_addr;

  rvp_icache #(.SETS(I_SETS), .WAYS(I_WAYS), .LINE_WORDS(LINE_WORDS)) u_icache (
    .clk_i,
    .rst_ni,
    .req_valid_i (imem_req_valid_i),
    .req_ready_o (imem_req_ready_o),
    .req_addr_i  (imem_req_addr_i),
    .rsp_valid_o (imem_rsp_valid_o),
    .rsp_rdata_o (imem_rsp_rdata_o),
    .rsp_err_o   (imem_rsp_err_o),
    .inv_valid_i (inv_valid),
    .inv_line_i  (inv_line),
    .inv_ack_o   (inv_ack),
    .cln_valid_o (cln_valid),
    .cln_line_o  (cln_line),
    .cln_ack_i   (cln_ack),
    .cln_err_i   (cln_err),
    .rd_valid_o  (i_rd_valid),
    .rd_ready_i  (i_rd_ready),
    .rd_line_o   (i_rd_line),
    .rd_addr_o   (i_rd_addr),
    .beat_valid_i(i_beat_valid),
    .beat_data_i (beat_data),
    .beat_err_i  (beat_err),
    .beat_last_i (beat_last)
  );

  rvp_dcache #(.SETS(D_SETS), .WAYS(D_WAYS), .LINE_WORDS(LINE_WORDS)) u_dcache (
    .clk_i,
    .rst_ni,
    .req_valid_i    (dmem_req_valid_i),
    .req_ready_o    (dmem_req_ready_o),
    .req_addr_i     (dmem_req_addr_i),
    .req_we_i       (dmem_req_we_i),
    .req_strb_i     (dmem_req_strb_i),
    .req_wdata_i    (dmem_req_wdata_i),
    .rsp_valid_o    (dmem_rsp_valid_o),
    .rsp_rdata_o    (dmem_rsp_rdata_o),
    .rsp_err_o      (dmem_rsp_err_o),
    .inv_valid_o    (inv_valid),
    .inv_line_o     (inv_line),
    .inv_ack_i      (inv_ack),
    .cln_valid_i    (cln_valid),
    .cln_line_i     (cln_line),
    .cln_ack_o      (cln_ack),
    .cln_err_o      (cln_err),
    .rd_valid_o     (d_rd_valid),
    .rd_ready_i     (d_rd_ready),
    .rd_line_o      (d_rd_line),
    .rd_addr_o      (d_rd_addr),
    .rd_size_o      (d_rd_size),
    .beat_valid_i   (d_beat_valid),
    .beat_data_i    (beat_data),
    .beat_err_i     (beat_err),
    .beat_last_i    (beat_last),
    .wr_start_o     (wr_start),
    .wr_line_o      (wr_line),
    .wr_addr_o      (wr_addr),
    .wr_size_o      (wr_size),
    .wr_strb_o      (wr_strb),
    .wr_data_o      (wr_data),
    .wr_word_valid_o(wr_word_valid),
    .wr_word_idx_o  (wr_word_idx),
    .wr_word_data_o (wr_word_data),
    .wr_busy_i      (wr_busy),
    .wr_line_i      (wr_line_addr),
    .wr_done_i      (wr_done),
    .wr_err_i       (wr_err)
  );

  rvp_axi_rd #(.LINE_WORDS(LINE_WORDS)) u_rd (
    .clk_i,
    .rst_ni,
    .i_req_valid_i (i_rd_valid),
    .i_req_ready_o (i_rd_ready),
    .i_req_line_i  (i_rd_line),
    .i_req_addr_i  (i_rd_addr),
    .i_beat_valid_o(i_beat_valid),
    .d_req_valid_i (d_rd_valid),
    .d_req_ready_o (d_rd_ready),
    .d_req_line_i  (d_rd_line),
    .d_req_addr_i  (d_rd_addr),
    .d_req_size_i  (d_rd_size),
    .d_beat_valid_o(d_beat_valid),
    .beat_data_o   (beat_data),
    .beat_err_o    (beat_err),
    .beat_last_o   (beat_last),
    .arvalid_o     (axi_arvalid_o),
    .arready_i     (axi_arready_i),
    .arid_o        (axi_arid_o),
    .araddr_o      (axi_araddr_o),
    .arlen_o       (axi_arlen_o),
    .arsize_o      (axi_arsize_o),
    .arburst_o     (axi_arburst_o),
    .arcache_o     (axi_arcache_o),
    .arprot_o      (axi_arprot_o),
    .rvalid_i      (axi_rvalid_i),
    .rready_o      (axi_rready_o),
    .rid_i         (axi_rid_i),
    .rdata_i       (axi_rdata_i),
    .rresp_i       (axi_rresp_i),
    .rlast_i       (axi_rlast_i)
  );

  rvp_axi_wr #(.LINE_WORDS(LINE_WORDS)) u_wr (
    .clk_i,
    .rst_ni,
    .start_i     (wr_start),
    .line_i      (wr_line),
    .addr_i      (wr_addr),
    .size_i      (wr_size),
    .strb_i      (wr_strb),
    .data_i      (wr_data),
    .word_valid_i(wr_word_valid),
    .word_idx_i  (wr_word_idx),
    .word_data_i (wr_word_data),
    .busy_o      (wr_busy),
    .line_o      (wr_line_addr),
    .done_o      (wr_done),
    .err_o       (wr_err),
    .line_err_o  (wb_err_o),
    .awvalid_o   (axi_awvalid_o),
    .awready_i   (axi_awready_i),
    .awid_o      (axi_awid_o),
    .awaddr_o    (axi_awaddr_o),
    .awlen_o     (axi_awlen_o),
    .awsize_o    (axi_awsize_o),
    .awburst_o   (axi_awburst_o),
    .awcache_o   (axi_awcache_o),
    .awprot_o    (axi_awprot_o),
    .wvalid_o    (axi_wvalid_o),
    .wready_i    (axi_wready_i),
    .wdata_o     (axi_wdata_o),
    .wstrb_o     (axi_wstrb_o),
    .wlast_o     (axi_wlast_o),
    .bvalid_i    (axi_bvalid_i),
    .bready_o    (axi_bready_o),
    .bid_i       (axi_bid_i),
    .bresp_i     (axi_bresp_i)
  );

endmodule
