// bridge_props: formal harness of rvp_qspi_bridge alone, in the style of formal/props.
//
// The environment is free: any request in any cycle, any value on the pins, either sample option,
// a flash with or without its quad-enable bit. It is held to rule P2 (a presented request stays,
// unchanged, until transferred) and P8 (no request in reset), which the bridge relies on, and to FV_ND (m_fair): at most
// that many data requests are transferred while one instruction request waits. Only the bound of the instruction side
// needs the last one, but it holds in the whole run. Each start-up wait is two cycles instead of 150 us.
//
// Asserted:
//   - bus_checker on both sides: a response only for a transferred request that has not been
//     answered (P4, P5), at most one outstanding;
//   - a response exactly one cycle after the transfer, on each side, and never on both sides at once
//     (they share the data register);
//   - bridge_pin_props on the pad flops;
//   - a_fl_frame, a_ram_frame: each frame of the start-up is the command meant for its place, with the number of clocks this
//     command needs, and every later frame is a read or a write with as many clocks as its words need;
//   - a_fl_word, a_ram_word: a read is answered at the clock at which its word is complete;
//   - a_rdata_i, a_rdata_d: the word in the answer is the one that was on the data lines;
//   - a_boot: the start-up takes at most BOOT_MAX cycles, both waits included;
//   - a_end: an open flash read does not go on past the end of the flash;
//   - a_d_bound, a_i_bound: from then on a presented data request is transferred within D_MAX
//     cycles and an instruction request within I_MAX.
// The statements i_* say where in a frame the bridge is. They follow from the design and make the
// proof short: with them the bounds hold by induction, for runs of any length.

