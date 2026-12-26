// rvp_timer: machine timer and software interrupt, a slave on the data interface
// (docs/spec.md section 5.13).
//
// The registers sit at the offsets of the conventional CLINT layout. The wrapper selects this
// block for the 64 KiB region at TIMER_BASE and passes the offset. A request is accepted in
// the cycle it is made and answered in the next one; an offset without a register gets an
// error response.

module rvp_timer (
  input  logic        clk_i,
  input  logic        rst_ni,

  // slave port: a request is accepted at once, so there is no ready
  input  logic        req_valid_i,
  input  logic [15:2] req_offset_i,
  input  logic        req_we_i,
  input  logic [3:0]  req_strb_i,
  input  logic [31:0] req_wdata_i,
  output logic        rsp_valid_o,
  output logic [31:0] rsp_rdata_o,
  output logic        rsp_err_o,

  output logic        irq_timer_o,
  output logic        irq_soft_o
);

  localparam logic [15:2] OFF_MSIP      = 14'h0000;          // 0x0000
  localparam logic [15:2] OFF_MTIMECMP  = 14'h1000;          // 0x4000
  localparam logic [15:2] OFF_MTIMECMPH = 14'h1001;          // 0x4004
  localparam logic [15:2] OFF_MTIME     = 14'h2FFE;          // 0xBFF8
  localparam logic [15:2] OFF_MTIMEH    = 14'h2FFF;          // 0xBFFC

  logic        msip_q, msip_d;
  logic [63:0] mtimecmp_q, mtimecmp_d, mtime_q, mtime_d;
  logic        rsp_valid_q, rsp_err_q, rsp_err_d, irq_timer_q;
  logic [31:0] rsp_rdata_q, rsp_rdata_d;

  // The strobed bytes of a word take the written value, the others keep theirs.
  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] data,
                                        input logic [3:0] strb);
    merge = old;
    for (int i = 0; i < 4; i++) begin
      if (strb[i]) merge[8*i +: 8] = data[8*i +: 8];
    end
  endfunction

  logic we;
  assign we = req_valid_i && req_we_i;

  always_comb begin
    msip_d      = msip_q;
    mtimecmp_d  = mtimecmp_q;
    mtime_d     = mtime_q + 64'd1;       // a write to either word replaces the increment
    rsp_rdata_d = 32'd0;
    rsp_err_d   = 1'b0;

    case (req_offset_i)
      OFF_MSIP: begin
        rsp_rdata_d = {31'd0, msip_q};
        if (we && req_strb_i[0]) msip_d = req_wdata_i[0];
      end
      OFF_MTIMECMP: begin
        rsp_rdata_d = mtimecmp_q[31:0];
        if (we) mtimecmp_d[31:0] = merge(mtimecmp_q[31:0], req_wdata_i, req_strb_i);
      end
      OFF_MTIMECMPH: begin
        rsp_rdata_d = mtimecmp_q[63:32];
        if (we) mtimecmp_d[63:32] = merge(mtimecmp_q[63:32], req_wdata_i, req_strb_i);
      end
      OFF_MTIME: begin
        rsp_rdata_d = mtime_q[31:0];
        if (we) mtime_d = {mtime_q[63:32], merge(mtime_q[31:0], req_wdata_i, req_strb_i)};
      end
      OFF_MTIMEH: begin
        rsp_rdata_d = mtime_q[63:32];
        if (we) mtime_d = {merge(mtime_q[63:32], req_wdata_i, req_strb_i), mtime_q[31:0]};
      end
      default: rsp_err_d = 1'b1;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      msip_q      <= 1'b0;
      mtimecmp_q  <= '1;
      mtime_q     <= '0;
      irq_timer_q <= 1'b0;
      rsp_valid_q <= 1'b0;
      rsp_err_q   <= 1'b0;
      rsp_rdata_q <= '0;
    end else begin
      msip_q      <= msip_d;
      mtimecmp_q  <= mtimecmp_d;
      mtime_q     <= mtime_d;
      irq_timer_q <= (mtime_q >= mtimecmp_q);
      rsp_valid_q <= req_valid_i;
      if (req_valid_i) begin
        rsp_err_q   <= rsp_err_d;
        rsp_rdata_q <= rsp_rdata_d;
      end
    end
  end

  assign rsp_valid_o = rsp_valid_q;
  assign rsp_err_o   = rsp_err_q;
  assign rsp_rdata_o = rsp_rdata_q;
  assign irq_timer_o = irq_timer_q;
  assign irq_soft_o  = msip_q;

endmodule
