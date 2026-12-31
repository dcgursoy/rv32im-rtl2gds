// Properties of the wrapper logic in rvp_full_top (docs/spec.md section 4.8), by induction:
// reset synchroniser, interrupt synchroniser, address decode and response merge.
//
// The core is replaced by the module at the end of this file, which has the name and the ports
// of rvp_core and makes any request the interface rules allow. That rvp_core keeps these rules
// if its slave does is proven in core_props.sv; that the wrapper is such a slave is proven here.

module top_props (
  input logic clk_i
);
  (* anyseq *) logic        rst_ni, irq_ext;
  (* anyseq *) logic        imem_req_ready, imem_rsp_valid, imem_rsp_err;
  (* anyseq *) logic [31:0] imem_rsp_rdata;
  (* anyseq *) logic        dmem_req_ready, dmem_rsp_valid, dmem_rsp_err;
  (* anyseq *) logic [31:0] dmem_rsp_rdata;

  logic        rst_sync, imem_req_valid, dmem_req_valid, dmem_req_we;
  logic [31:0] imem_req_addr, dmem_req_addr, dmem_req_wdata;
  logic [3:0]  dmem_req_strb;

  rvp_full_top dut (
    .clk_i, .rst_ni, .rst_sync_no(rst_sync), .irq_ext_i(irq_ext),
    .imem_req_valid_o(imem_req_valid), .imem_req_ready_i(imem_req_ready), .imem_req_addr_o(imem_req_addr),
    .imem_rsp_valid_i(imem_rsp_valid), .imem_rsp_rdata_i(imem_rsp_rdata), .imem_rsp_err_i(imem_rsp_err),
    .dmem_req_valid_o(dmem_req_valid), .dmem_req_ready_i(dmem_req_ready), .dmem_req_addr_o(dmem_req_addr),
    .dmem_req_we_o(dmem_req_we), .dmem_req_strb_o(dmem_req_strb), .dmem_req_wdata_o(dmem_req_wdata),
    .dmem_rsp_valid_i(dmem_rsp_valid), .dmem_rsp_rdata_i(dmem_rsp_rdata), .dmem_rsp_err_i(dmem_rsp_err));

  // The pad reset is low in the first cycle and then free: it may come back at any time.
  always @* if ($initstate) assume (!rst_ni);

  // Rules P2, P8 and one outstanding request on the data pins are asserted here, P4 and P5
  // assumed; a slave is reset with rst_sync_no.
  logic [7:0] d_out;
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69), .SLAVE_ASSUME(1'b1)) u_dchk (
    .clk_i, .rst_ni(rst_sync), .req_valid_i(dmem_req_valid), .req_ready_i(dmem_req_ready),
    .req_payload_i({dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata}),
    .rsp_valid_i(dmem_rsp_valid), .outstanding_o(d_out));
  always @(posedge clk_i) if (!rst_sync) m_p8: assume (!dmem_rsp_valid);

  // --- The core's side ------------------------------------------------------------------------
  (* hierconn *) wire        \dut.core_req_valid ;
  (* hierconn *) wire        \dut.core_req_ready ;
  (* hierconn *) wire        \dut.tmr_wait_q ;
  (* hierconn *) wire        \dut.core_rsp_valid ;
  (* hierconn *) wire        \dut.core_rsp_err ;
  (* hierconn *) wire [31:0] \dut.core_rsp_rdata ;
  (* hierconn *) wire        \dut.irq_ext ;
  (* hierconn *) wire        \dut.irq_timer ;
  (* hierconn *) wire        \dut.u_timer.rsp_valid_q ;
  (* hierconn *) wire        \dut.u_rst_sync.meta_q ;
  (* hierconn *) wire        \dut.u_core.open ;
  (* hierconn *) wire [31:0] \dut.u_core.dmem_req_addr_o ;
  (* hierconn *) wire        \dut.u_core.dmem_req_we_o ;
  (* hierconn *) wire [3:0]  \dut.u_core.dmem_req_strb_o ;
  (* hierconn *) wire [31:0] \dut.u_core.dmem_req_wdata_o ;
  (* hierconn *) wire        \dut.u_core.irq_soft_i ;

  logic        region, c_xfer;
  logic        t_waited;                         // a timer request was there in the last cycle and not taken
  logic        q_open, q_timer, q_known, q_err;  // one transferred, unanswered request of the core
  logic        q_soft, q_rsoft;                  // msip; its value when the running request was transferred
  logic        q_we;
  logic [15:0] q_off;
  assign region = (dmem_req_addr >= 32'h0200_0000) && (dmem_req_addr <= 32'h0200_FFFF);
  assign c_xfer = \dut.core_req_valid && \dut.core_req_ready ;

  always_ff @(posedge clk_i or negedge rst_sync) begin
    if (!rst_sync) begin
      {q_open, q_timer, q_known, q_err, q_we, q_soft, q_rsoft} <= '0;
      t_waited <= 1'b0;
      q_off    <= '0;
    end else begin
      t_waited <= \dut.core_req_valid && region && !c_xfer;
      if (c_xfer) begin
        q_open  <= 1'b1;
        q_timer <= region;
        q_off   <= dmem_req_addr[15:0];
        q_we    <= dmem_req_we;
        q_rsoft <= q_soft;
      end else if (\dut.core_rsp_valid ) begin
        q_open <= 1'b0;
      end
      // msip as a register of the model, to see one value travel through the wrapper (p_t_soft, p_t_rsoft)
      if (c_xfer && region && dmem_req_we && (dmem_req_addr[15:2] == 14'd0) && dmem_req_strb[0]) q_soft <= dmem_req_wdata[0];
    end
  end

  // --- Reset and interrupt synchronisers ------------------------------------------------------
  logic [1:0] r_edges;             // clock edges since the pad was released, up to 2
  logic       x_1, x_2;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)                 r_edges <= 2'd0;
    else if (r_edges != 2'd2)    r_edges <= r_edges + 2'd1;
  end
  always_ff @(posedge clk_i or negedge rst_sync) begin
    if (!rst_sync) {x_2, x_1} <= 2'b00;
    else           {x_2, x_1} <= {x_1, irq_ext};
  end

  always @(posedge clk_i) begin
    p_t_reset:   assert (rst_sync == (rst_ni && (r_edges == 2'd2)));
    i_t_meta:    assert (!rst_ni || (\dut.u_rst_sync.meta_q == (r_edges != 2'd0)));
    if (rst_sync) begin
      p_t_region:  assert (!dmem_req_valid || !region);
      p_t_pins:    assert (!(\dut.core_req_valid && !region) ||
                           (dmem_req_valid && (\dut.core_req_ready == dmem_req_ready)));
      p_t_payload: assert ({dmem_req_addr, dmem_req_we, dmem_req_strb, dmem_req_wdata} ==
                           {\dut.u_core.dmem_req_addr_o , \dut.u_core.dmem_req_we_o , \dut.u_core.dmem_req_strb_o ,
                            \dut.u_core.dmem_req_wdata_o });
      // A timer request is taken at once if the pins are ready, else one cycle later.
      p_t_timer:   assert (!(\dut.core_req_valid && region && (dmem_req_ready || t_waited)) || \dut.core_req_ready );
      i_t_wait:    assert (\dut.tmr_wait_q == t_waited);
      // To the core the two sources look like one slave that keeps P4 and P5.
      p_t_p4:      assert (!\dut.core_rsp_valid || q_open);
      p_t_quick:   assert (!(q_open && q_timer) || \dut.core_rsp_valid );
      p_t_from:    assert (!(q_open && !q_timer) || ((\dut.core_rsp_valid == dmem_rsp_valid) &&
                           (!dmem_rsp_valid || ((\dut.core_rsp_rdata == dmem_rsp_rdata) &&
                                                (\dut.core_rsp_err == dmem_rsp_err)))));
      p_t_noreg:   assert (!(q_open && q_timer) ||
                           (\dut.core_rsp_err == !((q_off[15:2] == 14'h0000) || (q_off[15:3] == 13'h0800) ||
                                                   (q_off[15:3] == 13'h17FF))));
      // msip, written through the wrapper, reaches the core as its interrupt input and in a read.
      p_t_soft:    assert (\dut.u_core.irq_soft_i == q_soft);
      p_t_rsoft:   assert (!(q_open && q_timer && !q_we && (q_off[15:2] == 14'h0000)) ||
                           (\dut.core_rsp_rdata == {31'd0, q_rsoft}));
      p_t_irq_ext: assert (\dut.irq_ext == x_2);
      i_t_core:    assert (\dut.u_core.open == q_open);
      i_t_open:    assert (q_open == ((d_out == 8'd1) || \dut.u_timer.rsp_valid_q ));
      i_t_one:     assert ((d_out <= 8'd1) && !((d_out == 8'd1) && \dut.u_timer.rsp_valid_q ));
      i_t_which:   assert (!q_open || (q_timer == \dut.u_timer.rsp_valid_q ));
    end
  end
endmodule

// Any core that keeps the core's rules of section 4.2 on the data interface. The other outputs
// are free. The instruction interface is wired straight through the wrapper.
module rvp_core #(
  parameter int unsigned RV32E       = 0,
  parameter int unsigned EXT_M       = 1,
  parameter int unsigned MUL_STEP    = 8,
  parameter int unsigned FETCH_DEPTH = 3,
  parameter int unsigned RF_RESET    = 0,
  parameter int unsigned BTB_ENTRIES = 0,
  parameter logic [31:0] RESET_PC    = 32'h0000_0000
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  output logic        imem_req_valid_o,
  input  logic        imem_req_ready_i,
  output logic [31:0] imem_req_addr_o,
  input  logic        imem_rsp_valid_i,
  input  logic [31:0] imem_rsp_rdata_i,
  input  logic        imem_rsp_err_i,
  output logic        dmem_req_valid_o,
  input  logic        dmem_req_ready_i,
  output logic [31:0] dmem_req_addr_o,
  output logic        dmem_req_we_o,
  output logic [3:0]  dmem_req_strb_o,
  output logic [31:0] dmem_req_wdata_o,
  input  logic        dmem_rsp_valid_i,
  input  logic [31:0] dmem_rsp_rdata_i,
  input  logic        dmem_rsp_err_i,
  input  logic        irq_ext_i,
  input  logic        irq_soft_i,
  input  logic        irq_timer_i
);
  (* anyseq *) logic        a_ivalid, a_valid, a_we;
  (* anyseq *) logic [31:0] a_iaddr, a_addr, a_wdata;
  (* anyseq *) logic [3:0]  a_strb;
  assign imem_req_valid_o = a_ivalid;
  assign imem_req_addr_o  = a_iaddr;
  assign dmem_req_valid_o = a_valid;
  assign dmem_req_addr_o  = a_addr;
  assign dmem_req_we_o    = a_we;
  assign dmem_req_strb_o  = a_strb;
  assign dmem_req_wdata_o = a_wdata;

  logic        held, open;
  logic [68:0] was;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      held <= 1'b0;
      open <= 1'b0;
      was  <= '0;
    end else begin
      held <= a_valid && !dmem_req_ready_i;
      was  <= {a_addr, a_we, a_strb, a_wdata};
      if (a_valid && dmem_req_ready_i) open <= 1'b1;
      else if (dmem_rsp_valid_i)       open <= 1'b0;
    end
  end
  always @(posedge clk_i) begin
    if (rst_ni) begin
      m_p2:  assume (!held || (a_valid && ({a_addr, a_we, a_strb, a_wdata} == was)));
      m_one: assume (!a_valid || !open || dmem_rsp_valid_i);
    end else begin
      m_rst: assume (!a_valid);
    end
  end
endmodule
