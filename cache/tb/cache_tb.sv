// cache_tb: random traffic on rvp_cache_sys without the core (docs/cache.md section 8).
//
// Both core-side ports are driven at random on a few lines that fall into the same sets, so that all
// the situations between the two caches and the bus meet each other often. The testbench keeps its
// own memory: it knows what every load has to return. A fetch may return any value the word has had
// from the cycle it was taken to the cycle it is answered, which is what C1 promises; so a stale line
// that is served to a fetch taken after the store's response is caught.
//
// Some lines have a word that answers with an error, and some addresses have nothing behind them.
//
// Plusargs: +seed=N +ops=N +mode=0|1 +lat=N (cache/tb/axi_mem.sv) +names (print every situation)
//           +wberr (one write-back in 64 gets an error response: wb_err_o has to rise)

module cache_tb;
  parameter int unsigned I_SETS     = 2;
  parameter int unsigned I_WAYS     = 2;
  parameter int unsigned D_SETS     = 2;
  parameter int unsigned D_WAYS     = 2;
  parameter int unsigned LINE_WORDS = 4;

  localparam int unsigned LINE_B = 4 * LINE_WORDS;
  localparam int unsigned SETS   = (I_SETS > D_SETS) ? I_SETS : D_SETS;
  localparam int unsigned POOL_W = 5 * SETS * LINE_WORDS;     // five lines per set

  logic clk = 1'b0, rst_n = 1'b1;
  always #5 clk = !clk;

  int          seed = 1, ops = 20000, mode = 1, lat = 3, mon_every = 1;
  bit          mon_fail = 1'b0, wberr = 1'b0;
  logic [31:0] rnd;

  function automatic logic [31:0] next_rnd(input logic [31:0] x);
    logic [31:0] t;
    t = x ^ (x << 13);
    t = t ^ (t >> 17);
    next_rnd = t ^ (t << 5);
  endfunction

  // --- Device under test ------------------------------------------------------------------------
  logic        i_valid, i_ready, i_rvalid, i_rerr, d_valid, d_ready, d_we, d_rvalid, d_rerr, wb_err;
  logic [31:0] i_addr, i_rdata, d_addr, d_wdata, d_rdata;
  logic [3:0]  d_strb;
  logic        arvalid, arready, arid, rvalid, rready, rid, rlast, awvalid, awready, awid, wvalid, wready, wlast,
               bvalid, bready, bid;
  logic [31:0] araddr, rdata, awaddr, wdata;
  logic [7:0]  arlen, awlen;
  logic [2:0]  arsize, arprot, awsize, awprot;
  logic [1:0]  arburst, awburst, rresp, bresp;
  logic [3:0]  arcache, awcache, wstrb;

  rvp_cache_sys #(.I_SETS(I_SETS), .I_WAYS(I_WAYS), .D_SETS(D_SETS), .D_WAYS(D_WAYS), .LINE_WORDS(LINE_WORDS)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .imem_req_valid_i(i_valid), .imem_req_ready_o(i_ready), .imem_req_addr_i(i_addr),
    .imem_rsp_valid_o(i_rvalid), .imem_rsp_rdata_o(i_rdata), .imem_rsp_err_o(i_rerr),
    .dmem_req_valid_i(d_valid), .dmem_req_ready_o(d_ready), .dmem_req_addr_i(d_addr), .dmem_req_we_i(d_we),
    .dmem_req_strb_i(d_strb), .dmem_req_wdata_i(d_wdata),
    .dmem_rsp_valid_o(d_rvalid), .dmem_rsp_rdata_o(d_rdata), .dmem_rsp_err_o(d_rerr),
    .wb_err_o(wb_err),
    .axi_arvalid_o(arvalid), .axi_arready_i(arready), .axi_arid_o(arid), .axi_araddr_o(araddr), .axi_arlen_o(arlen),
    .axi_arsize_o(arsize), .axi_arburst_o(arburst), .axi_arcache_o(arcache), .axi_arprot_o(arprot),
    .axi_rvalid_i(rvalid), .axi_rready_o(rready), .axi_rid_i(rid), .axi_rdata_i(rdata), .axi_rresp_i(rresp), .axi_rlast_i(rlast),
    .axi_awvalid_o(awvalid), .axi_awready_i(awready), .axi_awid_o(awid), .axi_awaddr_o(awaddr), .axi_awlen_o(awlen),
    .axi_awsize_o(awsize), .axi_awburst_o(awburst), .axi_awcache_o(awcache), .axi_awprot_o(awprot),
    .axi_wvalid_o(wvalid), .axi_wready_i(wready), .axi_wdata_o(wdata), .axi_wstrb_o(wstrb), .axi_wlast_o(wlast),
    .axi_bvalid_i(bvalid), .axi_bready_o(bready), .axi_bid_i(bid), .axi_bresp_i(bresp));

  logic        fail_write = 1'b0, dev_valid;
  logic [31:0] dev_addr, dev_data;
  axi_mem u_mem (
    .clk_i(clk), .rst_ni(rst_n), .mode_i(mode), .lat_i(lat), .seed_i(32'(seed) * 32'h9E37_79B1 | 32'd1), .fail_write_i(fail_write),
    .arvalid_i(arvalid), .arid_i(arid), .arready_o(arready), .araddr_i(araddr), .arlen_i(arlen), .arsize_i(arsize), .arburst_i(arburst),
    .rvalid_o(rvalid), .rid_o(rid), .rlast_o(rlast), .rready_i(rready), .rdata_o(rdata), .rresp_o(rresp),
    .awvalid_i(awvalid), .awid_i(awid), .awready_o(awready), .awaddr_i(awaddr), .awlen_i(awlen),
    .wvalid_i(wvalid), .wlast_i(wlast), .wready_o(wready), .wdata_i(wdata), .wstrb_i(wstrb),
    .bvalid_o(bvalid), .bid_o(bid), .bready_i(bready), .bresp_o(bresp),
    .dev_valid_o(dev_valid), .dev_addr_o(dev_addr), .dev_data_o(dev_data));

  axi_checker #(.LINE_WORDS(LINE_WORDS)) u_axi (
    .clk_i(clk), .rst_ni(rst_n),
    .arvalid_i(arvalid), .arready_i(arready), .arid_i(arid), .araddr_i(araddr), .arlen_i(arlen), .arsize_i(arsize),
    .arburst_i(arburst), .arcache_i(arcache), .arprot_i(arprot),
    .rvalid_i(rvalid), .rready_i(rready), .rid_i(rid), .rdata_i(rdata), .rresp_i(rresp), .rlast_i(rlast),
    .awvalid_i(awvalid), .awready_i(awready), .awid_i(awid), .awaddr_i(awaddr), .awlen_i(awlen), .awsize_i(awsize),
    .awburst_i(awburst), .awcache_i(awcache), .awprot_i(awprot),
    .wvalid_i(wvalid), .wready_i(wready), .wdata_i(wdata), .wstrb_i(wstrb), .wlast_i(wlast),
    .bvalid_i(bvalid), .bready_i(bready), .bid_i(bid), .bresp_i(bresp));

  logic [7:0] iout, dout;
  bus_checker #(.MAX_OUT(3), .PAYLOAD_W(32)) u_ichk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(i_valid), .req_ready_i(i_ready), .req_payload_i(i_addr),
    .rsp_valid_i(i_rvalid), .outstanding_o(iout));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(69)) u_dchk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(d_valid), .req_ready_i(d_ready), .req_payload_i({d_addr, d_we, d_strb, d_wdata}),
    .rsp_valid_i(d_rvalid), .outstanding_o(dout));

