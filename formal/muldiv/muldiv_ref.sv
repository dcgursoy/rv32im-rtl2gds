// Reference results of the multiply/divide unit at reduced operand width, from docs/spec.md
// section 3.1. Used by the equivalence proof muldiv_eq.sv.
//
// Quotient and remainder are written with / and %. The product is written as the sum of the
// products of a with the digits of b, MUL_STEP bits each, because a solver needs many minutes to
// see that two multipliers of different structure agree. That this sum is a * b is not left to
// the reader: muldiv_ref_tb.sv compares it with * for every operand pair.
module muldiv_ref #(
  parameter int unsigned W        = 8,
  parameter int unsigned MUL_STEP = 8
) (
  input  logic [2:0]     op_i,              // funct3
  input  logic [W-1:0]   a_i,
  input  logic [W-1:0]   b_i,
  output logic [W-1:0]   y_o
);
  localparam int unsigned N = W / MUL_STEP; // digits

  // --- Product --------------------------------------------------------------------------------
  // MULH takes both operands signed, MULHSU only a, MULHU none; the low half is the same for all.
  logic signed [2*W:0] ma;
  logic signed [2*W:0] sum [0:N];

  assign ma     = {{(W+1){a_i[W-1] && (op_i[1:0] != 2'b11)}}, a_i};
  assign sum[0] = '0;

  for (genvar i = 0; i < N; i++) begin : g_digit
    // The digits are unsigned except the top one of a signed b.
    logic signed [2*W:0] digit;
    assign digit = {{(2*W+1-MUL_STEP){(i == N-1) && b_i[W-1] && (op_i[1:0] == 2'b01)}},
                    b_i[MUL_STEP*i +: MUL_STEP]};
    assign sum[i+1] = sum[i] + ((ma * digit) <<< (MUL_STEP * i));
  end

  // --- Quotient and remainder -----------------------------------------------------------------
  logic signed [W:0] da, db, dq, dr;

  assign da = {a_i[W-1] && !op_i[0], a_i};
  assign db = {b_i[W-1] && !op_i[0], b_i};
  assign dq = da / db;
  assign dr = da % db;

  always_comb begin
    case (op_i)
      3'b000:                 y_o = sum[N][W-1:0];
      3'b001, 3'b010, 3'b011: y_o = sum[N][2*W-1:W];
      3'b100, 3'b101:         y_o = (b_i == '0) ? '1  : dq[W-1:0];
      default:                y_o = (b_i == '0) ? a_i : dr[W-1:0];
    endcase
  end
endmodule
