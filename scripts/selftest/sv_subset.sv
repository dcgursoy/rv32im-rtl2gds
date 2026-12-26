// Tool self-test, not part of the core.
//
// Exercises every SystemVerilog construct the coding rules in docs/spec.md section 7 allow,
// in a design that has nothing to do with a processor. scripts/selftest/run.sh pushes this
// one file through Verilator (lint and simulation), Icarus Verilog, the Yosys Verilog front
// end (synthesis, two builds) and SBY (a k-induction proof, a cover run and a seeded fault). If one tool rejects a construct here, the
// construct comes off the allowed list before any core RTL is written.

package st_pkg;

  parameter int unsigned W = 8;

  typedef enum logic [1:0] {
    ST_IDLE = 2'd0,
    ST_RUN  = 2'd1,
    ST_DONE = 2'd2
  } state_e;

  typedef struct packed {
    logic         valid;
    state_e       st;
    logic [W-1:0] data;
  } item_t;

  // The result is assigned to the function name. A "return" statement is rejected by the
  // Yosys Verilog front end (0.72), although Verilator and Icarus accept it.
  function automatic logic [W-1:0] rotl1(input logic [W-1:0] x);
    rotl1 = {x[W-2:0], x[W-1]};
  endfunction

endpackage

// A small register file with the two reset styles the spec uses, selected by a parameter.
module st_regs #(
  parameter int unsigned N        = 4,
  parameter bit          HAS_RST  = 1'b0
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  logic                 we_i,
  input  logic [$clog2(N)-1:0] waddr_i,
  input  logic [st_pkg::W-1:0] wdata_i,
  input  logic [$clog2(N)-1:0] raddr_i,
  output logic [st_pkg::W-1:0] rdata_o
);
  logic [st_pkg::W-1:0] mem_q [N];

  if (HAS_RST) begin : g_rst
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        for (int i = 0; i < N; i++) mem_q[i] <= '0;
      end else if (we_i) begin
        mem_q[waddr_i] <= wdata_i;
      end
    end
  end else begin : g_norst
    always_ff @(posedge clk_i) begin
      if (we_i) mem_q[waddr_i] <= wdata_i;
    end
  end

  // write-through read
  assign rdata_o = (we_i && (waddr_i == raddr_i)) ? wdata_i : mem_q[raddr_i];

  // rst_ni is unused when HAS_RST is 0; that is intended.
  logic unused_rst;
  assign unused_rst = rst_ni;
endmodule

// Decode and arithmetic forms the core uses: a casez decode with don't-care bits and a signed
// 33 x 9 bit multiplication (the shape of one step of the multi-cycle multiplier).
module st_ops (
  input  logic [6:0]         op_i,
  input  logic signed [32:0] a_i,
  input  logic signed [8:0]  b_i,
  output logic [1:0]         cls_o,
  output logic signed [41:0] prod_o
);
  always_comb begin
    casez (op_i)
      7'b0?10011: cls_o = 2'd1;
      7'b110?111: cls_o = 2'd2;
      7'b1100011: cls_o = 2'd3;
      default:    cls_o = 2'd0;
    endcase
  end

  assign prod_o = a_i * b_i;
endmodule

