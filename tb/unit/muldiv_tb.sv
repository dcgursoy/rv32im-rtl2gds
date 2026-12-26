// Unit test of rvp_muldiv against the SystemVerilog operators and the two special cases of
// docs/spec.md section 3.1 (division by zero, overflow).
//
// MD_WIDTH = 8 under Verilator: every operand pair for every operation. Otherwise all pairs of
// corner values and random pairs. Every operation is checked for its exact latency (section
// 5.11). Some are held in EX after they are done (the result has to stay), some are aborted by
// a flush in a random cycle, and the next operation follows directly.
module muldiv_tb #(
  parameter int unsigned MD_WIDTH = 32,
  parameter int unsigned MUL_STEP = 8
);
  localparam int unsigned W = MD_WIDTH;

  logic         clk = 1'b0, rst_n = 1'b0;
  logic         valid = 1'b0, adv, flush = 1'b0, hold = 1'b0, done;
  logic [2:0]   op = '0;
  logic [W-1:0] a = '0, b = '0, y;
  int           errors = 0, checks = 0, aborts = 0, holds = 0;

  assign adv = done && !hold;            // like ex_adv: not before the unit is done

  rvp_muldiv #(.MD_WIDTH(W), .MUL_STEP(MUL_STEP)) dut (
    .clk_i(clk), .rst_ni(rst_n), .valid_i(valid), .op_i(op), .a_i(a), .b_i(b),
    .adv_i(adv), .flush_i(flush), .done_o(done), .result_o(y)
  );

  function automatic logic [W-1:0] want(input logic [2:0] o, input logic [W-1:0] x, input logic [W-1:0] z);
    logic signed [2*W+1:0] xs, xu, zs, zu, p;
    logic signed [W:0]     dx, dz, q, r;
    xs = {{(W+2){x[W-1]}}, x};
    zs = {{(W+2){z[W-1]}}, z};
    xu = {{(W+2){1'b0}}, x};
    zu = {{(W+2){1'b0}}, z};
    case (o)
      3'd0, 3'd1: p = xs * zs;
      3'd2:       p = xs * zu;
      default:    p = xu * zu;
    endcase
    // One bit more than the operands: the overflow case is an ordinary division here.
    dx = {!o[0] && x[W-1], x};
    dz = {!o[0] && z[W-1], z};
    if (z == '0) begin
      q = '1;
      r = dx;
    end else begin
      q = dx / dz;
      r = dx % dz;
    end
    case (o)
      3'd0:             want = p[W-1:0];
      3'd1, 3'd2, 3'd3: want = p[2*W-1:W];
      3'd4, 3'd5:       want = q[W-1:0];
      default:          want = r[W-1:0];
    endcase
  endfunction

  function automatic logic [W-1:0] corner(input int i);
    logic [W-1:0] one;
    one = 1;
    case (i)
      0:       corner = '0;
      1:       corner = one;
      2:       corner = '1;
      3:       corner = {1'b0, {(W-1){1'b1}}};
      4:       corner = {1'b1, {(W-1){1'b0}}};
      5:       corner = {1'b1, {(W-2){1'b0}}, 1'b1};
      6:       corner = {{(W-1){1'b1}}, 1'b0};
      7:       corner = {(W/2){2'b01}};
      8:       corner = {(W/2){2'b10}};
      9:       corner = 3;
      10:      corner = {(W/8){8'h80}};
      default: corner = one << (W/2);
    endcase
  endfunction

  task automatic tick;
    #1 clk = 1'b1;
    #1 clk = 1'b0;
  endtask

  task automatic report(input string what);
    errors++;
    if (errors < 20) $display("muldiv_tb: %s: op %0d a %h b %h got %h want %h", what, op, a, b, y, want(op, a, b));
  endtask

  // One operation. abort_at >= 0 flushes it in that cycle; hold_for keeps it in EX when done.
  task automatic run(input logic [2:0] o, input logic [W-1:0] x, input logic [W-1:0] z,
                     input int abort_at, input int hold_for);
    int cycles, latency;
    logic [W-1:0] ref_y;
    latency = o[2] ? W + 3 : 1 + W / MUL_STEP;
    ref_y = want(o, x, z);
    op = o; a = x; b = z; valid = 1'b1; hold = (hold_for > 0);
    cycles = 1;
    #1;
    while (!done && cycles <= latency && abort_at != cycles - 1) begin
      tick;
      // Only the first cycle may read the operands.
      a = ~x; b = z ^ {W{cycles[0]}};
      cycles++;
      #1;
    end
    if (abort_at == cycles - 1) begin
      flush = 1'b1;
      tick;
      flush = 1'b0;
      aborts++;
    end else begin
      checks++;
      if (cycles != latency || !done) report("latency");
      if (y !== ref_y) begin a = x; b = z; report("result"); end
      for (int h = 0; h < hold_for; h++) begin
        tick;
        #1;
        if (h == hold_for - 1) hold = 1'b0;
        #1;
        if (y !== ref_y || !done) begin a = x; b = z; report("held result"); end
        holds++;
      end
      tick;
    end
    valid = 1'b0;
  endtask

  int pairs;

  initial begin
    tick; tick;
    rst_n = 1'b1;
    tick;
    for (int o = 0; o < 8; o++) begin
      for (int i = 0; i < 12; i++) begin
        for (int j = 0; j < 12; j++) begin
          run(o[2:0], corner(i), corner(j), -1, 0);
          run(o[2:0], corner(j), corner(i), $urandom_range(W + 2, 0), 0);
        end
      end
    end
`ifdef VERILATOR
    if (W == 8) begin
      for (int o = 0; o < 8; o++)
        for (int i = 0; i < 65536; i++)
          run(o[2:0], i[W-1:0], i[2*W-1:W], -1, 0);
    end
    pairs = 200000;
`else
    pairs = 6000;
`endif
    for (int n = 0; n < pairs; n++) begin
      logic [W-1:0] x, z;
      x = $urandom; z = $urandom;
      if (n % 4 == 1) z = z >> $urandom_range(W - 1, 0);
      if (n % 4 == 2) x = x >> $urandom_range(W - 1, 0);
      if (n % 16 == 3) z = x;
      run($urandom_range(7, 0), x, z, (n % 5 == 0) ? $urandom_range(W + 2, 0) : -1,
          (n % 7 == 0) ? $urandom_range(3, 1) : 0);
      if (n % 3 == 0) tick;
    end
    if (errors == 0) $display("UNIT PASS muldiv width=%0d step=%0d checks=%0d held=%0d aborted=%0d",
                              W, MUL_STEP, checks, holds, aborts);
    else             $display("UNIT FAIL muldiv: %0d errors in %0d checks", errors, checks);
    $finish;
  end
endmodule
