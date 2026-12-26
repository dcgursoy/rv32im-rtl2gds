// Unit test of rvp_timer (docs/spec.md section 5.13) against a model that is written on whole
// 64-bit numbers. Random reads and writes with every strobe pattern, at offsets with and without
// a register; the compare is walked across the 32-bit boundary; the interrupt outputs are
// checked in every cycle.
module timer_tb;
  logic        clk = 1'b0, rst_n = 1'b1;
  logic        req_valid = 1'b0, req_we;
  logic [15:2] req_offset;
  logic [3:0]  req_strb;
  logic [31:0] req_wdata, rsp_rdata;
  logic        rsp_valid, rsp_err, irq_timer, irq_soft;

  always #5 clk = !clk;

  rvp_timer dut (.clk_i(clk), .rst_ni(rst_n), .req_valid_i(req_valid), .req_offset_i(req_offset),
                 .req_we_i(req_we), .req_strb_i(req_strb), .req_wdata_i(req_wdata),
                 .rsp_valid_o(rsp_valid), .rsp_rdata_o(rsp_rdata), .rsp_err_o(rsp_err),
                 .irq_timer_o(irq_timer), .irq_soft_o(irq_soft));

  int errors = 0, checks = 0, edges = 0, good = 0, refused = 0;

  // Model: the state during the current cycle
  longint unsigned m_time, m_cmp;
  bit              m_msip, m_irq, m_rsp_valid, m_rsp_err;
  int unsigned     m_rdata;

  task automatic expect_eq(input string what, input logic [31:0] got, input logic [31:0] want);
    checks++;
    if (got !== want) begin
      errors++;
      if (errors < 20) $display("timer_tb: %s got %h want %h (mtime %h mtimecmp %h)", what, got, want, m_time, m_cmp);
    end
  endtask

  task automatic model_reset();
    m_time = 0; m_cmp = 64'hFFFF_FFFF_FFFF_FFFF; m_msip = 0; m_irq = 0; m_rsp_valid = 0; m_rsp_err = 0;
  endtask

  // One cycle: apply the request, check the outputs of this cycle, step the model at the edge.
  task automatic cycle_with(input bit v, input int off, input bit we, input int strb, input int unsigned data);
    longint unsigned mask, wide, n_time;
    bit err, was;
    int unsigned rdata;
    req_valid = v; req_offset = 14'(off >> 2); req_we = we; req_strb = 4'(strb); req_wdata = data;
    #1;
    expect_eq("rsp_valid", 32'(rsp_valid), 32'(m_rsp_valid));
    if (m_rsp_valid) begin
      expect_eq("rsp_err", 32'(rsp_err), 32'(m_rsp_err));
      if (!m_rsp_err) expect_eq("rsp_rdata", rsp_rdata, m_rdata);
    end
    expect_eq("irq_timer", 32'(irq_timer), 32'(m_irq));
    expect_eq("irq_soft", 32'(irq_soft), 32'(m_msip));

    err = 0; rdata = 0;
    mask = 0;
    for (int i = 0; i < 4; i++) if (strb[i]) mask += 64'(255) << (8 * i);
    wide   = 64'(data) & mask;
    was    = (m_time >= m_cmp);
    n_time = m_time + 1;
    case (off & 32'hFFFC)
      32'h0000: begin rdata = 32'(m_msip); if (v && we && strb[0]) m_msip = data[0]; end
      32'h4000: begin rdata = 32'(m_cmp & 64'hFFFF_FFFF);
                      if (v && we) m_cmp = (m_cmp & ~mask) | wide; end
      32'h4004: begin rdata = 32'(m_cmp >> 32);
                      if (v && we) m_cmp = (m_cmp & ~(mask << 32)) | (wide << 32); end
      32'hBFF8: begin rdata = 32'(m_time & 64'hFFFF_FFFF);
                      if (v && we) n_time = (m_time & ~mask) | wide; end
      32'hBFFC: begin rdata = 32'(m_time >> 32);
                      if (v && we) n_time = (m_time & ~(mask << 32)) | (wide << 32); end
      default:  err = 1;
    endcase
    if (m_irq != was) edges++;
    m_irq = was; m_time = n_time;
    m_rsp_valid = v;
    if (v) begin m_rsp_err = err; m_rdata = rdata; if (err) refused++; else good++; end
    @(posedge clk); #1;
  endtask

  task automatic wr(input int off, input int unsigned data);
    cycle_with(1, off, 1, 15, data);
  endtask

  function automatic int any_offset();
    case ($urandom % 8)
      0: any_offset = 32'h0000;
      1: any_offset = 32'h4000;
      2: any_offset = 32'h4004;
      3: any_offset = 32'hBFF8;
      4: any_offset = 32'hBFFC;
      5: any_offset = int'($urandom) & 32'hFFFC;
      6: any_offset = (32'h4000 ^ (1 << ($urandom % 16))) & 32'hFFFC;
      default: any_offset = (32'hBFF8 ^ (1 << ($urandom % 16))) & 32'hFFFC;
    endcase
  endfunction

  initial begin
    int unsigned base;
    int strb;
    #1 rst_n = 1'b0;
    model_reset();
    req_offset = '0; req_we = 0; req_strb = 0; req_wdata = 0;
    repeat (3) @(posedge clk);
    #1 rst_n = 1'b1;

    // Every offset of the region, read and written: only five words exist.
    for (int off = 0; off < 65536; off += 4) begin
      cycle_with(1, off, 0, 15, 0);
      if (off[3:2] == 2'd0 || off < 64) cycle_with(1, off, 1, 0, 32'hFFFF_FFFF);
    end

    // The compare across the 32-bit boundary and around equality, in both directions.
    for (int d = -6; d <= 6; d++) begin
      wr(32'h4004, 32'd1);
      wr(32'h4000, (d < 0) ? 32'd0 : 32'(d));
      if (d < 0) begin wr(32'h4004, 32'd0); wr(32'h4000, 32'(d)); end
      wr(32'hBFFC, 32'd0);
      wr(32'hBFF8, 32'hFFFF_FFF4);
      repeat (30) cycle_with(0, 0, 0, 0, 0);
    end
    wr(32'h4004, 32'hFFFF_FFFF);
    wr(32'h4000, 32'hFFFF_FFFF);
    wr(32'hBFFC, 32'hFFFF_FFFF);
    wr(32'hBFF8, 32'hFFFF_FFFA);               // and the wrap at 2^64
    repeat (12) cycle_with(0, 0, 0, 0, 0);

    // Random traffic. Values stay close together so that the compare result changes often.
    base = $urandom;
    for (int n = 0; n < 60000; n++) begin
      if (n % 500 == 0) base = ($urandom % 3 == 0) ? 32'hFFFF_FFF0 : $urandom;
      strb = ($urandom % 2 == 0) ? 15 : int'($urandom % 16);
      cycle_with($urandom % 4 != 0, any_offset(), $urandom % 2 == 0, strb,
                 ($urandom % 4 == 0) ? $urandom % 2 : base + ($urandom % 64));
    end
    if (edges < 200) begin errors++; $display("timer_tb: the timer interrupt changed only %0d times", edges); end

    // Reset in the middle of traffic
    wr(32'h0000, 32'd1);
    cycle_with(1, 32'h4000, 0, 15, 0);
    rst_n = 1'b0;
    #1;
    model_reset();
    expect_eq("rsp_valid in reset", 32'(rsp_valid), 32'd0);
    expect_eq("irq_soft in reset", 32'(irq_soft), 32'd0);
    req_valid = 1'b0;
    @(posedge clk); #1 rst_n = 1'b1;
    for (int n = 0; n < 5; n++) cycle_with(1, 32'hBFF8, 0, 15, 0);

    if (errors == 0) $display("UNIT PASS timer_tb: %0d checks, %0d accesses, %0d refused, %0d interrupt edges", checks, good, refused, edges);
    else             $display("UNIT FAIL timer_tb: %0d of %0d checks", errors, checks);
    $finish;
  end
endmodule