`ifndef FV_RAM_LOW
`define FV_RAM_LOW 57
`endif
`ifndef FV_ND
`define FV_ND 2
`endif
`ifndef FV_TIGHT
`define FV_TIGHT 0
`endif

module bridge_props (
  input logic clk_i
);
  (* anyseq *) logic        cfg_late, i_valid, d_valid, d_ram, d_we;
  (* anyseq *) logic [21:0] i_addr;
  (* anyseq *) logic [23:0] d_addr;
  (* anyseq *) logic [3:0]  d_strb;
  (* anyseq *) logic [31:0] d_wdata;
  (* anyseq *) logic [7:0]  uio_in;

  logic rst_ni;
  assign rst_ni = !$initstate;

  logic        i_ready, i_rsp_valid, d_ready, d_rsp_valid;
  logic [31:0] rsp_rdata;
  logic [7:0]  uio_out, uio_oe;

  localparam int unsigned STARTUP = 2;
  rvp_qspi_bridge #(.STARTUP_CYCLES(STARTUP)) dut (
    .clk_i, .rst_ni, .cfg_late_i(cfg_late),
    .i_req_valid_i(i_valid), .i_req_ready_o(i_ready), .i_req_addr_i(i_addr), .i_rsp_valid_o(i_rsp_valid),
    .d_req_valid_i(d_valid), .d_req_ready_o(d_ready), .d_req_ram_i(d_ram), .d_req_addr_i(d_addr),
    .d_req_we_i(d_we), .d_req_strb_i(d_strb), .d_req_wdata_i(d_wdata), .d_rsp_valid_o(d_rsp_valid),
    .rsp_rdata_o(rsp_rdata), .uio_in_i(uio_in), .uio_out_o(uio_out), .uio_oe_o(uio_oe));

  // Internal signals: a wire with the hierarchical name as an escaped identifier and the attribute
  // hierconn, which "flatten" connects (as in formal/props/core_props.sv).
  (* hierconn *) wire [3:0] \dut.st_q ;
  wire [3:0] b_st_q = \dut.st_q ;
  (* hierconn *) wire [3:0] \dut.op_q ;
  wire [3:0] b_op_q = \dut.op_q ;
  (* hierconn *) wire [4:0] \dut.cnt_q ;
  wire [4:0] b_cnt_q = \dut.cnt_q ;
  (* hierconn *) wire \dut.sck_q ;
  wire b_sck_q = \dut.sck_q ;
  (* hierconn *) wire [21:0] \dut.strm_q ;
  wire [21:0] b_strm_q = \dut.strm_q ;
  (* hierconn *) wire \dut.init ;
  wire b_init = \dut.init ;
  (* hierconn *) wire \dut.quad_q ;
  wire b_quad_q = \dut.quad_q ;
  (* hierconn *) wire \dut.late_q ;
  wire b_late_q = \dut.late_q ;
  (* hierconn *) wire \dut.rd_single ;
  wire b_rd_single = \dut.rd_single ;
  (* hierconn *) wire \dut.op_flash_rd ;
  wire b_op_flash_rd = \dut.op_flash_rd ;
  (* hierconn *) wire \dut.op_ram_rd ;
  wire b_op_ram_rd = \dut.op_ram_rd ;
  (* hierconn *) wire \dut.op_wr ;
  wire b_op_wr = \dut.op_wr ;
  (* hierconn *) wire [4:0] \dut.cmd_last ;
  wire [4:0] b_cmd_last = \dut.cmd_last ;
  (* hierconn *) wire [4:0] \dut.rd_last ;
  wire [4:0] b_rd_last = \dut.rd_last ;
  (* hierconn *) wire [4:0] \dut.wd_last ;
  wire [4:0] b_wd_last = \dut.wd_last ;
  (* hierconn *) wire \u_pins.first_q ;
  wire p_first_q = \u_pins.first_q ;
  (* hierconn *) wire [7:0] \u_pins.low1_q ;
  wire [7:0] p_low1_q = \u_pins.low1_q ;
  (* hierconn *) wire [5:0] \u_pins.ck1_q ;
  wire [5:0] p_ck1_q = \u_pins.ck1_q ;
  (* hierconn *) wire [1:0] \u_pins.hi0_q ;
  wire [1:0] p_hi0_q = \u_pins.hi0_q ;
  (* hierconn *) wire [1:0] \u_pins.hi1_q ;
  wire [1:0] p_hi1_q = \u_pins.hi1_q ;
  (* hierconn *) wire [1:0] \u_pins.hi2_q ;
  wire [1:0] p_hi2_q = \u_pins.hi2_q ;
  (* hierconn *) wire \u_pins.p_sck ;
  wire p_p_sck = \u_pins.p_sck ;
  (* hierconn *) wire \u_pins.p_cs0n ;
  wire p_p_cs0n = \u_pins.p_cs0n ;
  (* hierconn *) wire \u_pins.p_cs1n ;
  wire p_p_cs1n = \u_pins.p_cs1n ;
  (* hierconn *) wire \u_pins.p_cs2n ;
  wire p_p_cs2n = \u_pins.p_cs2n ;

  // --- Environment -------------------------------------------------------------------------------
  logic [61:0] d_pay, d_pay_q;
  logic [21:0] i_addr_q;
  logic        i_held_q, d_held_q, i_xfer_q, d_xfer_q;
  logic [3:0]  d_since_q;             // data requests transferred while this instruction request waits
  logic [10:0] i_wait_q, d_wait_q;    // cycles a request has waited, without the start-up
  logic [10:0] boot_q;                // cycles of the start-up so far

  assign d_pay = {d_ram, d_addr, d_we, d_strb, d_wdata};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      i_held_q  <= 1'b0;
      d_held_q  <= 1'b0;
      i_addr_q  <= '0;
      d_pay_q   <= '0;
      i_xfer_q  <= 1'b0;
      d_xfer_q  <= 1'b0;
      d_since_q <= '0;
      i_wait_q  <= '0;
      d_wait_q  <= '0;
      boot_q    <= '0;
    end else begin
      i_held_q  <= i_valid && !i_ready;
      d_held_q  <= d_valid && !d_ready;
      i_addr_q  <= i_addr;
      d_pay_q   <= d_pay;
      i_xfer_q  <= i_valid && i_ready;
      d_xfer_q  <= d_valid && d_ready;
      if (!(i_valid && !i_ready))                      d_since_q <= '0;
      else if (d_valid && d_ready && !(&d_since_q))    d_since_q <= d_since_q + 4'd1;
      i_wait_q  <= (i_valid && !i_ready) ? i_wait_q + 11'(!b_init) : 11'd0;
      d_wait_q  <= (d_valid && !d_ready) ? d_wait_q + 11'(!b_init) : 11'd0;
      boot_q    <= boot_q + 11'(b_init);
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      m_i_p2: assume (!i_held_q || (i_valid && (i_addr == i_addr_q)));
      m_d_p2: assume (!d_held_q || (d_valid && (d_pay == d_pay_q)));
      m_fair: assume (!(d_valid && !d_held_q && i_held_q && (32'(d_since_q) >= `FV_ND)));
    end else begin
      m_p8: assume (!i_valid && !d_valid);
    end
  end

  // --- Protocol ----------------------------------------------------------------------------------
  logic [7:0] i_out, d_out;
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(22)) u_ichk (
    .clk_i, .rst_ni, .req_valid_i(i_valid), .req_ready_i(i_ready), .req_payload_i(i_addr),
    .rsp_valid_i(i_rsp_valid), .outstanding_o(i_out));
  bus_checker #(.MAX_OUT(1), .PAYLOAD_W(62)) u_dchk (
    .clk_i, .rst_ni, .req_valid_i(d_valid), .req_ready_i(d_ready), .req_payload_i(d_pay),
    .rsp_valid_i(d_rsp_valid), .outstanding_o(d_out));

  // FV_RAM_LOW 56 is one too few (the run must fail).
  bridge_pin_props #(.RAM_LOW_MAX(`FV_RAM_LOW)) u_pins (.clk_i, .rst_ni, .uio_out_i(uio_out), .uio_oe_i(uio_oe));

  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_i_rsp:  assert (i_rsp_valid == i_xfer_q);
      a_d_rsp:  assert (d_rsp_valid == d_xfer_q);
      a_one:    assert (!(i_rsp_valid && d_rsp_valid));
      a_ready:  assert (!(i_ready && d_ready));
    end
  end

  // --- Where the bridge is -------------------------------------------------------------------------
  // The encodings of the bridge, repeated: Yosys does not read a constant through the hierarchy. A
  // difference would make the statements below fail.
  localparam logic [3:0] S_WAIT = 0, S_IDLE = 1, S_PAUSE = 2, S_CMD = 3, S_ADDR = 4, S_DUMMY = 5, S_RDATA = 6,
                         S_TAIL = 7, S_WDATA = 8, S_END = 9, S_GAP = 10, S_LAST = 11, S_CLOSE = 12;
  localparam logic [3:0] OP_RQ66 = 0, OP_RQ99 = 1, OP_RS66 = 2, OP_RS99 = 3, OP_F8 = 4, OP_F16 = 5, OP_F2 = 6,
                         OP_WAKE = 7, OP_SR2 = 8, OP_WRAP = 9, OP_FETCH = 10, OP_DATA = 11;
  logic [3:0]  st;
  logic [3:0]  op;
  logic [10:0] cnt, sck, last;
  logic        init, in_frame, ram_frame, quad, late, seg_ok;
  assign st    = b_st_q;
  assign op    = b_op_q;
  assign cnt   = 11'(b_cnt_q);
  assign sck   = 11'(b_sck_q);
  assign init  = b_init;
  assign quad  = b_quad_q;
  assign late  = b_late_q;
  assign in_frame  = (st == S_CMD) || (st == S_ADDR) || (st == S_DUMMY) || (st == S_RDATA) ||
                     (st == S_TAIL) || (st == S_WDATA) || (st == S_END);
  logic        in_core;
  assign in_core   = (st == S_PAUSE) || (st == S_LAST) || (st == S_CLOSE);
  assign ram_frame = in_frame && (op == OP_DATA) && d_ram;

  // Last SCK cycle of the segment, and the states each kind of frame has.
  always_comb begin
    last   = 11'd0;
    seg_ok = 1'b1;
    case (st)
      S_CMD:   last = 11'(b_cmd_last);
      S_ADDR: begin
        last   = b_rd_single ? 11'd23 : 11'd5;
        seg_ok = !init;
      end
      S_DUMMY: begin
        last   = 11'd5;
        seg_ok = !init && !b_rd_single && !b_op_wr;
      end
      S_RDATA, S_TAIL: begin
        last   = 11'(b_rd_last);
        seg_ok = (!init || (op == OP_SR2)) && !b_op_wr && ((st == S_RDATA) || (late && (cnt == last)));
      end
      S_WDATA: begin
        last   = 11'(b_wd_last);
        seg_ok = b_op_wr;
      end
      S_END: begin
        last   = 11'd31;
        seg_ok = init || (b_op_wr && (cnt == 11'(b_wd_last) + 11'd1));
      end
      S_WAIT:  seg_ok = ((op == OP_RQ66) || ((op == OP_SR2) && (b_strm_q != 0))) && (32'(b_strm_q) < STARTUP);
      S_PAUSE: seg_ok = !init;
      S_LAST, S_CLOSE: seg_ok = (op == OP_DATA);
      default: ;
    endcase
  end

  // Cycles RAM A has been selected before this one, and SCK pulses it has seen.
  logic [10:0] low, pulses;
  always_comb begin
    low    = 11'd0;
    pulses = 11'd0;
    case (st)
      S_CMD:                begin low = 2 * cnt + sck;          pulses = cnt; end
      S_ADDR:               begin low = 11'd16 + 2 * cnt + sck; pulses = 11'd8 + cnt; end
      S_DUMMY, S_WDATA: begin low = 11'd28 + 2 * cnt + sck; pulses = 11'd14 + cnt; end
      S_END:                begin low = 11'd28 + 2 * cnt;       pulses = 11'd14 + cnt; end
      S_RDATA:              begin low = 11'd40 + 2 * cnt - sck; pulses = 11'd20 + cnt - sck; end
      S_TAIL, S_LAST:   begin low = 11'd55;                 pulses = 11'd27; end
      S_CLOSE:              begin low = 11'd56;                 pulses = 11'd28; end
      default: ;
    endcase
  end

  // Cycles, this one included, until the running frame accepts its request (start-up frames:
  // until the bridge is idle or ready for the next frame).
  logic [10:0] seg_left, own, need;
  always_comb begin
    seg_left = 2 * (last - cnt) + ((sck != 0) ? 11'd1 : 11'd2);
    case (st)
      S_RDATA: seg_left = 2 * (last - cnt) + ((sck != 0) ? 11'd2 : 11'd1);
      S_TAIL, S_END: seg_left = 11'd1;
      default: ;
    endcase
    // The segments after this one.
    need = seg_left;
    case (st)
      S_CMD: begin
        if (init)               need = seg_left + ((op == OP_SR2) ? 11'd17 : 11'd1);
        else if (b_rd_single) need = seg_left + 11'd48 + 11'd63 + 11'(late);
        else if (b_op_wr)     need = seg_left + 11'd12 + 2 * (11'(b_wd_last) + 11'd1) + 11'd1;
        else                    need = seg_left + 11'd12 + 11'd12 + 11'd15 + 11'(late);
      end
      S_ADDR: begin
        if (b_rd_single)      need = seg_left + 11'd63 + 11'(late);
        else if (b_op_wr)     need = seg_left + 2 * (11'(b_wd_last) + 11'd1) + 11'd1;
        else                    need = seg_left + 11'd12 + 11'd15 + 11'(late);
      end
      S_DUMMY:              need = seg_left + 11'd15 + 11'(late);
      S_RDATA:              need = seg_left + 11'(late) + 11'(op == OP_SR2);
      S_TAIL:               need = seg_left + 11'(op == OP_SR2);
      S_WDATA:              need = seg_left + 11'd1;
      default: ;
    endcase
  end

  // The longest frame from the idle state on, with the quad-enable bit as known so far.
  assign own = quad ? 11'd57 : 11'd129;

  // Cycles until the bridge can take the next request, from the start-up on: idle, or paused.
  // Length of a start-up frame, the idle cycle in front of it and the gap behind it included, and of
  // everything that follows it. The second wait comes behind OP_WAKE and starts at a count of one.
  function automatic logic [10:0] frame(input logic [3:0] o);
    case (o)
      OP_RQ66, OP_RQ99, OP_F2: frame = 11'd7;
      OP_F16, OP_WRAP:         frame = 11'd35;
      OP_SR2:                  frame = 11'd36;
      default:                 frame = 11'd19;
    endcase
  endfunction
  localparam logic [10:0] WAIT2 = 11'(STARTUP) - 11'd1;
  logic [10:0] boot, idle_in;
  always_comb begin
    case (op)
      OP_RQ66: boot = 11'd7 + 2 * 11'd19 + 11'd19 + 11'd35 + 11'd7 + 11'd19 + WAIT2 + 11'd36 + 11'd35;
      OP_RQ99: boot = 2 * 11'd19 + 11'd19 + 11'd35 + 11'd7 + 11'd19 + WAIT2 + 11'd36 + 11'd35;
      OP_RS66: boot = 11'd19 + 11'd19 + 11'd35 + 11'd7 + 11'd19 + WAIT2 + 11'd36 + 11'd35;
      OP_RS99: boot = 11'd19 + 11'd35 + 11'd7 + 11'd19 + WAIT2 + 11'd36 + 11'd35;
      OP_F8:   boot = 11'd35 + 11'd7 + 11'd19 + WAIT2 + 11'd36 + 11'd35;
      OP_F16:  boot = 11'd7 + 11'd19 + WAIT2 + 11'd36 + 11'd35;
      OP_F2:   boot = 11'd19 + WAIT2 + 11'd36 + 11'd35;
      OP_WAKE: boot = WAIT2 + 11'd36 + 11'd35;
      OP_SR2:  boot = 11'd35;
      default: boot = 11'd0;
    endcase
    case (st)
      S_WAIT:  idle_in = 11'(STARTUP) - 11'(b_strm_q) + frame(op) + boot;
      S_IDLE:  idle_in = !init ? 11'd0 : frame(op) + boot;
      S_PAUSE: idle_in = 11'd2;               // if the request does not go on with the read
      S_LAST:  idle_in = 11'd3;
      S_CLOSE: idle_in = 11'd2;
      // After the frame of a start-up step the operation already names the next step.
      S_GAP:   idle_in = 11'd1 + (!init ? 11'd0 : ((op == OP_SR2) ? WAIT2 : 11'd0) + frame(op) + boot);
      default: idle_in = need + (init ? 11'd1 + boot : b_op_ram_rd ? 11'd3 : b_op_wr ? 11'd1 : 11'd2);
    endcase
  end

  // --- Bounds ------------------------------------------------------------------------------------------
  // Every data request in front of an instruction request costs a frame and at most three cycles
  // after it.
  localparam logic [10:0] ND = 11'(`FV_ND);
  logic [10:0] d_need, i_need, d_max, i_max;
  assign d_need = (in_frame && (op == OP_DATA)) ? need : idle_in + own;
  assign i_need = (in_frame && (op == OP_FETCH)) ? need :
                  idle_in + own + (ND - 11'(d_since_q) - 11'(in_frame && (op == OP_DATA))) * (own + 11'd3);
  assign d_max  = (quad ? 11'd115 : 11'd259) - 11'(`FV_TIGHT);
  assign i_max  = (11'd1 + ND) * (quad ? 11'd60 : 11'd132) - 11'(`FV_TIGHT);
  localparam logic [10:0] BOOT_MAX = 11'(2 * STARTUP) + 11'd203 - 11'(`FV_TIGHT);

  // The last cycle was a pause at the end of the flash.
  logic end_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) end_q <= 1'b0;
    else         end_q <= (st == S_PAUSE) && (b_strm_q == 0);
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_state:   assert ((st <= S_CLOSE) && seg_ok);
      i_cnt:     assert (!in_frame || (cnt <= last));
      i_sck:     assert ((sck == 0) || ((st == S_RDATA) && (cnt <= last) &&
                                        ((cnt != 0) || (b_op_flash_rd))) ||
                         (st == S_CMD) || (st == S_ADDR) || (st == S_DUMMY) || (st == S_WDATA) ||
                         (st == S_LAST) || ((st == S_TAIL) && b_op_ram_rd));
      i_sck_ram: assert (!((st == S_LAST) || ((st == S_TAIL) && b_op_ram_rd)) || (sck != 0));
      i_quad:    assert (!init || (quad == (op == OP_WRAP)));
      i_op:      assert (op <= OP_DATA);
      i_first:   assert (!p_first_q || ((st == S_WAIT) && (op == OP_RQ66) && (b_strm_q == 0)));
      a_end:     assert (!(end_q && (st == S_RDATA)));
      i_owner_d: assert (!(in_frame && (op == OP_DATA)) || d_held_q);
      i_owner_i: assert (!(in_frame && (op == OP_FETCH)) || i_held_q);
      i_cs0:     assert (uio_out[0] == !((st == S_PAUSE) ||
                         (in_frame && (((op >= OP_F8) && (op <= OP_WRAP)) || b_op_flash_rd))));
      i_cs1:     assert (uio_out[6] == !(ram_frame || (in_frame && (op <= OP_RS99)) ||
                                         (st == S_LAST) || (st == S_CLOSE)));
      i_cs2:     assert (uio_out[7] == !(in_frame && (op <= OP_RS99)));
      i_low:     assert (!(ram_frame || (st == S_LAST) || (st == S_CLOSE)) ||
                         ((11'(p_low1_q) == low) && (11'(p_ck1_q) == pulses)));
      i_low_rst: assert (!(in_frame && (op <= OP_RS99)) ||
                         ((st == S_END) ?
                          ((11'(p_low1_q) == ((op <= OP_RQ99) ? 11'd4 : 11'd16)) &&
                           (11'(p_ck1_q) == ((op <= OP_RQ99) ? 11'd2 : 11'd8))) :
                          ((11'(p_low1_q) == 2 * cnt + sck) && (11'(p_ck1_q) == cnt))));
      i_ram_op:  assert (!(ram_frame && ((st == S_RDATA) || (st == S_TAIL))) || (sck == 0) || (cnt != 0));
      i_since:   assert (!(d_held_q && i_held_q) || (11'(d_since_q) < ND));
      i_owed:    assert ((i_out == 8'(i_xfer_q)) && (d_out == 8'(d_xfer_q)));
      i_sck_alt: assert (!((sck != 0) && p_p_sck));
      i_high:    assert (((p_hi0_q != 0) == p_p_cs0n) && ((p_hi1_q != 0) == p_p_cs1n) && ((p_hi2_q != 0) == p_p_cs2n));
      i_high_id: assert ((st != S_IDLE) || (p_p_cs0n && p_p_cs1n && p_p_cs2n));
      i_idle_i:  assert (i_held_q || ((d_since_q == 0) && (i_wait_q == 0)));
      i_idle_d:  assert (d_held_q || (d_wait_q == 0));
      i_since_m: assert (11'(d_since_q) <= ND);
      i_no_wait: assert (!init || ((d_wait_q == 0) && (i_wait_q == 0) && !in_core));
      i_boot:    assert (!init || (boot_q + idle_in <= BOOT_MAX));
      i_d_rank:  assert (!d_held_q || init || (d_wait_q + d_need <= d_max));
      i_i_rank:  assert (!i_held_q || init || (i_wait_q + i_need <= i_max));
      a_boot:    assert (boot_q <= BOOT_MAX);
      a_d_bound: assert (d_wait_q < d_max);
      a_i_bound: assert (i_wait_q < i_max);
    end
  end

  // --- What the frames say and bring ---------------------------------------------------------------
  // A listener on the pins. It counts the clocks of each frame, takes the command from the first of them, and collects what is
  // on the data lines after each falling edge of SCK (with the late sample option one cycle later). From the bridge it
  // knows only the sample option and whether the flash has its quad-enable bit set.
  logic       fl_sel, ram_sel, rise, fall, fall_q, take, fl_end, ram_end, fl_rsp;
  logic [3:0] sd;
  logic [6:0] ck0_q;                  // clocks of the flash frame, since the last word if one has been answered
  logic       seen_q;                 // this flash frame has answered a request
  logic [7:0] cmd0_q, cmd1_q;         // SD0 in the first eight clocks of the frame, flash and RAM
  logic [7:0] nib1_q;                 // all four lines in the first two clocks of a RAM frame
  logic       ones0_q, late1_q;       // all four lines high in every clock; the same from the ninth clock on
  logic [2:0] fr0_q, fr1_q;           // frames before this one: flash (up to 6), RAM (up to 4)
  logic [31:0] r1_q, r4_q;            // the last 32 bits taken from SD1, and from all four lines
  logic       quad_rsp;
  logic [31:0] got, word;

  assign sd       = {uio_out[5], uio_out[4], uio_out[2], uio_out[1]};
  assign fl_sel   = !uio_out[0];
  assign ram_sel  = !uio_out[6];
  assign rise     = uio_out[3] && !p_p_sck;
  assign fall     = !uio_out[3] && p_p_sck;
  assign take     = late ? fall_q : fall;
  assign fl_end   = !fl_sel && !p_p_cs0n;
  assign ram_end  = !ram_sel && !p_p_cs1n;
  assign fl_rsp   = i_rsp_valid || (d_rsp_valid && !d_pay_q[61]);
  assign quad_rsp = quad || (d_rsp_valid && d_pay_q[61]);
  assign got      = quad_rsp ? r4_q : r1_q;
  assign word     = {got[7:0], got[15:8], got[23:16], got[31:24]};     // the byte that came first is the lowest

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fall_q  <= 1'b0;
      ck0_q   <= '0;
      seen_q  <= 1'b0;
      cmd0_q  <= '0;
      cmd1_q  <= '0;
      nib1_q  <= '0;
      ones0_q <= 1'b1;
      late1_q <= 1'b1;
      fr0_q   <= '0;
      fr1_q   <= '0;
      r1_q    <= '0;
      r4_q    <= '0;
    end else begin
      fall_q <= fall;
      if (!fl_sel) begin
        ck0_q   <= '0;
        seen_q  <= 1'b0;
        cmd0_q  <= '0;
        ones0_q <= 1'b1;
        late1_q <= 1'b1;
      end else begin
        ck0_q  <= (fl_rsp ? 7'd0 : ck0_q) + 7'(rise);
        seen_q <= seen_q || fl_rsp;
        if (rise && !seen_q && (ck0_q < 7'd8)) cmd0_q <= {cmd0_q[6:0], sd[0]};
        if (rise && (sd != 4'hF)) ones0_q <= 1'b0;
        if (rise && (sd != 4'hF) && (ck0_q >= 7'd8)) late1_q <= 1'b0;
      end
      if (!ram_sel) begin
        cmd1_q <= '0;
        nib1_q <= '0;
      end else if (rise) begin
        if (p_ck1_q < 6'd8) cmd1_q <= {cmd1_q[6:0], sd[0]};
        if (p_ck1_q < 6'd2) nib1_q <= {nib1_q[3:0], sd};
      end
      if (fl_end  && (fr0_q != 3'd6)) fr0_q <= fr0_q + 3'd1;
      if (ram_end && (fr1_q != 3'd4)) fr1_q <= fr1_q + 3'd1;
      if (take) begin
        r1_q <= {r1_q[30:0], uio_in[2]};
        r4_q <= {r4_q[27:0], uio_in[5], uio_in[4], uio_in[2], uio_in[1]};
      end
    end
  end

  // Clocks with write data: two for each byte. No claim for strobes that no store of the core has.
  logic [5:0] wr_clocks;
  always_comb begin
    case (d_pay_q[35:32])
      4'b0001, 4'b0010, 4'b0100, 4'b1000: wr_clocks = 6'd2;
      4'b0011, 4'b1100:                   wr_clocks = 6'd4;
      4'b1111:                            wr_clocks = 6'd8;
      default:                            wr_clocks = 6'd0;
    endcase
  end

  logic fl_read_ok, fl_frame_ok, ram_frame_ok;
  assign fl_read_ok = seen_q && (ck0_q == 7'd0) && (cmd0_q == (quad ? 8'hEB : 8'h03));
  always_comb begin
    case (fr0_q)
      3'd0:    fl_frame_ok = (ck0_q == 7'd8)  && (cmd0_q == 8'hFF);
      3'd1:    fl_frame_ok = (ck0_q == 7'd16) && (cmd0_q == 8'hFF) && late1_q;
      3'd2:    fl_frame_ok = (ck0_q == 7'd2)  && ones0_q;
      3'd3:    fl_frame_ok = (ck0_q == 7'd8)  && (cmd0_q == 8'hAB);
      3'd4:    fl_frame_ok = (ck0_q == 7'd15) && (cmd0_q == 8'h35) && (quad == r1_q[1]);   // the last bit needs no clock behind it
      3'd5:    fl_frame_ok = quad ? ((ck0_q == 7'd16) && (cmd0_q == 8'h77) && late1_q) : fl_read_ok;
      default: fl_frame_ok = fl_read_ok;
    endcase
    case (fr1_q)
      3'd0:    ram_frame_ok = (p_ck1_q == 6'd2) && (nib1_q == 8'h66);
      3'd1:    ram_frame_ok = (p_ck1_q == 6'd2) && (nib1_q == 8'h99);
      3'd2:    ram_frame_ok = (p_ck1_q == 6'd8) && (cmd1_q == 8'h66);
      3'd3:    ram_frame_ok = (p_ck1_q == 6'd8) && (cmd1_q == 8'h99);
      default: ram_frame_ok = (d_rsp_valid && d_pay_q[61] && d_pay_q[36]) ?
                              ((cmd1_q == 8'h38) && ((wr_clocks == 6'd0) || (p_ck1_q == 6'd14 + wr_clocks))) :
                              ((cmd1_q == 8'hEB) && (p_ck1_q == 6'd28));
    endcase
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      a_fl_frame:  assert (!fl_end || fl_frame_ok);
      a_fl_word:   assert (!fl_rsp || (fl_sel && (cmd0_q == (quad ? 8'hEB : 8'h03)) &&
                                       (ck0_q == (seen_q ? (quad ? 7'd8 : 7'd32) : (quad ? 7'd27 : 7'd63)))));
      a_ram_frame: assert (!ram_end || ram_frame_ok);
      a_ram_word:  assert (!(d_rsp_valid && d_pay_q[61] && !d_pay_q[36]) ||
                           (ram_sel && (cmd1_q == 8'hEB) && (p_ck1_q == 6'd27 + 6'(late))));
      a_rdata_i:   assert (!i_rsp_valid || (rsp_rdata == word));
      a_rdata_d:   assert (!(d_rsp_valid && !d_pay_q[36]) || (rsp_rdata == word));
    end
  end

  // Where the listener is, seen from the state of the bridge.
  logic        fl_frame, single;
  logic [7:0]  cb;
  logic [10:0] fl_ck, base, bits, m;
  logic [2:0]  fx0, fx1, idx0, idx1;
  logic [31:0] r_now, r_old;
  assign single   = b_rd_single;
  assign fl_frame = in_frame && (((op >= OP_F8) && (op <= OP_WRAP)) || b_op_flash_rd);
  assign fx0      = (fl_end  && (fr0_q != 3'd6)) ? fr0_q + 3'd1 : fr0_q;
  assign fx1      = (ram_end && (fr1_q != 3'd4)) ? fr1_q + 3'd1 : fr1_q;
  always_comb begin
    case (op)
      OP_RQ66, OP_RS66:     cb = 8'h66;
      OP_RQ99, OP_RS99:     cb = 8'h99;
      OP_F8, OP_F16, OP_F2: cb = 8'hFF;
      OP_WAKE:              cb = 8'hAB;
      OP_SR2:               cb = 8'h35;
      OP_WRAP:              cb = 8'h77;
      default:              cb = b_op_wr ? 8'h38 : (b_op_flash_rd && !quad) ? 8'h03 : 8'hEB;
    endcase
    idx0 = (op <= OP_F8) ? 3'd0 : 3'(op - OP_F8);
    idx1 = (op <= OP_RS99) ? 3'(op) : 3'd4;
    base = seen_q ? 11'd1 : (op == OP_SR2) ? 11'd8 : single ? 11'd32 : 11'd20;
    case (st)
      S_CMD:           fl_ck = cnt;
      S_ADDR:          fl_ck = 11'd8 + cnt;
      S_DUMMY:         fl_ck = 11'd14 + cnt;
      S_RDATA, S_TAIL: fl_ck = base + cnt - sck;
      default:         fl_ck = (op == OP_SR2) ? 11'd15 : 11'(b_cmd_last) + 11'd1;     // S_END
    endcase
    // Bits of the running word received so far, and the ones of the byte that is being received.
    bits  = (late && (st == S_RDATA) && (sck != 0) && (cnt != 0)) ? cnt - 11'd1 : cnt;
    bits  = single ? bits : 11'd4 * bits;
    m     = ((bits - 11'd1) & 11'd7) + 11'd1;
    r_now = single ? r1_q : r4_q;
    r_old = r_now >> m;
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      i_l_ck0:   assert (!fl_frame || (11'(ck0_q) == fl_ck));
      i_l_seen:  assert (!(fl_frame && seen_q) || ((op >= OP_FETCH) && ((st == S_RDATA) || (st == S_TAIL))));
      i_l_pause: assert ((st != S_PAUSE) || ((cmd0_q == (quad ? 8'hEB : 8'h03)) && (fl_rsp || (seen_q && (ck0_q == 7'd0)))));
      i_l_rsp:   assert (!fl_rsp || (st == S_PAUSE));
      i_l_cmd0:  assert (!fl_frame || (cmd0_q == ((st == S_CMD) ? ((cnt >= 11'd8) ? cb : (cb >> (11'd8 - cnt))) :
                                                  (op == OP_F2) ? 8'h03 : cb)));
      i_l_ones:  assert (!fl_frame || (((op != OP_F2) || ones0_q) && (((op != OP_F16) && (op != OP_WRAP)) || late1_q)));
      i_l_sd:    assert ((st != S_CMD) || (sd == (((op == OP_RQ66) || (op == OP_RQ99)) ? (cnt[0] ? cb[3:0] : cb[7:4]) :
                                                  {3'b111, cnt[3] || cb[3'd7 - cnt[2:0]]})));
      i_l_cmd1:  assert (!(ram_frame || (in_frame && ((op == OP_RS66) || (op == OP_RS99)))) ||
                         (cmd1_q == (((st == S_CMD) && (cnt < 11'd8)) ? (cb >> (11'd8 - cnt)) : cb)));
      i_l_cmdr:  assert (!((st == S_LAST) || (st == S_CLOSE)) || (cmd1_q == 8'hEB));
      i_l_nib1:  assert (!(in_frame && ((op == OP_RQ66) || (op == OP_RQ99))) ||
                         (nib1_q == (((st == S_CMD) && (cnt < 11'd2)) ? (cb >> (11'd8 - 11'd4 * cnt)) : cb)));
      i_l_fr0:   assert (init ? (fx0 == idx0) : ((fx0 == 3'd6) || ((fx0 == 3'd5) && !quad)));
      i_l_fr1:   assert (fx1 == idx1);
      i_l_fall:  assert (!(fall_q && p_p_sck));
      i_l_low:   assert (!((st == S_RDATA) && (sck == 0)) || p_p_sck);
      i_l_late:  assert (!late || !(((st == S_RDATA) && (sck != 0) && (cnt != 0)) || (st == S_TAIL)) || fall_q);
      i_l_tail:  assert ((st != S_TAIL) || !p_p_sck);
      i_l_byte:  assert (!(((st == S_RDATA) || (st == S_TAIL)) && (bits != 0)) ||
                         (((rsp_rdata[31:24] ^ r_now[7:0]) & ~(8'hFF << m)) == 8'h00));
      i_l_old:   assert (!((st == S_RDATA) || (st == S_TAIL)) ||
                         (((bits <= 11'd8)  || (rsp_rdata[23:16] == r_old[7:0])) &&
                          ((bits <= 11'd16) || (rsp_rdata[15:8]  == r_old[15:8])) &&
                          ((bits <= 11'd24) || (rsp_rdata[7:0]   == r_old[23:16]))));
      i_l_sr2:   assert (!((st == S_END) && (op == OP_SR2)) || (!take && (rsp_rdata[31:24] == r1_q[7:0])));
    end
  end

`ifdef FV_COVER
  // Reachability of the things the assertions talk about.
  always @(posedge clk_i) begin
    if (rst_ni) begin
      c_i_quad:  cover (i_rsp_valid && quad);
      c_i_bit:   cover (i_rsp_valid && !quad);
      c_open:    cover (fl_rsp && seen_q);                                 // an open read that goes on
      c_rd_quad: cover (d_rsp_valid && !d_pay_q[36] && d_pay_q[61] && quad);
      c_rd_bit:  cover (d_rsp_valid && !d_pay_q[36] && d_pay_q[61] && !quad);
      c_wr_quad: cover (d_rsp_valid && d_pay_q[36] && d_pay_q[61] && quad);
      c_wr_bit:  cover (d_rsp_valid && d_pay_q[36] && d_pay_q[61] && !quad);
    end
  end
`endif

  logic unused;
  assign unused = &{1'b0, i_out, d_out, d_pay_q[60:37], d_pay_q[31:0]};
endmodule
