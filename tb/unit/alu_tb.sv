// Unit test of rvp_alu: every operation on all pairs of corner values and on random pairs,
// compared with the SystemVerilog operators.
module alu_tb;
  rvp_pkg::alu_op_e op;
  logic [31:0] a, b, y, want;
  int errors = 0, checks = 0;

  rvp_alu dut (.op_i(op), .a_i(a), .b_i(b), .result_o(y));

  function automatic logic [31:0] corner(input int i);
    case (i)
      0: corner = 32'h0000_0000;
      1: corner = 32'h0000_0001;
      2: corner = 32'hFFFF_FFFF;
      3: corner = 32'h7FFF_FFFF;
      4: corner = 32'h8000_0000;
      5: corner = 32'h8000_0001;
      6: corner = 32'h0000_001F;
      7: corner = 32'h0000_0020;
      8: corner = 32'hAAAA_AAAA;
      9: corner = 32'h5555_5555;
      10: corner = 32'hFFFF_FFE0;
      default: corner = 32'h0001_0000;
    endcase
  endfunction

  task automatic check_all;
    for (int o = 0; o < 10; o++) begin
      op = rvp_pkg::alu_op_e'(o[3:0]);
      #1;
      case (o)
        0: want = a + b;
        1: want = a - b;
        2: want = a << b[4:0];
        3: want = ($signed(a) < $signed(b)) ? 32'd1 : 32'd0;
        4: want = (a < b) ? 32'd1 : 32'd0;
        5: want = a ^ b;
        6: want = a >> b[4:0];
        7: want = $unsigned($signed(a) >>> b[4:0]);
        8: want = a | b;
        default: want = a & b;
      endcase
      checks++;
      if (y !== want) begin
        errors++;
        if (errors < 20) $display("alu_tb: op %0d a %h b %h got %h want %h", o, a, b, y, want);
      end
    end
  endtask

  initial begin
    for (int i = 0; i < 12; i++) begin
      for (int j = 0; j < 12; j++) begin
        a = corner(i); b = corner(j);
        check_all;
      end
    end
    // every shift amount
    for (int s = 0; s < 32; s++) begin
      a = 32'h8421_F731; b = s; check_all;
      a = 32'h7BDE_08CE; b = s; check_all;
    end
    for (int n = 0; n < 20000; n++) begin
      a = $urandom; b = $urandom;
      if (n % 8 == 0) b = a;
      if (n % 8 == 1) b = a + 32'd1;
      check_all;
    end
    if (errors == 0) $display("UNIT PASS alu_tb: %0d checks", checks);
    else             $display("UNIT FAIL alu_tb: %0d of %0d checks", errors, checks);
    $finish;
  end
endmodule
