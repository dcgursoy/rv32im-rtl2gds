// rvp_tiny_sys: the TINY system (docs/spec.md section 10.2): the core in its RV32E
// configuration, the serial-memory bridge, the timer, eight GPIO outputs and eight GPIO inputs,
// the address decode between them and the synchronisers. The Tiny Tapeout wrapper instantiates
// this module and connects its pins one to one.
//
// Address decode (section 10.2). Bits 31:26 must be zero and bits 25:24 select the region:
//   flash  0x0000_0000 to 0x00FF_FFFF   bridge: instruction read, data read; data write: error
//   RAM    0x0100_0000 to 0x017F_FFFF   bridge: data read and write; instruction: error
//   timer  TIMER_BASE, 64 KiB           rvp_timer (data only)
//   GPIO   0x0300_0000 outputs, 0x0300_0004 inputs (data only)
//   anything else                       error
// The bridge answers one cycle after it transfers a request, and so do the timer and the local
// answers (GPIO, error). Responses of one interface therefore keep the order of its requests,
// whichever block gives them, and two blocks never answer in the same cycle.

module rvp_tiny_sys #(
  parameter int unsigned FETCH_DEPTH    = 1,
  parameter int unsigned RF_RESET       = 1,
  parameter logic [31:0] TIMER_BASE     = 32'h0200_0000,
  parameter int unsigned CLK_HZ         = 25_000_000,
  parameter int unsigned STARTUP_CYCLES = 0
) (
  input  logic        clk_i,
  input  logic        rst_ni,             // reset pad, may be released at any time
  output logic        rst_sync_no,        // the reset the system uses

  input  logic [7:0]  ui_in_i,            // GPIO inputs, asynchronous. [7] is also the
                                          // read-sample option, [6] the external interrupt
  output logic [7:0]  uo_out_o,           // GPIO outputs
  input  logic [7:0]  uio_in_i,           // serial-memory port (see rvp_qspi_bridge)
  output logic [7:0]  uio_out_o,
  output logic [7:0]  uio_oe_o
`ifdef RVP_RVFI
  ,
  // trace port (section 4.7)
  output logic        rvfi_valid,
  output logic [63:0] rvfi_order,
  output logic [31:0] rvfi_insn,
  output logic        rvfi_trap,
  output logic        rvfi_halt,
  output logic        rvfi_intr,
  output logic [1:0]  rvfi_mode,
  output logic [1:0]  rvfi_ixl,
  output logic [4:0]  rvfi_rs1_addr,
  output logic [4:0]  rvfi_rs2_addr,
  output logic [31:0] rvfi_rs1_rdata,
  output logic [31:0] rvfi_rs2_rdata,
  output logic [4:0]  rvfi_rd_addr,
  output logic [31:0] rvfi_rd_wdata,
  output logic [31:0] rvfi_pc_rdata,
  output logic [31:0] rvfi_pc_wdata,
  output logic [31:0] rvfi_mem_addr,
  output logic [3:0]  rvfi_mem_rmask,
  output logic [3:0]  rvfi_mem_wmask,
  output logic [31:0] rvfi_mem_rdata,
  output logic [31:0] rvfi_mem_wdata,
  output logic        rvfi_mem_fault,
  output logic [3:0]  rvfi_mem_fault_rmask,
  output logic [3:0]  rvfi_mem_fault_wmask,

  output logic [31:0] rvfi_csr_mstatus_rmask,
  output logic [31:0] rvfi_csr_mstatus_wmask,
  output logic [31:0] rvfi_csr_mstatus_rdata,
  output logic [31:0] rvfi_csr_mstatus_wdata,
  output logic [31:0] rvfi_csr_misa_rmask,
  output logic [31:0] rvfi_csr_misa_wmask,
  output logic [31:0] rvfi_csr_misa_rdata,
  output logic [31:0] rvfi_csr_misa_wdata,
  output logic [31:0] rvfi_csr_mie_rmask,
  output logic [31:0] rvfi_csr_mie_wmask,
  output logic [31:0] rvfi_csr_mie_rdata,
  output logic [31:0] rvfi_csr_mie_wdata,
  output logic [31:0] rvfi_csr_mip_rmask,
  output logic [31:0] rvfi_csr_mip_wmask,
  output logic [31:0] rvfi_csr_mip_rdata,
  output logic [31:0] rvfi_csr_mip_wdata,
  output logic [31:0] rvfi_csr_mtvec_rmask,
  output logic [31:0] rvfi_csr_mtvec_wmask,
  output logic [31:0] rvfi_csr_mtvec_rdata,
  output logic [31:0] rvfi_csr_mtvec_wdata,
  output logic [31:0] rvfi_csr_mscratch_rmask,
  output logic [31:0] rvfi_csr_mscratch_wmask,
  output logic [31:0] rvfi_csr_mscratch_rdata,
  output logic [31:0] rvfi_csr_mscratch_wdata,
  output logic [31:0] rvfi_csr_mepc_rmask,
  output logic [31:0] rvfi_csr_mepc_wmask,
  output logic [31:0] rvfi_csr_mepc_rdata,
  output logic [31:0] rvfi_csr_mepc_wdata,
  output logic [31:0] rvfi_csr_mcause_rmask,
  output logic [31:0] rvfi_csr_mcause_wmask,
  output logic [31:0] rvfi_csr_mcause_rdata,
  output logic [31:0] rvfi_csr_mcause_wdata,
  output logic [31:0] rvfi_csr_mtval_rmask,
  output logic [31:0] rvfi_csr_mtval_wmask,
  output logic [31:0] rvfi_csr_mtval_rdata,
  output logic [31:0] rvfi_csr_mtval_wdata,
  output logic [31:0] rvfi_csr_mcountinhibit_rmask,
  output logic [31:0] rvfi_csr_mcountinhibit_wmask,
  output logic [31:0] rvfi_csr_mcountinhibit_rdata,
  output logic [31:0] rvfi_csr_mcountinhibit_wdata,
  output logic [63:0] rvfi_csr_mcycle_rmask,
  output logic [63:0] rvfi_csr_mcycle_wmask,
  output logic [63:0] rvfi_csr_mcycle_rdata,
  output logic [63:0] rvfi_csr_mcycle_wdata,
  output logic [63:0] rvfi_csr_minstret_rmask,
  output logic [63:0] rvfi_csr_minstret_wmask,
  output logic [63:0] rvfi_csr_minstret_rdata,
  output logic [63:0] rvfi_csr_minstret_wdata,

  output logic        rvfi_ext_irq_valid,
  output logic [4:0]  rvfi_ext_irq_cause,
  output logic [31:0] rvfi_ext_irq_mip,
  output logic [31:0] rvfi_ext_mip
`endif
);

  // --- Reset and input synchronisers -----------------------------------------------------------
  logic       rst_n;
  logic [7:0] gpio_in;

  rvp_rst_sync u_rst_sync (
    .clk_i,
    .rst_pad_ni (rst_ni),
    .rst_sync_no(rst_n)
  );

  assign rst_sync_no = rst_n;

  for (genvar g = 0; g < 8; g++) begin : g_in_sync
    rvp_sync2 u_sync (
      .clk_i,
      .rst_ni(rst_n),
      .d_i   (ui_in_i[g]),
      .q_o   (gpio_in[g])
    );
  end

  // --- Core interfaces ---------------------------------------------------------------------------
  logic        imem_req_valid, imem_req_ready, imem_rsp_valid, imem_rsp_err;
  logic [31:0] imem_req_addr;
  logic        dmem_req_valid, dmem_req_ready, dmem_req_we, dmem_rsp_valid, dmem_rsp_err;
  logic [31:0] dmem_req_addr, dmem_req_wdata, dmem_rsp_rdata;
  logic [3:0]  dmem_req_strb;
  logic        irq_timer, irq_soft;

  // --- Instruction side: the flash, or an error ------------------------------------------------
  logic        i_sel_flash, br_i_valid, br_i_ready, br_i_rsp_valid;
  logic        i_err_q;
  logic [31:0] br_rdata;

  assign i_sel_flash    = (imem_req_addr[31:24] == 8'd0);
  assign br_i_valid     = imem_req_valid && i_sel_flash;
  // An address outside the flash is taken at once and answered with an error.
  assign imem_req_ready = br_i_valid ? br_i_ready : imem_req_valid;
  assign imem_rsp_valid = br_i_rsp_valid || i_err_q;
  assign imem_rsp_err   = i_err_q;

  // --- Data side ---------------------------------------------------------------------------------
  logic        d_sel_flash, d_sel_ram, d_sel_timer, d_sel_gpio;
  logic        br_d_valid, br_d_ready, br_d_rsp_valid;
  logic        tmr_req_valid, tmr_rsp_valid, tmr_rsp_err;
  logic [31:0] tmr_rsp_rdata;
  logic        loc_req, loc_valid_q, loc_err_q, loc_in_q;
  logic [7:0]  gpio_out_q;

  assign d_sel_flash = (dmem_req_addr[31:24] == 8'h00);
  assign d_sel_ram   = (dmem_req_addr[31:23] == 9'b0000_0001_0);
  assign d_sel_timer = (dmem_req_addr[31:16] == TIMER_BASE[31:16]);
  assign d_sel_gpio  = (dmem_req_addr[31:3]  == 29'h0060_0000);

  assign br_d_valid    = dmem_req_valid && ((d_sel_flash && !dmem_req_we) || d_sel_ram);
  assign tmr_req_valid = dmem_req_valid && d_sel_timer;
  // GPIO and every error (a write to the flash, an address with nothing behind it)
  assign loc_req       = dmem_req_valid && !br_d_valid && !d_sel_timer;

  assign dmem_req_ready = br_d_valid ? br_d_ready : dmem_req_valid;

  assign dmem_rsp_valid = br_d_rsp_valid || tmr_rsp_valid || loc_valid_q;
  assign dmem_rsp_err   = (tmr_rsp_valid && tmr_rsp_err) || loc_err_q;

  always_comb begin
    if (tmr_rsp_valid)     dmem_rsp_rdata = tmr_rsp_rdata;
    else if (loc_valid_q)  dmem_rsp_rdata = {24'd0, loc_in_q ? gpio_in : gpio_out_q};
    else                   dmem_rsp_rdata = br_rdata;
  end

  always_ff @(posedge clk_i or negedge rst_n) begin
    if (!rst_n) begin
      i_err_q     <= 1'b0;
      loc_valid_q <= 1'b0;
      loc_err_q   <= 1'b0;
      loc_in_q    <= 1'b0;
      gpio_out_q  <= '0;
    end else begin
      i_err_q     <= imem_req_valid && !i_sel_flash;
      loc_valid_q <= loc_req;
      loc_err_q   <= loc_req && !d_sel_gpio;
      if (loc_req) loc_in_q <= dmem_req_addr[2];
      // A write to the input word is accepted and has no effect.
      if (loc_req && d_sel_gpio && dmem_req_we && !dmem_req_addr[2] && dmem_req_strb[0]) begin
        gpio_out_q <= dmem_req_wdata[7:0];
      end
    end
  end

  assign uo_out_o = gpio_out_q;

  // Instruction addresses are word addresses; write data above the GPIO byte goes nowhere here.
  logic unused;
  assign unused = &{1'b0, imem_req_addr[1:0]};

  rvp_timer u_timer (
    .clk_i,
    .rst_ni      (rst_n),
    .req_valid_i (tmr_req_valid),
    .req_offset_i(dmem_req_addr[15:2]),
    .req_we_i    (dmem_req_we),
    .req_strb_i  (dmem_req_strb),
    .req_wdata_i (dmem_req_wdata),
    .rsp_valid_o (tmr_rsp_valid),
    .rsp_rdata_o (tmr_rsp_rdata),
    .rsp_err_o   (tmr_rsp_err),
    .irq_timer_o (irq_timer),
    .irq_soft_o  (irq_soft)
  );

  rvp_qspi_bridge #(
    .CLK_HZ        (CLK_HZ),
    .STARTUP_CYCLES(STARTUP_CYCLES)
  ) u_bridge (
    .clk_i,
    .rst_ni       (rst_n),
    .cfg_late_i   (gpio_in[7]),
    .i_req_valid_i(br_i_valid),
    .i_req_ready_o(br_i_ready),
    .i_req_addr_i (imem_req_addr[23:2]),
    .i_rsp_valid_o(br_i_rsp_valid),
    .d_req_valid_i(br_d_valid),
    .d_req_ready_o(br_d_ready),
    .d_req_ram_i  (d_sel_ram),
    .d_req_addr_i (dmem_req_addr[23:0]),
    .d_req_we_i   (dmem_req_we),
    .d_req_strb_i (dmem_req_strb),
    .d_req_wdata_i(dmem_req_wdata),
    .d_rsp_valid_o(br_d_rsp_valid),
    .rsp_rdata_o  (br_rdata),
    .uio_in_i,
    .uio_out_o,
    .uio_oe_o
  );

  // --- Core --------------------------------------------------------------------------------------
  rvp_core #(
    .RV32E      (1),
    .EXT_M      (0),
    .FETCH_DEPTH(FETCH_DEPTH),
    .RF_RESET   (RF_RESET),
    .RESET_PC   (32'h0000_0000)
  ) u_core (
    .clk_i,
    .rst_ni          (rst_n),
    .imem_req_valid_o(imem_req_valid),
    .imem_req_ready_i(imem_req_ready),
    .imem_req_addr_o (imem_req_addr),
    .imem_rsp_valid_i(imem_rsp_valid),
    .imem_rsp_rdata_i(br_rdata),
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
    .irq_ext_i       (gpio_in[6]),
    .irq_soft_i      (irq_soft),
    .irq_timer_i     (irq_timer)
`ifdef RVP_RVFI
    ,
    .rvfi_valid,
    .rvfi_order,
    .rvfi_insn,
    .rvfi_trap,
    .rvfi_halt,
    .rvfi_intr,
    .rvfi_mode,
    .rvfi_ixl,
    .rvfi_rs1_addr,
    .rvfi_rs2_addr,
    .rvfi_rs1_rdata,
    .rvfi_rs2_rdata,
    .rvfi_rd_addr,
    .rvfi_rd_wdata,
    .rvfi_pc_rdata,
    .rvfi_pc_wdata,
    .rvfi_mem_addr,
    .rvfi_mem_rmask,
    .rvfi_mem_wmask,
    .rvfi_mem_rdata,
    .rvfi_mem_wdata,
    .rvfi_mem_fault,
    .rvfi_mem_fault_rmask,
    .rvfi_mem_fault_wmask,
    .rvfi_csr_mstatus_rmask,
    .rvfi_csr_mstatus_wmask,
    .rvfi_csr_mstatus_rdata,
    .rvfi_csr_mstatus_wdata,
    .rvfi_csr_misa_rmask,
    .rvfi_csr_misa_wmask,
    .rvfi_csr_misa_rdata,
    .rvfi_csr_misa_wdata,
    .rvfi_csr_mie_rmask,
    .rvfi_csr_mie_wmask,
    .rvfi_csr_mie_rdata,
    .rvfi_csr_mie_wdata,
    .rvfi_csr_mip_rmask,
    .rvfi_csr_mip_wmask,
    .rvfi_csr_mip_rdata,
    .rvfi_csr_mip_wdata,
    .rvfi_csr_mtvec_rmask,
    .rvfi_csr_mtvec_wmask,
    .rvfi_csr_mtvec_rdata,
    .rvfi_csr_mtvec_wdata,
    .rvfi_csr_mscratch_rmask,
    .rvfi_csr_mscratch_wmask,
    .rvfi_csr_mscratch_rdata,
    .rvfi_csr_mscratch_wdata,
    .rvfi_csr_mepc_rmask,
    .rvfi_csr_mepc_wmask,
    .rvfi_csr_mepc_rdata,
    .rvfi_csr_mepc_wdata,
    .rvfi_csr_mcause_rmask,
    .rvfi_csr_mcause_wmask,
    .rvfi_csr_mcause_rdata,
    .rvfi_csr_mcause_wdata,
    .rvfi_csr_mtval_rmask,
    .rvfi_csr_mtval_wmask,
    .rvfi_csr_mtval_rdata,
    .rvfi_csr_mtval_wdata,
    .rvfi_csr_mcountinhibit_rmask,
    .rvfi_csr_mcountinhibit_wmask,
    .rvfi_csr_mcountinhibit_rdata,
    .rvfi_csr_mcountinhibit_wdata,
    .rvfi_csr_mcycle_rmask,
    .rvfi_csr_mcycle_wmask,
    .rvfi_csr_mcycle_rdata,
    .rvfi_csr_mcycle_wdata,
    .rvfi_csr_minstret_rmask,
    .rvfi_csr_minstret_wmask,
    .rvfi_csr_minstret_rdata,
    .rvfi_csr_minstret_wdata,
    .rvfi_ext_irq_valid,
    .rvfi_ext_irq_cause,
    .rvfi_ext_irq_mip,
    .rvfi_ext_mip
`endif
  );

`ifdef RVP_ASSERT
  always @(posedge clk_i) begin
    if (rst_n) begin
      // One outstanding data access: the three sources never answer together.
      a_one_d_response: assert ((32'(br_d_rsp_valid) + 32'(tmr_rsp_valid) + 32'(loc_valid_q)) <= 32'd1);
      a_one_i_response: assert (!(br_i_rsp_valid && i_err_q));
    end
  end
`endif

endmodule
