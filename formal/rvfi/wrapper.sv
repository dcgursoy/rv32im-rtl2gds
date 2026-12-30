// riscv-formal wrapper of rvp_core (docs/spec.md section 8.4).
//
// Everything the core does not control is left free: instruction words, read data, request
// readiness, response delay, error responses and the interrupt inputs. The only assumptions
// are the slave rules P4 and P5, which bus_checker makes here, and, in the liveness and hang
// checks, a bound on how long the memories may take.
//
// RVP_FORMAL_TINY selects the TINY parameters, RVP_FORMAL_DEPTH the fetch FIFO depth.

`ifndef RVP_FORMAL_DEPTH
`define RVP_FORMAL_DEPTH 3
`endif

module rvfi_wrapper (
  input clock,
  input reset,
  `RVFI_OUTPUTS
  `RVFI_BUS_OUTPUTS
);
  localparam int unsigned FETCH_DEPTH = `RVP_FORMAL_DEPTH;

  // --- Free inputs ----------------------------------------------------------------------------
  (* keep *) `rvformal_rand_reg        imem_req_ready;
  (* keep *) `rvformal_rand_reg        imem_rsp_valid;
  (* keep *) `rvformal_rand_reg [31:0] imem_rsp_rdata;
  (* keep *) `rvformal_rand_reg        imem_rsp_err;
  (* keep *) `rvformal_rand_reg        dmem_req_ready;
  (* keep *) `rvformal_rand_reg        dmem_rsp_valid;
  (* keep *) `rvformal_rand_reg [31:0] dmem_rsp_rdata;
  (* keep *) `rvformal_rand_reg        dmem_rsp_err;
  (* keep *) `rvformal_rand_reg        irq_ext;
  (* keep *) `rvformal_rand_reg        irq_soft;
  (* keep *) `rvformal_rand_reg        irq_timer;

  (* keep *) wire        imem_req_valid;
  (* keep *) wire [31:0] imem_req_addr;
  (* keep *) wire        dmem_req_valid;
  (* keep *) wire [31:0] dmem_req_addr;
  (* keep *) wire        dmem_req_we;
  (* keep *) wire [3:0]  dmem_req_strb;
  (* keep *) wire [31:0] dmem_req_wdata;

  wire rst_n = !reset;

  rvp_core #(
`ifdef RVP_FORMAL_TINY
    .RV32E      (1'b1),
    .EXT_M      (1'b0),
    .RF_RESET   (1'b1),
    .RESET_PC   (32'h0000_0000),
`else
    .RV32E      (1'b0),
    .EXT_M      (1'b1),
    .RF_RESET   (1'b0),
    .RESET_PC   (32'h8000_0000),
`endif
`ifdef RVP_FORMAL_BTB
    .BTB_ENTRIES(`RVP_FORMAL_BTB),
`endif
    .FETCH_DEPTH(FETCH_DEPTH)
  ) dut (
    .clk_i           (clock),
    .rst_ni          (rst_n),
    .imem_req_valid_o(imem_req_valid),
    .imem_req_ready_i(imem_req_ready),
    .imem_req_addr_o (imem_req_addr),
    .imem_rsp_valid_i(imem_rsp_valid),
    .imem_rsp_rdata_i(imem_rsp_rdata),
    .imem_rsp_err_i  (imem_rsp_err),
    .dmem_req_valid_o(dmem_req_valid),
    .dmem_req_ready_i(dmem_req_ready),
    .dmem_req_addr_o (dmem_req_addr),
    .dmem_req_we_o   (dmem_req_we),
    .dmem_req_strb_o (dmem_req_strb),
    .dmem_req_wdata_o(dmem_req_wdata),
    .dmem_rsp_valid_i(dmem_rsp_valid),
    .dmem_rsp_rdata_i(dmem_rsp_rdata),
    .dmem_rsp_err_i  (dmem_rsp_err),
    .irq_ext_i       (irq_ext),
    .irq_soft_i      (irq_soft),
    .irq_timer_i     (irq_timer),
    `RVFI_CONN
  );

  // --- Slave rules ----------------------------------------------------------------------------
  wire [7:0] i_out, d_out;

  bus_checker #(.MAX_OUT(FETCH_DEPTH), .PAYLOAD_W(32), .SLAVE_ASSUME(1'b1)) u_ichk (
    .clk_i(clock), .rst_ni(rst_n), .req_valid_i(imem_req_valid), .req_ready_i(imem_req_ready),
    .req_payload_i(imem_req_addr), .rsp_valid_i(imem_rsp_valid), .outstanding_o(i_out));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69), .SLAVE_ASSUME(1'b1)) u_dchk (
    .clk_i(clock), .rst_ni(rst_n), .req_valid_i(dmem_req_valid), .req_ready_i(dmem_req_ready),
    .req_payload_i({dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata}),
    .rsp_valid_i(dmem_rsp_valid), .outstanding_o(d_out));

