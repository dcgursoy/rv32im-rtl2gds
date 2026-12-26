// Properties of rvp_timer alone (docs/spec.md section 5.13), proven by induction.
//
// A model written from the register table runs next to the block, with a byte as its unit
// instead of a word. Requests are free: any offset, any strobes, in any cycle.

module timer_props (
  input logic clk_i
);
  (* anyseq *) logic        req, we;
  (* anyseq *) logic [15:2] off;
  (* anyseq *) logic [3:0]  strb;
  (* anyseq *) logic [31:0] wdata;

  logic rst_ni;
  assign rst_ni = !$initstate;

  logic        rsp_valid, rsp_err, irq_timer, irq_soft;
  logic [31:0] rsp_rdata;

  rvp_timer dut (
    .clk_i, .rst_ni, .req_valid_i(req), .req_offset_i(off), .req_we_i(we), .req_strb_i(strb), .req_wdata_i(wdata),
    .rsp_valid_o(rsp_valid), .rsp_rdata_o(rsp_rdata), .rsp_err_o(rsp_err), .irq_timer_o(irq_timer), .irq_soft_o(irq_soft));

  // --- Model ----------------------------------------------------------------------------------
  // Bytes 0 to 7 of mtimecmp and of mtime. A write that reaches mtime stops its increment,
  // whatever its strobes are.
  logic        s_soft;
  logic [63:0] s_cmp, s_time;
  logic        s_due, s_rsp, s_err;
  logic [31:0] s_rdata;
  logic [15:0] addr;
  logic        in_soft, in_cmp, in_time;

  assign addr    = {off, 2'b00};
  assign in_soft = (addr == 16'h0000);
  assign in_cmp  = (addr == 16'h4000) || (addr == 16'h4004);
  assign in_time = (addr == 16'hBFF8) || (addr == 16'hBFFC);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      s_soft <= 1'b0;
      s_cmp  <= 64'hFFFF_FFFF_FFFF_FFFF;
      s_time <= 64'd0;
      {s_due, s_rsp, s_err} <= 3'b000;
      s_rdata <= 32'd0;
    end else begin
      s_time <= s_time + ((req && we && in_time) ? 64'd0 : 64'd1);
      for (int b = 0; b < 8; b++) begin
        if (req && we && (addr[2] == (b > 3)) && strb[b % 4]) begin
          if (in_cmp)  s_cmp[8*b +: 8]  <= wdata[8*(b % 4) +: 8];
          if (in_time) s_time[8*b +: 8] <= wdata[8*(b % 4) +: 8];
        end
      end
      if (req && we && in_soft && strb[0]) s_soft <= wdata[0];
      s_due <= !(s_time < s_cmp);
      s_rsp <= req;
      if (req) begin
        s_err   <= !(in_soft || in_cmp || in_time);
        s_rdata <= in_soft ? 32'(s_soft) :
                   in_cmp  ? (addr[2] ? s_cmp[63:32] : s_cmp[31:0]) :
                   in_time ? (addr[2] ? s_time[63:32] : s_time[31:0]) : 32'd0;
      end
    end
  end

  (* hierconn *) wire [63:0] \dut.mtime_q ;
  (* hierconn *) wire [63:0] \dut.mtimecmp_q ;

  always @(posedge clk_i) begin
    if (rst_ni) begin
      p_t_rsp:   assert (rsp_valid == s_rsp);
      p_t_err:   assert (!rsp_valid || (rsp_err == s_err));
      p_t_rdata: assert (!rsp_valid || rsp_err || (rsp_rdata == s_rdata));
      p_t_irq:   assert (irq_timer == s_due);
      p_t_soft:  assert (irq_soft == s_soft);
      i_t_time:  assert (\dut.mtime_q == s_time);
      i_t_cmp:   assert (\dut.mtimecmp_q == s_cmp);
      i_t_rdata: assert (!s_rsp || (rsp_rdata == s_rdata));
    end
  end
endmodule
