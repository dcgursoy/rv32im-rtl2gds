// irq_latency: checks every interrupt against the latency table of docs/spec.md section 3.4.
//
// Bound into rvp_core by tb/hazard_bind.sv, which only Verilator reads. The table holds for
// memories without wait states, so the testbench looks at `bad` only in those runs.
//
// Let c be the first cycle in which a request is visible. The handler's fetch request is made in
// the cycle the interrupt carrier commits, so that cycle has to be c + L. L follows from what
// the stages hold in cycle c. While a multiply or divide occupies EX, or decode is empty and
// nothing else applies, the question is asked again in the next cycle, which is what the table
// means by "adds its remaining cycles" and "after the cycle an instruction arrives".

module irq_latency (
  input logic            clk_i,
  input logic            rst_ni,
  input logic            irq_req,
  input logic            id_valid,
  input logic            load_use,      // the instruction in decode needs the load in EX
  input logic            redirect,      // EX redirects: a taken transfer, or a prediction that is undone
  input logic            ex_valid,
  input rvp_pkg::class_e ex_cls,
  input logic            ex_md_wait,    // multiply or divide that is not done
  input logic            mem_valid,
  input rvp_pkg::class_e mem_cls,
  input logic            wb_valid,
  input rvp_pkg::class_e wb_cls
);
  typedef enum logic [1:0] {IDLE, ASK, COMMIT} state_e;
  state_e      state_q;
  int          now, due_q, checked, bad;
  logic [10:0] seen;

  function automatic logic refetch(input rvp_pkg::class_e c);     // flushes, leaves MIE alone
    refetch = (c == rvp_pkg::CLS_MRET) || (c == rvp_pkg::CLS_FENCEI);
  endfunction

  // The row of the table for this cycle; 0 if it cannot be decided yet.
  int row, bit_no;
  always_comb begin
    row = 0; bit_no = 0;
    if (wb_valid && refetch(wb_cls))        begin row = 5; bit_no = 6; end
    else if (mem_valid && refetch(mem_cls)) begin row = 6; bit_no = 7; end
    else if (ex_valid && refetch(ex_cls))   begin row = 7; bit_no = 8; end
    else if (ex_md_wait)                    begin row = 0; bit_no = 10; end
    // A CSR instruction redirects only if IF had taken it for a jump. Its hold is longer than the way to the target.
    else if (redirect && (ex_cls == rvp_pkg::CLS_CSR)) begin row = 6; bit_no = 4; end
    else if (redirect)                      begin row = 5; bit_no = 5; end
    else if (!id_valid)                     begin row = 0; bit_no = 9; end
    else if (wb_valid && (wb_cls == rvp_pkg::CLS_CSR))   begin row = 4; bit_no = 2; end
    else if (mem_valid && (mem_cls == rvp_pkg::CLS_CSR)) begin row = 5; bit_no = 3; end
    else if (ex_valid && (ex_cls == rvp_pkg::CLS_CSR))   begin row = 6; bit_no = 4; end
    else if (load_use)                      begin row = 4; bit_no = 1; end
    else                                    begin row = 3; bit_no = 0; end
  end

  logic taken, trap;
  assign taken = wb_valid && (wb_cls == rvp_pkg::CLS_IRQ);
  assign trap  = wb_valid && (wb_cls == rvp_pkg::CLS_EXC);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= IDLE;
      now     <= 0;
      due_q   <= 0;
      checked <= 0;
      bad     <= 0;
      seen    <= '0;
    end else begin
      now <= now + 1;
      if (state_q == COMMIT) begin
        // The request may be withdrawn until the carrier leaves decode, three cycles before it
        // is due. An exception ahead of the carrier discards it and ends the request.
        if (taken) begin
          state_q <= IDLE;
          checked <= checked + 1;
          if (now != due_q) begin
            bad <= bad + 1;
            $display("irq_latency: interrupt committed in cycle %0d, due in cycle %0d", now, due_q);
          end
        end else if (trap || (!irq_req && (now <= due_q - 3))) begin
          state_q <= IDLE;
        end else if (now >= due_q) begin
          state_q <= IDLE;
          bad     <= bad + 1;
          $display("irq_latency: no interrupt in cycle %0d, in which it was due", now);
        end
      end else if (!irq_req || trap || taken) begin
        state_q <= IDLE;
        if (taken) begin
          bad <= bad + 1;
          $display("irq_latency: interrupt in cycle %0d without a request that explains it", now);
        end
      end else begin
        seen[bit_no] <= 1'b1;
        state_q      <= (row != 0) ? COMMIT : ASK;
        due_q        <= now + row;
      end
    end
  end
endmodule
