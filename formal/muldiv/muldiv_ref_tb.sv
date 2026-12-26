// The reference muldiv_ref.sv against the operators *, / and % on 64-bit integers, for every
// operation and every operand pair at the width given. Run by scripts/muldiv_eq.sh.
module muldiv_ref_tb;
  parameter int unsigned W        = 8;
  parameter int unsigned MUL_STEP = 8;

  logic [2:0]   op;
  logic [W-1:0] a, b, y;
  muldiv_ref #(.W(W), .MUL_STEP(MUL_STEP)) dut (.op_i(op), .a_i(a), .b_i(b), .y_o(y));

  function automatic longint value(input logic [W-1:0] x, input bit is_signed);
    value = longint'({1'b0, x});
    if (is_signed && x[W-1]) value -= 64'sd1 <<< W;
  endfunction

  longint      sa, sb, want;
  int unsigned count = 0, bad = 0;

  initial begin
    for (int o = 0; o < 8; o++) begin
      for (int i = 0; i < 2**W; i++) begin
        for (int j = 0; j < 2**W; j++) begin
          op = 3'(o); a = W'(i); b = W'(j);
          #1;
          // funct3: MUL MULH MULHSU MULHU DIV DIVU REM REMU
          sa = value(a, !(o == 3 || o == 5 || o == 7));
          sb = value(b, o == 0 || o == 1 || o == 4 || o == 6);
          case (o)
            0:       want = sa * sb;
            1, 2, 3: want = (sa * sb) >>> W;
            4, 5:    want = (sb == 0) ? -64'sd1 : sa / sb;
            default: want = (sb == 0) ? sa : sa % sb;
          endcase
          count++;
          if (y !== want[W-1:0]) begin
            bad++;
            if (bad < 10) $display("op %0d a %h b %h: %h, expected %h", o, a, b, y, want[W-1:0]);
          end
        end
      end
    end
    $display("REFERENCE %0d operand pairs and operations, %0d wrong", count, bad);
    $finish;
  end
endmodule