module st_top #(
  parameter int unsigned STEPS   = 3,
  parameter bit          ROTATE  = 1'b1
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  logic                 start_i,
  input  logic [st_pkg::W-1:0] data_i,
  output st_pkg::item_t        item_o,
  output logic                 done_o,
  output logic [st_pkg::W-1:0] rdata_o,
  output logic [1:0]           cls_o,
  output logic signed [41:0]   prod_o
);
  // Elaboration-time parameter check: an illegal value stops every tool with an error.
  if (STEPS < 1 || STEPS > 15) begin : g_bad_steps
    $error("st_top: STEPS must be 1 to 15");
  end

  // Package items are named with their scope. The Yosys Verilog front end (0.72) rejects
  // "import" in every position, so wildcard imports are not used anywhere in the RTL.
  localparam int unsigned CW = $clog2(STEPS + 1);

  st_pkg::state_e        state_q, state_d;
  st_pkg::item_t         item_q, item_d;
  logic [CW-1:0] cnt_q, cnt_d;
  logic          last_step;

  assign last_step = (cnt_q == CW'(STEPS - 1));

  always_comb begin
    state_d = state_q;
    item_d  = item_q;
    cnt_d   = cnt_q;
    // Plain case with a default arm: "unique" and "priority" are not used, because the
    // Yosys front end turns them into attributes that can make synthesis differ from simulation.
    case (state_q)
      st_pkg::ST_IDLE: begin
        if (start_i) begin
          state_d      = st_pkg::ST_RUN;
          item_d.valid = 1'b1;
          item_d.st    = st_pkg::ST_RUN;
          item_d.data  = data_i;
          cnt_d        = '0;
        end
      end
      st_pkg::ST_RUN: begin
        item_d.data = ROTATE ? st_pkg::rotl1(item_q.data) : item_q.data;
        cnt_d       = cnt_q + 1'b1;
        if (last_step) begin
          state_d   = st_pkg::ST_DONE;
          item_d.st = st_pkg::ST_DONE;
        end
      end
      st_pkg::ST_DONE: begin
        state_d      = st_pkg::ST_IDLE;
        item_d.valid = 1'b0;
        item_d.st    = st_pkg::ST_IDLE;
      end
      default: begin
        state_d = st_pkg::ST_IDLE;
      end
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= st_pkg::ST_IDLE;
      item_q  <= '0;
      cnt_q   <= '0;
    end else begin
      state_q <= state_d;
      item_q  <= item_d;
      cnt_q   <= cnt_d;
    end
  end

  assign item_o = item_q;
  assign done_o = (state_q == st_pkg::ST_DONE);

  // The result of each run is stored in a register file without reset and read back.
  st_regs #(
    .N      (4),
    .HAS_RST(1'b0)
  ) u_regs (
    .clk_i,
    .rst_ni,
    .we_i   (done_o),
    .waddr_i(item_q.data[1:0]),
    .wdata_i(item_q.data),
    .raddr_i(data_i[1:0]),
    .rdata_o
  );

  st_ops u_ops (
    .op_i  (data_i[6:0]),
    .a_i   ({item_q.data[st_pkg::W-1], item_q.data, 24'h5A5A5A}),
    .b_i   ({data_i[st_pkg::W-1], data_i}),
    .cls_o,
    .prod_o
  );

`ifdef RVP_ASSERT
  // Assertions and cover points, shared by simulation and formal: immediate statements in a
  // block clocked by clk_i and enabled by rst_ni. Three other forms were measured and are
  // not used:
  //   - the same statements in the else branch of a block with the flops' asynchronous
  //     reset: SBY 0.72 stops ("$check cell with TRG_WIDTH > 1 is not supported");
  //   - "assert (...) else $error(...)": rejected by the Yosys front end;
  //   - "assert property (...)": rejected by Icarus Verilog 13.0 and by the Yosys front end.
  // Reading rst_ni here makes Verilator report SYNCASYNCNET, so the lint run that defines
  // RVP_ASSERT switches that one warning off; the run without RVP_ASSERT keeps it.
  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_state_legal:  assert (state_q != 2'd3);
      a_valid_run:    assert ((state_q == st_pkg::ST_IDLE) || item_q.valid);
      a_idle_invalid: assert ((state_q != st_pkg::ST_IDLE) || !item_q.valid);
`ifdef ST_SEED_FAULT
      // Deliberately false. The self-test builds this variant to show that a failing
      // assertion is reported by both simulators and by SBY.
      a_cnt_idle:     assert ((state_q != st_pkg::ST_DONE) || (cnt_q != CW'(STEPS)));
`else
      a_cnt_idle:     assert ((state_q != st_pkg::ST_DONE) || (cnt_q == CW'(STEPS)));
`endif
      c_done:         cover (state_q == st_pkg::ST_DONE);
    end
  end
`endif

`ifdef FORMAL
  // Environment for the SBY runs: reset is asserted in the first step.
  logic f_past_valid;
  initial f_past_valid = 1'b0;
  always @(posedge clk_i) f_past_valid <= 1'b1;
  always @(*) if (!f_past_valid) assume (!rst_ni);
`endif

endmodule
