// axi_mem: AXI4 subordinate of the testbenches: two banks of RAM and a few write-only device words.
//
//   0x0000_0000 to 0x003F_FFFF and 0x8000_0000 to 0x803F_FFFF   RAM
//   0x8000_0000 with one of the bits 30 to 22 set               RAM too, FAR_WORDS for each of them (default: none)
//   dev_base to dev_base + 0x1F                                 devices: writes are reported on dev_*
//   anything else, and every word marked in `bad`               SLVERR or DECERR
//
//   mode 0  address and data taken at once, the first beat lat_i cycles after the address, one beat
//           per cycle, the write response lat_i cycles after the last data beat
//   mode 1  random: every ready and every delay, beats of the two IDs mixed. A read returns the data of
//           the moment its address was taken, or of the moment of each beat; a write reaches the
//           memory beat by beat, or as a whole with its response. For stretches of time a ready rises only
//           after its valid, that of AW only after WVALID too, and that of W only after the address has
//           been taken; which of them do changes only after a transfer. Now and then a ready stays 0 for up to
//           127 cycles. A good response is OKAY or EXOKAY. AXI allows all of that.
//
// While a valid is 0, and on byte lanes that were not asked for, the data are garbage.

module axi_mem #(
  parameter int DEV_WORDS = 8,
  parameter int FAR_WORDS = 0
) (
  input  logic        clk_i, rst_ni,
  input  int          mode_i, lat_i,
  input  logic [31:0] seed_i,             // not 0
  input  logic        fail_write_i,       // the burst whose address is taken now is refused: not written, and an error
  input  logic        arvalid_i, arid_i,
  output logic        arready_o,
  input  logic [31:0] araddr_i,
  input  logic [7:0]  arlen_i,
  input  logic [2:0]  arsize_i,
  input  logic [1:0]  arburst_i,
  output logic        rvalid_o, rid_o, rlast_o,
  input  logic        rready_i,
  output logic [31:0] rdata_o,
  output logic [1:0]  rresp_o,
  input  logic        awvalid_i, awid_i,
  output logic        awready_o,
  input  logic [31:0] awaddr_i,
  input  logic [7:0]  awlen_i,
  input  logic        wvalid_i, wlast_i,
  output logic        wready_o,
  input  logic [31:0] wdata_i,
  input  logic [3:0]  wstrb_i,
  output logic        bvalid_o, bid_o,
  input  logic        bready_i,
  output logic [1:0]  bresp_o,
  output logic        dev_valid_o,        // one pulse per write to a device word
  output logic [31:0] dev_addr_o, dev_data_o
);

  localparam int          BANK_WORDS = 1 << 20;
  localparam logic [31:0] DEV_BASE   = 32'h1000_0000;

  localparam int          WORDS      = 2 * BANK_WORDS + 9 * FAR_WORDS;

  logic [31:0] mem [0:WORDS-1];
  logic        bad [0:WORDS-1];           // set by a testbench; in a two-state simulation all 0
  initial for (int i = 0; i < WORDS; i++) bad[i] = 1'b0;

  function automatic logic in_far(input logic [31:0] a);
    in_far = (FAR_WORDS != 0) && a[31] && $onehot(a[30:22]) && (int'(a[21:2]) < FAR_WORDS);
  endfunction
  function automatic logic in_ram(input logic [31:0] a);
    in_ram = (a[30:22] == 9'd0) || in_far(a);
  endfunction
  function automatic int widx(input logic [31:0] a);
    widx = int'({a[31], a[21:2]});
    if ((a[30:22] != 9'd0) && in_far(a))
      for (int i = 0; i < 9; i++) if (a[22+i]) widx = 2 * BANK_WORDS + i * FAR_WORDS + int'(a[21:2]);
  endfunction
  function automatic logic in_dev(input logic [31:0] a);
    in_dev = (a >= DEV_BASE) && (a < DEV_BASE + 32'(4 * DEV_WORDS));
  endfunction
  function automatic logic [31:0] next_rnd(input logic [31:0] x);
    logic [31:0] t;
    t = x ^ (x << 13);
    t = t ^ (t >> 17);
    next_rnd = t ^ (t << 5);
  endfunction
  function automatic logic [31:0] beat_addr(input logic [31:0] a, input logic [7:0] len, input logic [1:0] burst, input int n);
    logic [31:0] m;
    m = {22'd0, len, 2'b11};              // bytes of the burst, less one; a power of two for WRAP
    if (burst == 2'b10) beat_addr = (a & ~m) | ((a + 32'(4 * n)) & m);
    else                beat_addr = (n == 0) ? a : (a & ~32'd3) + 32'(4 * n);
  endfunction
  function automatic logic [31:0] lane_mask(input logic [31:0] a, input logic [2:0] size);
    case (size)
      3'd0:    lane_mask = 32'h0000_00FF << (8 * a[1:0]);
      3'd1:    lane_mask = a[1] ? 32'hFFFF_0000 : 32'h0000_FFFF;
      default: lane_mask = 32'hFFFF_FFFF;
    endcase
  endfunction

  logic [31:0] rnd, rnd2;
  int          cycle;

  // Reads, one per ID
  logic        rd_on [0:1], rd_snap [0:1];
  logic [31:0] rd_addr [0:1];
  logic [7:0]  rd_len [0:1];
  logic [2:0]  rd_size [0:1];
  logic [1:0]  rd_burst [0:1];
  int          rd_n [0:1], rd_due [0:1];
  logic [32:0] snap [0:31];               // {error, data} per ID and beat
  logic        older;                     // the ID whose read came first

  // The write
  logic        aw_on, w_done, wr_late, b_wait;
  logic [31:0] wr_addr;
  int          w_n, w_c, b_due;           // beats taken, beats in memory
  logic [31:0] w_buf [0:15];
  logic [3:0]  w_strb [0:15];
  logic        wr_err, refused;
  logic [2:0]  shy;                       // the ready of AR, AW, W waits as described above
  int          hold [0:2];                // the ready of AR, AW, W stays 0 for so many more cycles

  // Scratch of the clocked block
  logic        pick, go;
  logic [31:0] a, d;
  logic [32:0] e;

  function automatic logic [32:0] fetch(input logic [31:0] x);
    if (in_ram(x) && !bad[widx(x)]) fetch = {1'b0, mem[widx(x)]};
    else                            fetch = {1'b1, 32'd0};
  endfunction

  task automatic commit(input int n);
    a = beat_addr(wr_addr, 8'd0, 2'b01, n);
    if (in_ram(a) && !bad[widx(a)]) begin
      for (int i = 0; i < 4; i++) if (w_strb[n][i]) mem[widx(a)][8*i +: 8] = w_buf[n][8*i +: 8];
    end else if (in_dev(a)) begin
      dev_valid_o <= 1'b1;
      dev_addr_o  <= a;
      dev_data_o  <= w_buf[n];
    end else begin
      wr_err = 1'b1;
    end
  endtask

  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      arready_o <= 1'b0;
      rvalid_o  <= 1'b0;
      rid_o     <= 1'b0;
      rlast_o   <= 1'b0;
      rdata_o   <= '0;
      rresp_o   <= '0;
      awready_o <= 1'b0;
      wready_o  <= 1'b0;
      bvalid_o  <= 1'b0;
      bid_o     <= 1'b0;
      bresp_o   <= '0;
      dev_valid_o <= 1'b0;
      dev_addr_o  <= '0;
      dev_data_o  <= '0;
      rnd = seed_i; rnd2 = ~seed_i | 32'd1;
      cycle = 0;
      rd_on[0] = 1'b0; rd_on[1] = 1'b0; older = 1'b0;
      aw_on = 1'b0; w_done = 1'b0; w_n = 0; w_c = 0; b_wait = 1'b0; wr_err = 1'b0; wr_late = 1'b0;
      refused = 1'b0; shy = 3'b000;
      hold[0] = 0; hold[1] = 0; hold[2] = 0;
    end else begin
      cycle = cycle + 1;                  // the number of the cycle that starts now
      rnd   = next_rnd(rnd);
      rnd2  = next_rnd(rnd2 ^ 32'(cycle));
      dev_valid_o <= 1'b0;
      for (int i = 0; i < 3; i++) if (hold[i] > 0) hold[i] = hold[i] - 1;
      if ((mode_i == 1) && (rnd2[31:23] == 9'd5) && (rnd2[22:21] != 2'd3)) hold[rnd2[22:21]] = int'(rnd2[20:14]);

      // --- Read address
      if (arvalid_i && arready_o) begin
        rd_on[arid_i]    = 1'b1;
        rd_addr[arid_i]  = araddr_i;
        rd_len[arid_i]   = arlen_i;
        rd_size[arid_i]  = arsize_i;
        rd_burst[arid_i] = arburst_i;
        rd_n[arid_i]     = 0;
        rd_due[arid_i]   = cycle - 1 + ((mode_i == 0) ? lat_i : 1 + (rnd[0] ? int'(rnd[4:1]) : int'(rnd[2:1])));
        rd_snap[arid_i]  = (mode_i == 1) && rnd[5];
        if (!rd_on[!arid_i]) older = arid_i;
        if (rnd[31:28] == 4'd0) shy[0] = rnd[27] && (mode_i == 1);     // never while a manager could wait for it
        for (int i = 0; i <= int'(arlen_i); i++) snap[{arid_i, 4'(i)}] = fetch(beat_addr(araddr_i, arlen_i, arburst_i, i));
      end
      arready_o <= (mode_i == 0) || ((rnd[7:6] != 2'b00) && (hold[0] == 0) && (!shy[0] || (arvalid_i && !arready_o)));

      // --- Read data
      if (!rvalid_o || rready_i) begin
        rvalid_o <= 1'b0;
        rid_o    <= rnd2[0];
        rlast_o  <= rnd2[1];
        rresp_o  <= rnd2[3:2];
        rdata_o  <= rnd2 * 32'h9E37_79B1;
        pick = (mode_i == 1) ? rnd[8] : older;
        if (!(rd_on[pick] && (rd_due[pick] <= cycle))) pick = !pick;
        go = rd_on[pick] && (rd_due[pick] <= cycle) && ((mode_i == 0) || (rnd[10:9] != 2'b00));
        if (go) begin
          a = beat_addr(rd_addr[pick], rd_len[pick], rd_burst[pick], rd_n[pick]);
          e = rd_snap[pick] ? snap[{pick, 4'(rd_n[pick])}] : fetch(a);
          d = lane_mask(a, rd_size[pick]);
          rvalid_o <= 1'b1;
          rid_o    <= pick;
          rlast_o  <= (rd_n[pick] == int'(rd_len[pick]));
          rresp_o  <= e[32] ? {1'b1, rnd2[4]} : {1'b0, rnd2[4] && (mode_i == 1)};
          rdata_o  <= e[32] ? rnd2 : (e[31:0] & d) | (rnd2 & ~d);
          if (rd_n[pick] == int'(rd_len[pick])) begin
            rd_on[pick] = 1'b0;
            older = !pick;
          end
          rd_n[pick] = rd_n[pick] + 1;
        end
      end

      // --- Write address and data, in any order
      if (awvalid_i && awready_o) begin
        aw_on   = 1'b1;
        wr_addr = awaddr_i;
        wr_late = (mode_i == 0) || rnd[11];
        wr_err  = 1'b0;
        refused = fail_write_i && (awlen_i != 8'd0);
      end
      if (wvalid_i && wready_o) begin
        w_buf[w_n]  = wdata_i;
        w_strb[w_n] = wstrb_i;
        w_n = w_n + 1;
        if (wlast_i) w_done = 1'b1;
      end
      if (aw_on && !wr_late && !refused) while (w_c < w_n) begin commit(w_c); w_c = w_c + 1; end
      if (aw_on && w_done && !b_wait) begin
        b_wait = 1'b1;
        b_due  = cycle - 1 + ((mode_i == 0) ? lat_i : 1 + (rnd[12] ? int'(rnd[16:13]) : int'(rnd[14:13])));
      end
      awready_o <= !aw_on && ((mode_i == 0) || ((rnd[18:17] != 2'b00) && (hold[1] == 0) && (!shy[1] || (awvalid_i && (wvalid_i || (w_n != 0))))));
      wready_o  <= !w_done && ((mode_i == 0) || ((rnd[20:19] != 2'b00) && (hold[2] == 0) && (!shy[2] || (wvalid_i && aw_on))));

      // --- Write response
      if (!bvalid_o || bready_i) begin                   // no response to hold: garbage, unless one comes now
        bvalid_o <= 1'b0;
        bid_o    <= rnd2[5];
        bresp_o  <= rnd2[7:6];
      end
      if (!bvalid_o) begin
        if (b_wait && (b_due <= cycle)) begin
          if (wr_late && !refused) for (int i = 0; i < w_n; i++) commit(i);
          bvalid_o <= 1'b1;
          bid_o    <= 1'b1;
          bresp_o  <= (wr_err || refused) ? {1'b1, rnd2[8]} : {1'b0, rnd2[8] && (mode_i == 1)};
          aw_on = 1'b0; w_done = 1'b0; b_wait = 1'b0; w_n = 0; w_c = 0;
          if (rnd[31:28] == 4'd1) shy[2:1] = (mode_i == 1) ? rnd[27:26] : 2'b00;
        end
      end
    end
  end

endmodule
