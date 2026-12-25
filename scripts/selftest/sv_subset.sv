// Tool self-test, not part of the core.
//
// Exercises every SystemVerilog construct the coding rules in docs/spec.md section 7 allow,
// in a design that has nothing to do with a processor. scripts/selftest/run.sh pushes this
// one file through Verilator (lint and simulation), Icarus Verilog, the Yosys Verilog front
// end (synthesis) and SBY (a k-induction proof). If one tool rejects a construct here, the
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
  output logic [st_pkg::W-1:0] rdata_o
);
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

`ifdef FORMAL
  // Properties for the SBY run. Reset is asserted in the first step only.
  logic f_past_valid;
  initial f_past_valid = 1'b0;
  always @(posedge clk_i) f_past_valid <= 1'b1;
  always @(*) if (!f_past_valid) assume (!rst_ni);

  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_state_legal: assert (state_q != 2'd3);
      a_cnt_bound:   assert (cnt_q <= CW'(STEPS));
      a_valid_run:   assert ((state_q == st_pkg::ST_IDLE) || item_q.valid);
      a_cnt_idle:    assert ((state_q != st_pkg::ST_DONE) || (cnt_q == CW'(STEPS)));
    end
  end
`endif

endmodule
