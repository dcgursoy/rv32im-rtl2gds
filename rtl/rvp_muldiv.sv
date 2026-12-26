// rvp_muldiv: multiply/divide unit in EX (docs/spec.md section 5.11).
//
// One set of registers serves both operations. The first cycle only latches the operands.
//   Multiply: shift-and-add, MUL_STEP bits of the multiplier per cycle, low bits first.
//             1 + MD_WIDTH / MUL_STEP cycles.
//   Divide:   restoring division on magnitudes, one quotient bit per cycle, between a cycle
//             that takes absolute values and a cycle that sets the signs. MD_WIDTH + 3 cycles.
// done_o is 1 in the last cycle; result_o is valid then and stays until adv_i.
//
// MD_WIDTH is 32 in the core; the unit-level checks also use 8 and 16.

module rvp_muldiv #(
  parameter int unsigned MD_WIDTH = 32,
  parameter int unsigned MUL_STEP = 8
) (
  input  logic                clk_i,
  input  logic                rst_ni,
  input  logic                valid_i,   // a mul/div instruction is in EX
  input  logic [2:0]          op_i,      // its funct3; does not change while it is in EX
  input  logic [MD_WIDTH-1:0] a_i,       // rs1; read in the first cycle only
  input  logic [MD_WIDTH-1:0] b_i,       // rs2; the same
  input  logic                adv_i,     // the instruction leaves EX at the end of this cycle
  input  logic                flush_i,   // commit flush: drop the operation
  output logic                done_o,
  output logic [MD_WIDTH-1:0] result_o
);

  if (MD_WIDTH != 8 && MD_WIDTH != 16 && MD_WIDTH != 32) begin : g_bad_width
    $error("rvp_muldiv: MD_WIDTH must be 8, 16 or 32");
  end
  if ((MUL_STEP != 1 && MUL_STEP != 2 && MUL_STEP != 4 && MUL_STEP != 8 && MUL_STEP != 16 &&
       MUL_STEP != 32) || MUL_STEP > MD_WIDTH) begin : g_bad_step
    $error("rvp_muldiv: MUL_STEP must be a power of two and not above MD_WIDTH");
  end

  localparam int unsigned CntW = $clog2(MD_WIDTH);
  localparam int unsigned SumW = MD_WIDTH + MUL_STEP + 1;

  // --- Operation (funct3) ---------------------------------------------------------------------
  logic is_div, div_signed, want_rem, a_signed, b_signed, want_low;

  assign is_div     = op_i[2];
  assign div_signed = !op_i[0];                             // DIV, REM
  assign want_rem   = op_i[1];                              // REM, REMU
  assign want_low   = (op_i[1:0] == 2'b00);                 // MUL
  assign a_signed   = (op_i[1:0] != 2'b11);                 // all but MULHU; no matter for MUL
  assign b_signed   = (op_i[1:0] == 2'b01);                 // MULH

  // --- State ----------------------------------------------------------------------------------
  typedef enum logic [2:0] {
    ST_IDLE = 3'd0,
    ST_MUL  = 3'd1,
    ST_PREP = 3'd2,
    ST_DIV  = 3'd3,
    ST_SIGN = 3'd4
  } state_e;

  state_e              state_q, state_d;
  logic [CntW-1:0]     cnt_q, cnt_d;       // iterations left after this one
  logic [MD_WIDTH:0]   hi_q, hi_d;         // high part of the product (signed), or remainder
  logic [MD_WIDTH-1:0] lo_q, lo_d;         // multiplier and low product, or dividend and quotient
  logic [MD_WIDTH:0]   opb_q, opb_d;       // multiplicand (signed), or divisor
  logic                neg_quo_q, neg_quo_d, neg_rem_q, neg_rem_d;

  // --- Multiply: one iteration ----------------------------------------------------------------
  // hi + multiplicand * digit, then the whole register moves right by MUL_STEP. The digit is
  // unsigned, except the last one of a signed multiplier. The sum fits in SumW bits: |hi| never
  // exceeds the largest |multiplicand|, and so again after the shift.
  logic                              last;
  logic signed [SumW-1:0]            mul_cand, mul_digit, mul_hi, mul_sum;
  logic [SumW+MD_WIDTH-1:0]          mul_all;
  logic [MD_WIDTH:0]                 mul_next_hi;
  logic [MD_WIDTH-1:0]               mul_next_lo;

  assign last        = (cnt_q == '0);
  assign mul_cand    = {{MUL_STEP{opb_q[MD_WIDTH]}}, opb_q};
  assign mul_hi      = {{MUL_STEP{hi_q[MD_WIDTH]}}, hi_q};
  assign mul_digit   = {{(MD_WIDTH+1){last && b_signed && lo_q[MUL_STEP-1]}}, lo_q[MUL_STEP-1:0]};
  assign mul_sum     = mul_hi + mul_cand * mul_digit;
  assign mul_all     = {mul_sum, lo_q};
  assign mul_next_hi = mul_all[MD_WIDTH+MUL_STEP +: MD_WIDTH+1];
  assign mul_next_lo = mul_all[MUL_STEP +: MD_WIDTH];

  // The bits shifted out are multiplier digits that have been used.
  logic unused_mul;
  assign unused_mul = ^mul_all[MUL_STEP-1:0];

  // --- Divide: one iteration ------------------------------------------------------------------
  // The remainder takes in the next dividend bit; if the divisor fits, it is subtracted and the
  // quotient bit is 1. The remainder is never larger than the dividend bits taken in so far, and
  // before the last iteration these are MD_WIDTH-1 bits, so the shift loses nothing.
  logic [MD_WIDTH-1:0] div_rem;
  logic [MD_WIDTH:0]   div_sub;
  logic                div_fits;

  assign div_rem  = {hi_q[MD_WIDTH-2:0], lo_q[MD_WIDTH-1]};
  assign div_sub  = {1'b0, div_rem} - {1'b0, opb_q[MD_WIDTH-1:0]};
  assign div_fits = !div_sub[MD_WIDTH];

  // --- Divide: signs --------------------------------------------------------------------------
  logic                neg_a, neg_b, neg_res;
  logic [MD_WIDTH-1:0] div_mag, div_res;

  assign neg_a   = div_signed && lo_q[MD_WIDTH-1];          // in the preparation cycle
  assign neg_b   = div_signed && opb_q[MD_WIDTH-1];
  assign div_mag = want_rem ? hi_q[MD_WIDTH-1:0] : lo_q;
  assign neg_res = want_rem ? neg_rem_q : neg_quo_q;
  assign div_res = neg_res ? -div_mag : div_mag;

  // --- Control --------------------------------------------------------------------------------
  always_comb begin
    state_d   = state_q;
    cnt_d     = cnt_q;
    hi_d      = hi_q;
    lo_d      = lo_q;
    opb_d     = opb_q;
    neg_quo_d = neg_quo_q;
    neg_rem_d = neg_rem_q;
    done_o    = 1'b0;

    case (state_q)
      ST_IDLE: begin
        if (valid_i) begin
          hi_d = '0;
          if (is_div) begin
            state_d = ST_PREP;
            lo_d    = a_i;
            opb_d   = {1'b0, b_i};
          end else begin
            state_d = ST_MUL;
            lo_d    = b_i;
            opb_d   = {a_signed && a_i[MD_WIDTH-1], a_i};
            cnt_d   = CntW'(MD_WIDTH / MUL_STEP - 1);
          end
        end
      end

      ST_MUL: begin
        done_o = last;
        if (!last) begin
          hi_d  = mul_next_hi;
          lo_d  = mul_next_lo;
          cnt_d = cnt_q - 1'b1;
        end else if (adv_i) begin
          state_d = ST_IDLE;
        end
      end

      ST_PREP: begin
        // The quotient is negative when the signs differ, except for a divisor of 0. The
        // remainder has the sign of the dividend. Section 3.1's results for division by zero
        // and for overflow follow from these two rules.
        state_d   = ST_DIV;
        cnt_d     = CntW'(MD_WIDTH - 1);
        neg_quo_d = (neg_a != neg_b) && (opb_q[MD_WIDTH-1:0] != '0);
        neg_rem_d = neg_a;
        if (neg_a) lo_d = -lo_q;
        if (neg_b) opb_d[MD_WIDTH-1:0] = -opb_q[MD_WIDTH-1:0];
      end

      ST_DIV: begin
        hi_d = {1'b0, div_fits ? div_sub[MD_WIDTH-1:0] : div_rem[MD_WIDTH-1:0]};
        lo_d = {lo_q[MD_WIDTH-2:0], div_fits};
        if (last) begin
          state_d = ST_SIGN;
        end else begin
          cnt_d = cnt_q - 1'b1;
        end
      end

      ST_SIGN: begin
        done_o = 1'b1;
        if (adv_i) state_d = ST_IDLE;
      end

      default: state_d = ST_IDLE;
    endcase

    if (flush_i) state_d = ST_IDLE;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q   <= ST_IDLE;
      cnt_q     <= '0;
      hi_q      <= '0;
      lo_q      <= '0;
      opb_q     <= '0;
      neg_quo_q <= 1'b0;
      neg_rem_q <= 1'b0;
    end else begin
      state_q   <= state_d;
      cnt_q     <= cnt_d;
      hi_q      <= hi_d;
      lo_q      <= lo_d;
      opb_q     <= opb_d;
      neg_quo_q <= neg_quo_d;
      neg_rem_q <= neg_rem_d;
    end
  end

  // --- Result ---------------------------------------------------------------------------------
  logic [MD_WIDTH-1:0] result;

  always_comb begin
    if (is_div) begin
      result = div_res;
    end else if (want_low) begin
      result = mul_next_lo;
    end else begin
      result = mul_next_hi[MD_WIDTH-1:0];
    end
  end

`ifdef RISCV_FORMAL_ALTOPS
  // Substitute functions of riscv-formal's M checks, with the unit's own timing. The operands
  // are kept from the first cycle, as the real unit does, so that the checks see whether it
  // takes the right ones.
  logic [31:0] alt_a_q, alt_b_q, alt_mask;
  logic        unused_result;

  if (MD_WIDTH != 32) begin : g_bad_altops
    $error("rvp_muldiv: RISCV_FORMAL_ALTOPS needs MD_WIDTH = 32");
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      alt_a_q <= '0;
      alt_b_q <= '0;
    end else if (state_q == ST_IDLE && valid_i) begin
      alt_a_q <= a_i;
      alt_b_q <= b_i;
    end
  end

  always_comb begin
    case (op_i)
      3'b000:  alt_mask = 32'h5876063e;
      3'b001:  alt_mask = 32'hf6583fb7;
      3'b010:  alt_mask = 32'hecfbe137;
      3'b011:  alt_mask = 32'h949ce5e8;
      3'b100:  alt_mask = 32'h7f8529ec;
      3'b101:  alt_mask = 32'h10e8fd70;
      3'b110:  alt_mask = 32'h8da68fa5;
      default: alt_mask = 32'h3138d0e1;
    endcase
  end

  assign unused_result = ^result;
  assign result_o = ((is_div || (op_i[1:0] == 2'b10)) ? alt_a_q - alt_b_q : alt_a_q + alt_b_q)
                    ^ alt_mask;
`else
  assign result_o = result;
`endif

`ifdef RVP_ASSERT
  always @(posedge clk_i) begin
    if (rst_ni) begin
      // The instruction stays in EX while the unit works on it, and leaves when it is done.
      a_md_owner:   assert ((state_q == ST_IDLE) || valid_i);
      a_md_adv:     assert (!(valid_i && adv_i && !done_o));
      a_md_state:   assert (state_q <= ST_SIGN);
      a_md_op:      assert ((state_q == ST_IDLE) || ((state_q == ST_MUL) == !is_div));
    end
  end
`endif

endmodule
