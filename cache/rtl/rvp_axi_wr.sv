// rvp_axi_wr: the write unit of the data cache (docs/cache.md sections 5 and 7).
//
// Holds one line, or one uncached store, from start_i until the write response. The words of a line
// come one by one, in any order; address and data go out when all of them are there. While busy_o is
// 1, line_o is the line whose words are not yet known to be in memory.

module rvp_axi_wr #(
  parameter int unsigned LINE_WORDS = 8
) (
  input  logic                              clk_i,
  input  logic                              rst_ni,

  // from the data cache; start_i only while busy_o is 0
  input  logic                              start_i,
  input  logic                              line_i,     // 1: a line, whose words follow; 0: one store, with its data
  input  logic [31:0]                       addr_i,     // of a line: the start of it
  input  logic [2:0]                        size_i,
  input  logic [3:0]                        strb_i,
  input  logic [31:0]                       data_i,
  input  logic                              word_valid_i,
  input  logic [$clog2(LINE_WORDS)-1:0]     word_idx_i,
  input  logic [31:0]                       word_data_i,
  output logic                              busy_o,
  output logic [31:2+$clog2(LINE_WORDS)]    line_o,
  output logic                              done_o,     // the last cycle in which busy_o is 1
  output logic                              err_o,      // with done_o: the write failed
  output logic                              line_err_o, // a line could not be written; stays 1 until reset

  // AXI4
  output logic                              awvalid_o,
  input  logic                              awready_i,
  output logic                              awid_o,
  output logic [31:0]                       awaddr_o,
  output logic [7:0]                        awlen_o,
  output logic [2:0]                        awsize_o,
  output logic [1:0]                        awburst_o,
  output logic [3:0]                        awcache_o,
  output logic [2:0]                        awprot_o,
  output logic                              wvalid_o,
  input  logic                              wready_i,
  output logic [31:0]                       wdata_o,
  output logic [3:0]                        wstrb_o,
  output logic                              wlast_o,
  input  logic                              bvalid_i,
  output logic                              bready_o,
  input  logic                              bid_i,      // one write at a time: always this one's
  input  logic [1:0]                        bresp_i
);

  localparam int unsigned OFF_W = $clog2(LINE_WORDS);

  logic                  up_q, busy_q, line_q, aw_q, w_q, b_q, err_q, line_err_q;
  logic [31:0]           addr_q;
  logic [2:0]            size_q;
  logic [3:0]            strb_q;
  logic [OFF_W:0]        loaded_q;                     // words that have come
  logic [OFF_W-1:0]      beat_q;
  logic [31:0]           buf_q [0:LINE_WORDS-1];

  logic last;
  assign last = !line_q || (beat_q == OFF_W'(LINE_WORDS - 1));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      up_q     <= 1'b0;
      busy_q   <= 1'b0;
      line_q   <= 1'b0;
      aw_q     <= 1'b0;
      w_q      <= 1'b0;
      b_q      <= 1'b0;
      err_q    <= 1'b0;
      line_err_q <= 1'b0;
      addr_q   <= '0;
      size_q   <= '0;
      strb_q   <= '0;
      loaded_q <= '0;
      beat_q   <= '0;
      for (int unsigned i = 0; i < LINE_WORDS; i++) buf_q[i] <= '0;
    end else begin
      up_q  <= 1'b1;
      b_q   <= busy_q && bvalid_i;
      err_q <= bresp_i[1];                             // SLVERR or DECERR
      if (b_q) busy_q <= 1'b0;
      if (b_q && err_q && line_q) line_err_q <= 1'b1;

      if (start_i) begin
        busy_q   <= 1'b1;
        line_q   <= line_i;
        addr_q   <= addr_i;
        size_q   <= size_i;
        strb_q   <= strb_i;
        loaded_q <= '0;
        beat_q   <= '0;
        aw_q     <= !line_i;
        w_q      <= !line_i;
        if (!line_i) buf_q[0] <= data_i;
      end
      if (word_valid_i) begin
        buf_q[word_idx_i] <= word_data_i;
        loaded_q          <= loaded_q + (OFF_W+1)'(1);
        if (loaded_q == (OFF_W+1)'(LINE_WORDS - 1)) begin
          aw_q <= 1'b1;
          w_q  <= 1'b1;
        end
      end
      if (aw_q && awready_i) aw_q <= 1'b0;
      if (w_q && wready_i) begin
        beat_q <= beat_q + OFF_W'(1);
        if (last) w_q <= 1'b0;
      end
    end
  end

  assign busy_o    = busy_q;
  assign line_o    = addr_q[31:2+OFF_W];
  assign done_o    = b_q;
  assign err_o     = err_q;
  assign line_err_o = line_err_q;

  assign awvalid_o = aw_q;
  assign awid_o    = 1'b1;
  assign awaddr_o  = addr_q;
  assign awlen_o   = line_q ? 8'(LINE_WORDS - 1) : 8'd0;
  assign awsize_o  = size_q;
  assign awburst_o = 2'b01;                            // INCR
  assign awcache_o = line_q ? 4'b1111 : 4'b0000;       // write-back, device non-bufferable
  assign awprot_o  = 3'b001;                           // data, secure, privileged
  assign wvalid_o  = w_q;
  assign wdata_o   = buf_q[beat_q];
  assign wstrb_o   = strb_q;
  assign wlast_o   = last;
  assign bready_o  = up_q;

  logic unused;
  assign unused = ^{bid_i, bresp_i[0]};

`ifdef RVP_ASSERT
  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_start_idle: assert (!start_i || !busy_q);
      a_bid:        assert (!bvalid_i || (busy_q && bid_i));
      a_word_busy:  assert (!word_valid_i || (busy_q && line_q && !aw_q && !w_q && (loaded_q < (OFF_W+1)'(LINE_WORDS))));
    end
  end
`endif

endmodule
