// Unit test of rvp_btb against the tables of docs/predictor.md section 2.
//
// The model is written from the document and not from the module: for every entry it keeps the whole address
// behind the instruction and the whole target, and derives from them what the buffer may
// show. Random instructions come from a few places that share entries, share tags, or lie on
// both sides of a border between two blocks.

module btb_tb;
  parameter int unsigned ENTRIES = 16;
  localparam int CYCLES = 200000;

  logic clk = 1'b0, rst_n = 1'b1;
  always #5 clk = !clk;

  logic [31:0] rd_seq, wr_seq, wr_target, rd_target;
  logic        hit, wr_valid, wr_jumped, wr_right, wr_taken;

  rvp_btb #(.ENTRIES(ENTRIES)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .rd_seq_i(rd_seq[31:2]), .rd_hit_o(hit), .rd_target_o(rd_target[31:2]),
    .wr_valid_i(wr_valid), .wr_seq_i(wr_seq[31:2]), .wr_jumped_i(wr_jumped), .wr_right_i(wr_right),
    .wr_taken_i(wr_taken), .wr_target_i(wr_target[31:2]));
  assign rd_target[1:0] = 2'b00;

  logic        m_valid [ENTRIES], m_strong [ENTRIES];
  logic [31:0] m_seq [ENTRIES], m_target [ENTRIES];

  function automatic int entry(input logic [31:0] seq);
    entry = int'((seq >> 2) % ENTRIES);
  endfunction
  function automatic logic [31:0] tag(input logic [31:0] seq);
    tag = ((seq >> 2) / ENTRIES) % 256;
  endfunction

  function automatic logic [31:0] place();
    case ($urandom & 32'd3)
      0:       place = 32'h8000_0000 + (($urandom & 32'h1f) << 2);
      1:       place = 32'h8000_0000 + ((32'(ENTRIES) << 2) * ($urandom & 32'h3)) + (($urandom & 32'h7) << 2);
      2:       place = 32'h8000_3fc0 + (($urandom & 32'h1f) << 2);            // around a border
      default: place = 32'h8000_0000 + ((32'(ENTRIES) << 10) * ($urandom & 32'h3)) + (($urandom & 32'h7) << 2);   // the same tags
    endcase
  endfunction

  int errors = 0, checks = 0, hits = 0, seen_weak = 0, seen_kept = 0, seen_far = 0, seen_stay = 0, e;
  logic [31:0] w;

  initial begin
    rd_seq = 0; wr_seq = 0; wr_target = 0; wr_valid = 0; wr_jumped = 0; wr_right = 0; wr_taken = 0;
    #1 rst_n = 1'b0;
    repeat (2) @(posedge clk);
    #1 rst_n = 1'b1;
    for (int i = 0; i < ENTRIES; i++) begin m_valid[i] = 1'b0; m_strong[i] = 1'b0; m_seq[i] = 0; m_target[i] = 0; end
    for (int n = 0; n < CYCLES; n++) begin
      wr_valid  = ($urandom & 32'd3) != 0;
      wr_seq    = place();
      wr_target = place();
      wr_taken  = $urandom;
      wr_jumped = $urandom;
      wr_right  = wr_taken && wr_jumped && (($urandom & 32'd1) != 0);
      rd_seq    = (($urandom & 32'd3) == 0) ? wr_seq : place();
      if (($urandom & 32'd4095) == 0) begin                 // a reset forgets every entry
        rst_n = 1'b0;
        for (int i = 0; i < ENTRIES; i++) begin m_valid[i] = 1'b0; m_strong[i] = 1'b0; end
      end
      #4;
      // The answer is that of the entries as they were before this clock edge.
      e = entry(rd_seq);
      checks = checks + 1;
      if (hit != (m_valid[e] && (tag(m_seq[e]) == tag(rd_seq)))) errors = errors + 1;
      if (hit) begin
        hits = hits + 1;
        w = (rd_seq & 32'hffff_c000) | (m_target[e] & 32'h0000_3ffc);
        if (rd_target != w) errors = errors + 1;
      end
      @(posedge clk);
      if (rst_n && wr_valid) begin
        e = entry(wr_seq);
        if (wr_taken && wr_right) m_strong[e] = 1'b1;
        else if (wr_taken && ((wr_target >> 14) == (wr_seq >> 14)) && m_strong[e]) begin
          m_strong[e] = 1'b0; seen_stay = seen_stay + 1;
        end else if (wr_taken && ((wr_target >> 14) == (wr_seq >> 14))) begin
          m_valid[e] = 1'b1; m_strong[e] = 1'b0; m_seq[e] = wr_seq; m_target[e] = wr_target;
        end else begin
          if (wr_taken) seen_far = seen_far + 1;
          if (wr_jumped) begin
            if (m_strong[e]) begin m_strong[e] = 1'b0; seen_kept = seen_kept + 1; end
            else             begin m_valid[e]  = 1'b0; seen_weak = seen_weak + 1; end
          end
        end
      end
      #1 rst_n = 1'b1;
    end
    if (errors == 0 && hits > 1000 && seen_weak > 1000 && seen_kept > 1000 && seen_far > 1000 && seen_stay > 1000)
      $display("UNIT PASS btb entries=%0d checks=%0d hits=%0d", ENTRIES, checks, hits);
    else
      $display("UNIT FAIL btb entries=%0d errors=%0d hits=%0d weak=%0d kept=%0d far=%0d", ENTRIES, errors, hits, seen_weak, seen_kept, seen_far);
    $finish;
  end
endmodule
