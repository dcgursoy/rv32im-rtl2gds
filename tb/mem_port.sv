// mem_port: timing model of one slave port of the testbench memory.
//
// It accepts requests, keeps them in order, and answers them after a delay. The memory itself
// is in tb_top: at the edge at which a request is transferred, tb_top reads or writes the
// array and hands the response (data and error) to this module, which holds it until it is due.
// Every output comes from a register (rule P9 and the timing note of section 4.2).
//
//   mode 0  zero wait: ready always 1, response in the next cycle
//   mode 1  random: ready and response delay drawn for every access; new requests are accepted
//           while earlier responses are pending
//   mode 2  slow: ready after RDY_DLY cycles, response RSP_DLY cycles after the transfer
//   mode 3  as mode 2, with the delays given by the test (cfg_rdy_i, cfg_rsp_i)
//
// The timing comes from a generator of its own, seeded with seed_i, so a run has the same
// cycle behaviour under every simulator and its pin trace can be compared across them.
//
// While rsp_valid_o is 0 the response data and error are garbage, and with an error the data
// is garbage (rule P7): random under Verilator, unknown under Icarus. With defined_i the garbage is a
// number derived from the generator, the same under every simulator and for every device under test.

module mem_port #(
  parameter int DEPTH = 8
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [31:0] seed_i,          // not 0
  input  int          mode_i,
  input  int          cfg_rdy_i,
  input  int          cfg_rsp_i,
  input  logic        defined_i,
  input  logic        req_valid_i,
  output logic        req_ready_o,
  input  logic [31:0] acc_rdata_i,     // response for the request transferred at this edge
  input  logic        acc_err_i,
  output logic        rsp_valid_o,
  output logic [31:0] rsp_rdata_o,
  output logic        rsp_err_o
);

  // Pending responses, oldest at rd_ptr.
  logic [31:0] q_data [0:DEPTH-1];
  logic        q_err  [0:DEPTH-1];
  int          q_due  [0:DEPTH-1];     // earliest cycle number for the response
  int          rd_ptr, wr_ptr, count;
  int          cycle;
  int          wait_cnt;               // cycles until ready rises, modes 2 and 3

  // One random word per cycle (xorshift32). Ready and the response delay use separate bits.
  logic [31:0] rnd;

  function automatic logic [31:0] garbage();
`ifdef __ICARUS__
    garbage = defined_i ? rnd * 32'h9E37_79B1 : 32'hxxxx_xxxx;
`else
    garbage = defined_i ? rnd * 32'h9E37_79B1 : $urandom;
`endif
  endfunction

  function automatic logic [31:0] next_rnd(input logic [31:0] x);
    logic [31:0] t;
    t = x ^ (x << 13);
    t = t ^ (t >> 17);
    next_rnd = t ^ (t << 5);
  endfunction

  function automatic int rsp_delay(input logic [31:0] r);
    case (mode_i)
      0: rsp_delay = 1;
      1: rsp_delay = r[8] ? 1 : 1 + (int'(r[18:16]) % 6);
      2: rsp_delay = 20;
      default: rsp_delay = (cfg_rsp_i < 1) ? 1 : cfg_rsp_i;
    endcase
  endfunction

  function automatic int rdy_delay();
    case (mode_i)
      2: rdy_delay = 10;
      3: rdy_delay = cfg_rdy_i;
      default: rdy_delay = 0;
    endcase
  endfunction

  // Scratch of the clocked block below, used only inside it.
  int   n, due;
  logic answer;

  logic transfer;
  assign transfer = req_valid_i && req_ready_o;

  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_ptr      <= 0;
      wr_ptr      <= 0;
      count       <= 0;
      cycle       <= 0;
      rnd         <= seed_i;
      wait_cnt    <= 0;
      req_ready_o <= 1'b0;
      rsp_valid_o <= 1'b0;
      rsp_rdata_o <= '0;
      rsp_err_o   <= 1'b0;
    end else begin
      n      = count;
      answer = 1'b0;
      cycle <= cycle + 1;
      rnd   <= next_rnd(rnd);

      // Queue the response of a request transferred at this edge. `cycle` numbers the cycle
      // that ends now; delay 1 means the response is presented in the next one.
      due = cycle + rsp_delay(rnd);
      if (transfer) begin
        q_data[wr_ptr] <= acc_rdata_i;
        q_err[wr_ptr]  <= acc_err_i;
        q_due[wr_ptr]  <= due;
        wr_ptr         <= (wr_ptr + 1) % DEPTH;
        n = n + 1;
      end

      // Present the oldest response in the next cycle if it is due then.
      rsp_valid_o <= 1'b0;
      rsp_rdata_o <= garbage();
`ifdef __ICARUS__
      rsp_err_o   <= defined_i ? rnd[21] : 1'bx;
`else
      rsp_err_o   <= defined_i ? rnd[21] : 1'($urandom);
`endif
      if (count > 0) begin
        if (q_due[rd_ptr] <= cycle + 1) begin
          answer = 1'b1;
          rsp_err_o   <= q_err[rd_ptr];
          rsp_rdata_o <= q_err[rd_ptr] ? garbage() : q_data[rd_ptr];
        end
      end else if (transfer && (due <= cycle + 1)) begin
        answer = 1'b1;
        rsp_err_o   <= acc_err_i;
        rsp_rdata_o <= acc_err_i ? garbage() : acc_rdata_i;
      end
      if (answer) begin
        rsp_valid_o <= 1'b1;
        rd_ptr      <= (rd_ptr + 1) % DEPTH;
        n = n - 1;
      end
      count <= n;

      // Ready for the next cycle. In the random mode ready may fall again before a transfer
      // (rule P3 allows it). Never accept more than the queue can hold.
      case (mode_i)
        0: req_ready_o <= 1'b1;
        1: req_ready_o <= (n < DEPTH - 1) && (rnd[25:24] != 2'b00);
        default: begin
          if (transfer || !req_valid_i) begin
            wait_cnt    <= rdy_delay();
            req_ready_o <= (rdy_delay() == 0) && (n < DEPTH - 1);
          end else if (wait_cnt <= 1) begin
            req_ready_o <= (n < DEPTH - 1);
          end else begin
            wait_cnt    <= wait_cnt - 1;
            req_ready_o <= 1'b0;
          end
        end
      endcase
    end
  end

endmodule
