// once_checker: compares the bus with what the core asked for (docs/cache.md sections 1, 2 and 8).
//
//   An uncached access is on the bus exactly once, with its own address, size, byte lanes and data.
//   A cached one causes no single beat, and a line is read from the word that was asked for.
//
// axi_checker knows only the bus, so an access that is legal there but not the one of the core passes it.

module once_checker (
  input logic        clk_i, rst_ni,
  // the core's side: requests taken and responses
  input logic        i_take_i,
  input logic [31:0] i_addr_i,
  input logic        i_rsp_i,
  input logic        d_take_i, d_we_i,
  input logic [31:0] d_addr_i,
  input logic [3:0]  d_strb_i,
  input logic [31:0] d_wdata_i,
  input logic        d_rsp_i,
  // the bus: handshakes
  input logic        ar_take_i, arid_i,
  input logic [31:0] araddr_i,
  input logic [7:0]  arlen_i,
  input logic [2:0]  arsize_i,
  input logic        aw_take_i,
  input logic [31:0] awaddr_i,
  input logic [7:0]  awlen_i,
  input logic [2:0]  awsize_i,
  input logic        w_take_i, wlast_i,
  input logic [31:0] wdata_i,
  input logic [3:0]  wstrb_i
);

  logic [31:0] i_q [0:3];                  // fetches without an answer
  int          i_wr, i_rd, i_n;            // i_n: single reads for the oldest one
  logic        d_busy, d_we, w_first;
  logic [31:0] d_addr, d_wdata, mask;
  logic [3:0]  d_strb;
  int          n_ar, n_aw, n_w;

  function automatic logic [2:0] size_of(input logic [3:0] s);
    case (s)
      4'b1111:          size_of = 3'd2;
      4'b0011, 4'b1100: size_of = 3'd1;
      default:          size_of = 3'd0;
    endcase
  endfunction
  assign mask = {{8{d_strb[3]}}, {8{d_strb[2]}}, {8{d_strb[1]}}, {8{d_strb[0]}}};

  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      i_wr = 0; i_rd = 0; i_n = 0;
      d_busy = 1'b0; d_we = 1'b0; d_addr = '0; d_wdata = '0; d_strb = '0;
      n_ar = 0; n_aw = 0; n_w = 0;
      w_first = 1'b1;
    end else begin
      // The bus is behind the request and ahead of the response by at least a cycle each.
      if (ar_take_i && !arid_i) begin
        a_fetch_open: assert (i_rd != i_wr);
        a_fetch_addr: assert (araddr_i == i_q[i_rd % 4]);
        a_fetch_kind: assert ((arlen_i == 8'd0) == !araddr_i[31]);
        if (arlen_i == 8'd0) i_n++;
      end
      if (ar_take_i && arid_i) begin
        a_load_open:  assert (d_busy);
        a_load_addr:  assert (araddr_i == (d_addr[31] ? {d_addr[31:2], 2'b00} : d_addr));
        a_load_kind:  assert ((arlen_i == 8'd0) == !d_addr[31]);
        a_load_size:  assert (d_addr[31] || (!d_we && (arsize_i == size_of(d_strb))));
        if (arlen_i == 8'd0) n_ar++;
      end
      if (aw_take_i && (awlen_i == 8'd0)) begin
        a_store_open: assert (d_busy && d_we && !d_addr[31]);
        a_store_addr: assert ((awaddr_i == d_addr) && (awsize_i == size_of(d_strb)));
        n_aw++;
      end
      if (w_take_i) begin
        if (w_first && wlast_i) begin                          // a line has two beats or more
          a_store_data: assert (d_busy && d_we && (wstrb_i == d_strb) && (((wdata_i ^ d_wdata) & mask) == 32'd0));
          n_w++;
        end
        w_first = wlast_i;
      end
      if (i_rsp_i) begin
        a_fetch_once: assert (i_n == (i_q[i_rd % 4][31] ? 0 : 1));
        i_n = 0;
        i_rd++;
      end
      if (d_rsp_i) begin
        a_data_once:  assert ((n_ar == ((d_addr[31] || d_we) ? 0 : 1)) && (n_aw == ((d_addr[31] || !d_we) ? 0 : 1)) && (n_w == n_aw));
        d_busy = 1'b0;
        n_ar = 0; n_aw = 0; n_w = 0;
      end
      if (i_take_i) begin
        i_q[i_wr % 4] = i_addr_i;
        i_wr++;
      end
      if (d_take_i) begin
        d_busy  = 1'b1;
        d_we    = d_we_i;
        d_addr  = d_addr_i;
        d_strb  = d_strb_i;
        d_wdata = d_wdata_i;
      end
    end
  end

endmodule
