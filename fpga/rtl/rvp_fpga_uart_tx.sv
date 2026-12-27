// rvp_fpga_uart_tx: serial transmitter, 8 data bits, no parity, one stop bit (fpga/README.md).
//
// A byte is taken when valid_i is 1 and busy_o is 0. One that arrives while busy_o is 1 is lost, so
// software looks at the busy bit first.

module rvp_fpga_uart_tx #(
  parameter int unsigned CLKS_PER_BIT = 651
) (
  input  logic       clk_i,
  input  logic       rst_ni,
  input  logic       valid_i,
  input  logic [7:0] data_i,
  output logic       busy_o,
  output logic       tx_o
);

  localparam int unsigned DW = $clog2(CLKS_PER_BIT);

  logic [9:0]    shift_q;       // stop bit, data, start bit; the line is bit 0
  logic [3:0]    bits_q;        // bits still to be sent, the one on the line included
  logic [DW-1:0] div_q;

  assign busy_o = (bits_q != 4'd0);
  assign tx_o   = shift_q[0];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shift_q <= '1;
      bits_q  <= '0;
      div_q   <= '0;
    end else if (!busy_o) begin
      if (valid_i) begin
        shift_q <= {1'b1, data_i, 1'b0};
        bits_q  <= 4'd10;
        div_q   <= '0;
      end
    end else if (div_q == DW'(CLKS_PER_BIT - 1)) begin
      shift_q <= {1'b1, shift_q[9:1]};
      bits_q  <= bits_q - 4'd1;
      div_q   <= '0;
    end else begin
      div_q   <= div_q + 1'b1;
    end
  end

endmodule
