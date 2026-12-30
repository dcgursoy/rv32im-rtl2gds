// core_fair: how many data accesses the core of the FULL configuration can make while one fetch waits.
//
// The time in which the instruction cache answers has a limit only if this number has one (group live in
// cache_props.sv, m_fair): each store could take the line away that the fetch waits for. The core cannot go
// on storing without instructions: a waiting fetch has a place in the FIFO, so two instructions are
// ahead of it there and one in EX, and each makes one data access at most.
//
// The core is the unmodified RTL. Its inputs are free, except that a response needs a request (P4, P5).
// With CP_BTB the core has a branch target buffer, in place of which stands formal/props/btb_oracle.sv, whose answers are free
// (docs/predictor.md).
//
// Counted as in cache_props.sv: a fetch waits from the cycle in which it is presented, or from the
// answer to the one before if that is later, to its answer.

`ifndef CP_BTB
`define CP_BTB 0
`endif

module core_fair (
  input logic clk_i
);
  (* anyseq *) logic        f_ready, f_rsp, f_err, m_ready, m_rsp, m_err;
  (* anyseq *) logic [31:0] f_rdata, m_rdata;
  (* anyseq *) logic        irq_ext, irq_soft, irq_timer;

  logic rst_ni;
  (* anyseq *) logic rst_again;                          // the reset may come back at any time
  assign rst_ni = !$initstate && !rst_again;

  logic        f_valid, m_valid, m_we;
  logic [31:0] f_addr, m_addr, m_wdata;
  logic [3:0]  m_strb;
  logic [7:0]  f_out, m_out;

  rvp_core #(.RV32E(1'b0), .EXT_M(1'b1), .RF_RESET(1'b0), .RESET_PC(32'h8000_0000), .FETCH_DEPTH(3),
             .BTB_ENTRIES(`CP_BTB)) dut (
    .clk_i, .rst_ni,
    .imem_req_valid_o(f_valid), .imem_req_ready_i(f_ready), .imem_req_addr_o(f_addr),
    .imem_rsp_valid_i(f_rsp), .imem_rsp_rdata_i(f_rdata), .imem_rsp_err_i(f_err),
    .dmem_req_valid_o(m_valid), .dmem_req_ready_i(m_ready), .dmem_req_addr_o(m_addr), .dmem_req_we_o(m_we),
    .dmem_req_strb_o(m_strb), .dmem_req_wdata_o(m_wdata),
    .dmem_rsp_valid_i(m_rsp), .dmem_rsp_rdata_i(m_rdata), .dmem_rsp_err_i(m_err),
    .irq_ext_i(irq_ext), .irq_soft_i(irq_soft), .irq_timer_i(irq_timer));

  bus_checker #(.MAX_OUT(3), .PAYLOAD_W(32), .SLAVE_ASSUME(1'b1)) u_fchk (
    .clk_i, .rst_ni, .req_valid_i(f_valid), .req_ready_i(f_ready), .req_payload_i(f_addr), .rsp_valid_i(f_rsp), .outstanding_o(f_out));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69), .SLAVE_ASSUME(1'b1)) u_mchk (
    .clk_i, .rst_ni, .req_valid_i(m_valid), .req_ready_i(m_ready), .req_payload_i({m_addr, m_we, m_strb, m_wdata}),
    .rsp_valid_i(m_rsp), .outstanding_o(m_out));

  (* hierconn *) wire [1:0] \dut.u_fetch.count_q ;       // instructions in the FIFO
  (* hierconn *) wire [1:0] \dut.u_fetch.out_q ;
  (* hierconn *) wire       \dut.u_fetch.held_q ;
  (* hierconn *) wire       \dut.ex_is_mem ;             // the one in EX is a load or a store
  (* hierconn *) wire       \dut.g_muldiv.u_muldiv.valid_i ;      // or a multiply or divide

  logic       f_wait, m_take;
  logic [3:0] nd;                                        // data accesses transferred while this fetch waited
  assign f_wait = f_valid || (f_out != 8'd0);
  assign m_take = m_valid && m_ready;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) nd <= '0;
    else         nd <= (f_wait && !f_rsp) ? nd + 4'(m_take) : '0;
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_fair:   assert (!f_wait || (nd + 4'(m_take) <= 4'(`CP_ND)));
      i_ahead:  assert (!(\dut.u_fetch.held_q || (f_out != 8'd0)) ||
                        (nd + 4'(\dut.u_fetch.count_q ) + 4'(\dut.ex_is_mem ) <= 4'(`CP_ND)));
      i_room:   assert (4'(\dut.u_fetch.count_q ) + 4'(\dut.u_fetch.out_q ) + 4'(\dut.u_fetch.held_q ) <= 4'd3);
      i_class:  assert (!(\dut.ex_is_mem && \dut.g_muldiv.u_muldiv.valid_i ));
      i_none:   assert (\dut.u_fetch.held_q || (f_out != 8'd0) || (nd == 4'd0));
      i_out:    assert (f_out == 8'(\dut.u_fetch.out_q ));
    end
  end
endmodule
