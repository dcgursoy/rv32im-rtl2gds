// bus_checker: protocol checker for one memory interface (docs/spec.md section 4.2).
//
// An ordinary module on the interface pins, used in two places. In simulation every rule is
// an assertion: the core's rules on the design under test, the slave's rules on the
// testbench's own memory models. In the formal wrappers SLAVE_ASSUME = 1 turns the slave's
// rules into assumptions.
//
//   P2  a presented request stays, unchanged, until it is transferred        core
//   P4  one response per transferred request, none without a request         slave
//   P5  no response in the cycle its request is transferred                  slave
//       (both follow from counting: a response needs a request transferred in an earlier
//       cycle that has not been answered)
//   P8  no request while in reset                                            core
//       no response and no ready while in reset                              slave
//   max at most MAX_OUT requests outstanding (sections 4.3 and 4.4)          core
//
// P1 and P6 are definitions, P3 and P9 are structural, and P7 is checked by driving random or
// unknown values whenever the core has to ignore the response signals.

module bus_checker #(
  parameter int unsigned MAX_OUT      = 1,
  parameter int unsigned PAYLOAD_W    = 32,
  parameter bit          SLAVE_ASSUME = 1'b0
) (
  input logic                 clk_i,
  input logic                 rst_ni,
  input logic                 req_valid_i,
  input logic                 req_ready_i,
  input logic [PAYLOAD_W-1:0] req_payload_i,
  input logic                 rsp_valid_i,
  output logic [7:0]          outstanding_o
);

  logic                 held_q;        // a request was presented and not transferred
  logic [PAYLOAD_W-1:0] payload_q;
  logic [7:0]           out_q;         // transferred and not answered, before this cycle

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      held_q    <= 1'b0;
      payload_q <= '0;
      out_q     <= '0;
    end else begin
      held_q    <= req_valid_i && !req_ready_i;
      payload_q <= req_payload_i;
      out_q     <= out_q + {7'b0, req_valid_i && req_ready_i} - {7'b0, rsp_valid_i};
    end
  end

  assign outstanding_o = out_q;

  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_p2_valid:   assert (!held_q || req_valid_i);
      a_p2_payload: assert (!held_q || (req_payload_i == payload_q));
      // Counted after this cycle: a request may be transferred in the cycle the previous
      // response arrives. Written without a subtraction: 0 - 1 would break this rule of the core
      // because of a response without a request, which is a fault of the slave (a_p4_p5).
      a_max_out:    assert ((out_q + {7'b0, req_valid_i && req_ready_i}) <= (8'(MAX_OUT) + {7'b0, rsp_valid_i}));
    end else begin
      a_p8_reset:   assert (!req_valid_i);
    end
  end

  if (SLAVE_ASSUME) begin : g_assume
    always @(posedge clk_i) begin
      if (rst_ni) m_p4_p5: assume (!rsp_valid_i || (out_q != 8'd0));
    end
  end else begin : g_assert
    always @(posedge clk_i) begin
      // Without begin and end some simulators take the else for the one of the assertion.
      if (rst_ni) begin
        a_p4_p5:    assert (!rsp_valid_i || (out_q != 8'd0));
      end else begin
        a_p8_slave: assert (!rsp_valid_i && !req_ready_i);
      end
    end
  end

endmodule