`ifdef RISCV_FORMAL_BUS
  // --- Bus observers --------------------------------------------------------------------------
  // Channel 0 is the instruction side, channel 1 the data side. An access is reported in the
  // cycle of its response, with the address (and for data the rest of the request) remembered
  // from the request. Responses come in request order, so a small queue is enough.
  reg [31:0] iq [0:3];
  reg [1:0]  iq_wr, iq_rd;
  reg [31:0] dq_addr, dq_wdata;
  reg [3:0]  dq_strb;
  reg        dq_we;

  always @(posedge clock) begin
    if (reset) begin
      iq_wr <= 0;
      iq_rd <= 0;
    end else begin
      if (imem_req_valid && imem_req_ready) begin
        iq[iq_wr] <= imem_req_addr;
        iq_wr     <= iq_wr + 2'd1;
      end
      if (imem_rsp_valid) iq_rd <= iq_rd + 2'd1;
      if (dmem_req_valid && dmem_req_ready) begin
        dq_addr  <= {dmem_req_addr[31:2], 2'b00};
        dq_wdata <= dmem_req_wdata;
        dq_strb  <= dmem_req_strb;
        dq_we    <= dmem_req_we;
      end
    end
  end

  assign rvfi_bus_valid = {!reset && dmem_rsp_valid, !reset && imem_rsp_valid};
  assign rvfi_bus_insn  = 2'b01;
  assign rvfi_bus_data  = 2'b10;
  assign rvfi_bus_fault = {dmem_rsp_err, imem_rsp_err};
  assign rvfi_bus_addr  = {dq_addr, iq[iq_rd]};
  assign rvfi_bus_rmask = {dq_we ? 4'b0000 : dq_strb, 4'b1111};
  assign rvfi_bus_wmask = {dq_we ? dq_strb : 4'b0000, 4'b0000};
  assign rvfi_bus_rdata = {dmem_rsp_rdata, imem_rsp_rdata};
  assign rvfi_bus_wdata = {dq_wdata, 32'd0};
`endif

`ifdef RISCV_FORMAL_FAIRNESS
  // --- Bounded fairness, liveness and hang checks only ----------------------------------------
  // A request waits at most two cycles; a response comes at most three cycles after its request, or
  // after the response before it if that is later.
  reg [1:0] i_wait, d_wait;
  reg [1:0] i_age, d_age;
  always @(posedge clock) begin
    if (reset) begin
      i_wait <= 0; d_wait <= 0; i_age <= 0; d_age <= 0;
    end else begin
      i_wait <= (imem_req_valid && !imem_req_ready) ? i_wait + 2'd1 : 2'd0;
      d_wait <= (dmem_req_valid && !dmem_req_ready) ? d_wait + 2'd1 : 2'd0;
      i_age  <= ((i_out != 0) && !imem_rsp_valid) ? i_age + 2'd1 : 2'd0;
      d_age  <= ((d_out != 0) && !dmem_rsp_valid) ? d_age + 2'd1 : 2'd0;
      assume (i_wait <= 2 && d_wait <= 2);
      assume (i_age <= 2 && d_age <= 2);
    end
  end
`endif
endmodule
