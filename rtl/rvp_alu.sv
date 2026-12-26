// rvp_alu: arithmetic and logic unit, combinational (docs/spec.md section 5.5).
//
// One adder does ADD, SUB and both comparisons. The barrel shifter shifts right only; a left
// shift reverses the operand before and the result after, so there is one set of shift muxes.

module rvp_alu (
  input  rvp_pkg::alu_op_e op_i,
  input  logic [31:0]      a_i,
  input  logic [31:0]      b_i,
  output logic [31:0]      result_o
);

  // --- Adder: a + b, or a - b for SUB, SLT and SLTU -------------------------------------------
  logic        subtract;
  logic [32:0] sum;          // bit 32 is the carry out; for a - b it is 1 when a >= b unsigned
  logic        lt_unsigned, lt_signed;

  assign subtract = (op_i != rvp_pkg::ALU_ADD);
  assign sum      = {1'b0, a_i} + {1'b0, b_i ^ {32{subtract}}} + {32'b0, subtract};

  assign lt_unsigned = !sum[32];
  // With equal signs the difference cannot overflow and its sign decides; otherwise the
  // negative operand is the smaller one.
  assign lt_signed   = (a_i[31] == b_i[31]) ? sum[31] : a_i[31];

  // --- Shifter --------------------------------------------------------------------------------
  function automatic logic [31:0] reverse(input logic [31:0] x);
    for (int i = 0; i < 32; i++) reverse[i] = x[31-i];
  endfunction

  logic               left, fill;
  logic [31:0]        shift_in;
  logic signed [32:0] shift_ext;
  logic [31:0]        shift_right;

  assign left        = (op_i == rvp_pkg::ALU_SLL);
  assign fill        = (op_i == rvp_pkg::ALU_SRA) && a_i[31];
  assign shift_in    = left ? reverse(a_i) : a_i;
  assign shift_ext   = {fill, shift_in};
  assign shift_right = 32'(shift_ext >>> b_i[4:0]);

  // --- Result ---------------------------------------------------------------------------------
  always_comb begin
    case (op_i)
      rvp_pkg::ALU_ADD,
      rvp_pkg::ALU_SUB:  result_o = sum[31:0];
      rvp_pkg::ALU_SLL:  result_o = reverse(shift_right);
      rvp_pkg::ALU_SLT:  result_o = {31'b0, lt_signed};
      rvp_pkg::ALU_SLTU: result_o = {31'b0, lt_unsigned};
      rvp_pkg::ALU_XOR:  result_o = a_i ^ b_i;
      rvp_pkg::ALU_SRL,
      rvp_pkg::ALU_SRA:  result_o = shift_right;
      rvp_pkg::ALU_OR:   result_o = a_i | b_i;
      rvp_pkg::ALU_AND:  result_o = a_i & b_i;
      default:           result_o = sum[31:0];
    endcase
  end

endmodule