`define CSYS dut
`define CMEM u_mem
`include "cache_monitor.svh"

  // --- The addresses ------------------------------------------------------------------------------
  // Cached: five lines for every set, one of them with a word that fails. Uncached: 16 words, one fails.
  // And a line and a word with nothing behind them.
  logic [31:0] gold [0:2*(1<<20)-1];

  function automatic logic [31:0] pick_addr(input logic [31:0] r);
    case (r[31:27])
      5'd0:             pick_addr = 32'h9000_0000 + {25'd0, r[4:0], 2'b00};
      5'd1:             pick_addr = 32'h4000_0000 + {25'd0, r[4:0], 2'b00};
      5'd2, 5'd3, 5'd4: pick_addr = {26'd0, r[3:0], 2'b00};
      default:          pick_addr = 32'h8000_0000 + 4 * (r[15:0] % POOL_W);
    endcase
  endfunction
  function automatic logic word_fails(input logic [31:0] a);
    word_fails = !u_mem.in_ram(a) || u_mem.bad[mon_widx(a)];
  endfunction
  function automatic logic line_fails(input logic [31:0] a);
    line_fails = word_fails(a);
    if (a[31]) for (int k = 0; k < LINE_WORDS; k++) if (word_fails((a & ~32'(LINE_B - 1)) + 32'(4 * k))) line_fails = 1'b1;
  endfunction

  int errors = 0;
  task automatic wrong(input string what, input logic [31:0] addr, input logic [31:0] got, input logic [31:0] want);
    $display("CACHE FAIL: %s, address %h, got %h, expected %h, time %0t", what, addr, got, want, $time);
    errors++;
  endtask

  // --- Data port ----------------------------------------------------------------------------------
  // As the core does it: one outstanding, the next one possibly in the cycle of the response.
  logic        dq_valid = 1'b0, d_out = 1'b0;
  logic [31:0] dq_addr = '0, dq_wdata = '0, do_addr = '0, do_wdata = '0;
  logic        dq_we = 1'b0, do_we = 1'b0;
  logic [3:0]  dq_strb = '0, do_strb = '0;
  int          d_gap = 0, d_count = 0, loads = 0, stores = 0;
  logic [31:0] d_near = 32'h8000_0000;
  bit          stop = 1'b0;

  assign d_valid = dq_valid && (!d_out || d_rvalid) && rst_n;
  assign d_addr  = dq_addr;
  assign d_we    = dq_we;
  assign d_strb  = dq_strb;
  assign d_wdata = dq_wdata;

  function automatic logic [31:0] lanes(input logic [3:0] s);
    lanes = {{8{s[3]}}, {8{s[2]}}, {8{s[1]}}, {8{s[0]}}};
  endfunction

  // --- Fetch port ---------------------------------------------------------------------------------
  localparam int VERS = 32;
  logic        iq_valid = 1'b0;
  logic [31:0] iq_addr = 32'h8000_0000;
  logic [31:0] fo_addr [0:3];
  logic [31:0] fo_ver  [0:4*VERS-1];
  int          fo_n [0:3];
  int          fo_wr = 0, fo_rd = 0, i_gap = 0, fetches = 0, choices = 0;
  assign i_valid = iq_valid && (iout < 8'd3) && rst_n;
  assign i_addr  = iq_addr;

  bit          found;
  logic [31:0] r2, a1, m1;

  always @(posedge clk) begin
    if (rst_n) begin
      rnd = next_rnd(rnd);
      r2  = next_rnd(rnd ^ 32'h1234_5678);

      // A fetch is taken: the word as it is now, before a store that is answered in this cycle
      if (i_valid && i_ready) begin
        fo_addr[fo_wr % 4] = i_addr;
        fo_n[fo_wr % 4]    = 1;
        fo_ver[(fo_wr % 4) * VERS] = gold[mon_widx(i_addr)];
        fo_wr++;
      end

      // The answer to a load or store
      if (d_rvalid) begin
        if (!d_out) wrong("data response without a request", 32'd0, 32'd0, 32'd0);
        a1 = do_addr;
        m1 = lanes(do_strb);
        if (do_we) begin
          stores++;
          if (d_rerr != line_fails(a1)) wrong("error of a store", a1, 32'(d_rerr), 32'(line_fails(a1)));
          if (!line_fails(a1)) begin
            gold[mon_widx(a1)] = (gold[mon_widx(a1)] & ~m1) | (do_wdata & m1);
            for (int f = fo_rd; f < fo_wr; f++) if (fo_addr[f % 4][31:2] == a1[31:2]) begin
              if (fo_n[f % 4] < VERS) fo_ver[(f % 4) * VERS + fo_n[f % 4]] = gold[mon_widx(a1)];
              fo_n[f % 4]++;
            end
          end
        end else begin
          loads++;
          if (d_rerr != word_fails(a1)) wrong("error of a load", a1, 32'(d_rerr), 32'(word_fails(a1)));
          else if (!d_rerr && ((d_rdata & m1) !== (gold[mon_widx(a1)] & m1))) wrong("data of a load", a1, d_rdata & m1, gold[mon_widx(a1)] & m1);
        end
        d_out = 1'b0;
      end

      // The answer to a fetch: any value the word has had since it was taken
      if (i_rvalid) begin
        if (fo_rd == fo_wr) wrong("fetch response without a request", 32'd0, 32'd0, 32'd0);
        else begin
          a1 = fo_addr[fo_rd % 4];
          fetches++;
          // A line that could not be written back must not be run from memory: the fetch gets an error.
          if (dut.cln_ack && dut.cln_err) refused++;
          if (i_rerr != (word_fails(a1) || (dut.cln_ack && dut.cln_err))) wrong("error of a fetch", a1, 32'(i_rerr), 32'(word_fails(a1)));
          else if (!i_rerr && (fo_n[fo_rd % 4] <= VERS)) begin
            found = 1'b0;
            for (int v = 0; v < fo_n[fo_rd % 4]; v++) if (fo_ver[(fo_rd % 4) * VERS + v] === i_rdata) found = 1'b1;
            // An uncached store is in memory a little before it is answered.
            m1 = lanes(do_strb);
            if (d_out && do_we && !a1[31] && (do_addr[31:2] == a1[31:2]) &&
                (i_rdata === ((gold[mon_widx(a1)] & ~m1) | (do_wdata & m1)))) found = 1'b1;
            if (!found) wrong("data of a fetch", a1, i_rdata, fo_ver[(fo_rd % 4) * VERS]);
          end
          if (fo_n[fo_rd % 4] > 1) choices++;
          fo_rd++;
        end
      end

      // Requests taken
      if (d_valid && d_ready) begin
        d_out    = 1'b1;
        do_addr  = d_addr;
        do_we    = d_we;
        do_strb  = d_strb;
        do_wdata = d_wdata;
        d_count++;
        dq_valid <= 1'b0;
        d_gap = rnd[1] ? 0 : int'(rnd[4:2]);
      end
      if ((!dq_valid || (d_valid && d_ready)) && !stop) begin
        if (d_gap > 0) d_gap--;
        else begin
          a1 = pick_addr(r2);
          if (rnd[7:5] < 3'd3) a1 = d_near;                        // the same word again
          if (rnd[7:5] == 3'd3) a1 = {iq_addr[31:2], 2'b00};       // the code
          if ((rnd[7:5] == 3'd4) && u_mem.in_ram(d_near + 32'd4)) a1 = d_near + 32'd4;
          d_near = a1;
          dq_valid <= 1'b1;
          dq_we    <= rnd[8];
          case (rnd[10:9])
            2'd0: begin dq_addr <= a1 + {30'd0, rnd[12:11]}; dq_strb <= 4'b0001 << rnd[12:11]; m1 = lanes(4'b0001 << rnd[12:11]); end
            2'd1: begin dq_addr <= a1 + {30'd0, rnd[12], 1'b0}; dq_strb <= rnd[12] ? 4'b1100 : 4'b0011; m1 = lanes(rnd[12] ? 4'b1100 : 4'b0011); end
            default: begin dq_addr <= a1; dq_strb <= 4'b1111; m1 = '1; end
          endcase
          dq_wdata <= rnd[8] ? next_rnd(r2) & m1 : 32'd0;
        end
      end
      if (i_valid && i_ready) begin
        iq_valid <= 1'b0;
        i_gap = (rnd[14:13] != 2'd0) ? 0 : int'(rnd[17:15]);
      end
      if ((!iq_valid || (i_valid && i_ready)) && !stop) begin
        if (i_gap > 0) i_gap--;
        else begin
          iq_valid <= 1'b1;
          if (rnd[20:18] == 3'd0)      iq_addr <= pick_addr(next_rnd(r2 + 32'd77)) & ~32'd3;
          else if (rnd[20:18] == 3'd1) iq_addr <= {do_addr[31:2], 2'b00};      // what was stored to last
          else                         iq_addr <= iq_addr + 32'd4;
        end
      end
    end
  end

  // --- Errors of write-backs -----------------------------------------------------------------------
  int   wb_errors = 0, refused = 0;
  always @(negedge clk) fail_write = wberr && (rnd[31:26] == 6'd0) && dut.u_wr.line_q;
  always @(posedge clk) begin
    if (rst_n && bvalid && bready && (bresp[1]) && dut.u_wr.line_q) begin
      wb_errors++;
      if (!wberr) wrong("a write-back got an error", awaddr, 32'(bresp), 32'd0);
    end
  end

  // --- The run ---------------------------------------------------------------------------------------
  int   idle = 0;
  always @(posedge clk) begin
    if (d_rvalid || i_rvalid) idle = 0; else idle++;
    if (idle > 2000) begin
      $display("CACHE FAIL: nothing has been answered for 2000 cycles");
      $fatal(1);
    end
    if ((errors + 32'(mon_fail)) > 0) begin
      $display("CACHE FAIL after %0d data accesses and %0d fetches", d_count, fetches);
      $fatal(1);
    end
  end

  logic [31:0] w, lineaddr;
  initial begin
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("ops=%d", ops));
    void'($value$plusargs("mode=%d", mode));
    void'($value$plusargs("lat=%d", lat));
    wberr = ($test$plusargs("wberr") != 0);
    rnd = (32'(seed) * 32'h85EB_CA77) | 32'd1;
    for (int i = 0; i < 2 * (1 << 20); i++) begin
      u_mem.mem[i] = 32'(i) * 32'h0101_6B3D ^ 32'hC0DE_0000;
      gold[i]      = 32'(i) * 32'h0101_6B3D ^ 32'hC0DE_0000;
    end
    u_mem.bad[mon_widx(32'h8000_0000 + 32'(4 * LINE_WORDS * SETS) + 32'd4)] = 1'b1;
    u_mem.bad[mon_widx(32'h0000_0020)] = 1'b1;
    #1 rst_n = 1'b0;
    repeat (4) @(posedge clk);
    #1 rst_n = 1'b1;
    wait (d_count >= ops);
    stop = 1'b1;
    repeat (600) @(posedge clk);
    // At the end every word is in the memory, or in a dirty line of the data cache.
    for (int i = 0; i < int'(POOL_W); i++) begin
      a1 = 32'h8000_0000 + 32'(4 * i);
      lineaddr = a1 & ~32'(LINE_B - 1);
      w = u_mem.mem[mon_widx(a1)];
      for (int v = 0; v < D_WAYS; v++)
        if (mon_ddir[v][a1[2+MON_OFF +: MON_DI]] && (mon_dtag[v][a1[2+MON_OFF +: MON_DI]] == lineaddr)) w = final_word(v, a1);
      if (w !== gold[mon_widx(a1)]) wrong("the memory at the end", a1, w, gold[mon_widx(a1)]);
    end
    for (int i = 0; i < 16; i++) if (u_mem.mem[i] !== gold[i]) wrong("the uncached memory at the end", 32'(4 * i), u_mem.mem[i], gold[i]);
    if (wberr && (refused == 0)) wrong("no fetch was refused", 32'd0, 32'd0, 32'd0);
    if (wb_err != (wb_errors > 0)) wrong("wb_err_o", 32'd0, 32'(wb_err), 32'(wb_errors));
    mon_report($test$plusargs("names") != 0);
    if (errors == 0) $display("UNIT PASS %0d loads, %0d stores, %0d fetches (%0d with a choice), %0d failed write-backs, %0d fetches refused for one", loads, stores, fetches, choices, wb_errors, refused);
    $finish;
  end

  // A word of a line in the data cache
  logic [31:0] dc_word [0:D_WAYS-1][0:D_SETS*LINE_WORDS-1];
  for (genvar v = 0; v < D_WAYS; v++) begin : g_word
    always_comb for (int i = 0; i < D_SETS * LINE_WORDS; i++) dc_word[v][i] = dut.u_dcache.g_way[v].u_data.mem[i];
  end
  function automatic logic [31:0] final_word(input int v, input logic [31:0] a);
    final_word = dc_word[v][int'(a[2 +: MON_OFF + MON_DI])];
  endfunction

endmodule
