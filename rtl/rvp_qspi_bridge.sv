// rvp_qspi_bridge: serial-memory bridge of TINY (docs/spec.md section 10.2).
//
// One serial port (flash on CS0, RAM A on CS1, RAM B on CS2 of the Tiny Tapeout QSPI Pmod) is
// shared between the instruction interface and the data interface of rvp_core. The wrapper
// rvp_tiny_sys decodes the regions; this block sees only requests the serial memories serve:
// instruction reads of the flash, data reads of the flash, data reads and writes of RAM A.
//
// A transaction, once started, runs to its end; between transactions a data request goes
// first. Sequential reads of the flash, from either side, continue the open read command.
//
// How it keeps the flop count low:
//   - A request is transferred (req_ready) in the last cycle of its serial transaction. Until
//     then rule P2 makes the core hold address, strobes and write data, so none of them is
//     stored here, and at most one response per interface is ever owed.
//   - One 32-bit shift register receives every read and is the response data of both sides.
//   - One 22-bit register is the word address of the transaction, then the address of the next
//     word of the open flash read, and before that the counter of the start-up waits.
//
// SCK is clk_i divided by two. Every pad output and output enable is a flop.

module rvp_qspi_bridge #(
  parameter int unsigned CLK_HZ         = 25_000_000,  // highest clock frequency intended
  parameter int unsigned STARTUP_CYCLES = 0            // 0: 150 us at CLK_HZ; else as given
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Read-sample option, taken at the end of the first start-up wait: 0 samples a read bit one clock
  // period after the SCK edge that launches it, 1 samples two periods after it.
  input  logic        cfg_late_i,

  // instruction side: reads of the flash region (section 4.3; no error is ever returned)
  input  logic        i_req_valid_i,
  output logic        i_req_ready_o,
  input  logic [23:2] i_req_addr_i,
  output logic        i_rsp_valid_o,

  // data side: flash reads, RAM A reads and writes (section 4.4; no error is ever returned)
  input  logic        d_req_valid_i,
  output logic        d_req_ready_o,
  input  logic        d_req_ram_i,        // 1 RAM A, 0 flash
  input  logic [23:0] d_req_addr_i,
  input  logic        d_req_we_i,         // RAM only; a flash request is served as a read
  input  logic [3:0]  d_req_strb_i,
  input  logic [31:0] d_req_wdata_i,
  output logic        d_rsp_valid_o,

  // response data of both sides, meaningful with either rsp_valid
  output logic [31:0] rsp_rdata_o,

  // pins: [0] CS0 flash, [1] SD0, [2] SD1, [3] SCK, [4] SD2, [5] SD3, [6] CS1, [7] CS2
  input  logic [7:0]  uio_in_i,
  output logic [7:0]  uio_out_o,
  output logic [7:0]  uio_oe_o
);

  localparam int unsigned WAIT_CYCLES =
      (STARTUP_CYCLES != 0) ? STARTUP_CYCLES : ((CLK_HZ / 1000) * 150 + 999) / 1000;

  if (WAIT_CYCLES < 2 || WAIT_CYCLES > 4_000_000) begin : g_bad_wait
    $error("rvp_qspi_bridge: the start-up wait must be 2 to 4000000 cycles");
  end

  localparam logic [21:0] WAIT_LAST = 22'(WAIT_CYCLES - 1);

  // --- State ------------------------------------------------------------------------------------
  localparam logic [3:0] S_WAIT  = 4'd0;   // start-up waits, all chip selects high
  localparam logic [3:0] S_IDLE  = 4'd1;   // all chip selects high, lines driven high
  localparam logic [3:0] S_PAUSE = 4'd2;   // flash read open, SCK low, flash drives the last bit
  localparam logic [3:0] S_CMD   = 4'd3;   // command byte
  localparam logic [3:0] S_ADDR  = 4'd4;   // 24 address bits
  localparam logic [3:0] S_DUMMY = 4'd5;   // quad reads: six SCK cycles before the data
  localparam logic [3:0] S_RDATA = 4'd6;   // read data
  localparam logic [3:0] S_TAIL  = 4'd7;   // late sampling only: the cycle of the last sample
  localparam logic [3:0] S_WDATA = 4'd8;   // write data
  localparam logic [3:0] S_END   = 4'd9;   // SCK low, chip select still low
  localparam logic [3:0] S_GAP   = 4'd10;  // chip select high, lines released
  localparam logic [3:0] S_LAST  = 4'd11;  // RAM read: the SCK pulse that completes the last byte
  localparam logic [3:0] S_CLOSE = 4'd12;  // RAM read: SCK low, chip select still low

  // What the running transaction is. 0 to 9 are the start-up frames in their order. Another project
  // on the board may have left the memories in any of their modes, and a reset of this chip does not
  // reset them. The frames 4 to 7 end every mode of the flash in which it would not understand the
  // frame after them; docs/bridge.md section 8 says what each of them does in the other modes.
  localparam logic [3:0] OP_RQ66  = 4'd0;   // both RAMs, quad framing, reset enable
  localparam logic [3:0] OP_RQ99  = 4'd1;   // both RAMs, quad framing, reset
  localparam logic [3:0] OP_RS66  = 4'd2;   // both RAMs, SPI framing, reset enable
  localparam logic [3:0] OP_RS99  = 4'd3;   // both RAMs, SPI framing, reset
  localparam logic [3:0] OP_F8    = 4'd4;   // flash, 8 clocks with all lines high: ends continuous EBh
  localparam logic [3:0] OP_F16   = 4'd5;   // flash, 16 clocks: ends continuous BBh
  localparam logic [3:0] OP_F2    = 4'd6;   // flash, 2 clocks, FFh in quad framing: ends QPI mode
  localparam logic [3:0] OP_WAKE  = 4'd7;   // flash, ABh: ends power-down; the second wait follows
  localparam logic [3:0] OP_SR2   = 4'd8;   // flash, read status register 2
  localparam logic [3:0] OP_WRAP  = 4'd9;   // flash with quad enable, 77h and ones: ends burst wrap
  localparam logic [3:0] OP_FETCH = 4'd10;  // instruction read
  localparam logic [3:0] OP_DATA  = 4'd11;  // data read or write

  logic [3:0]  st_q, st_d;
  logic [3:0]  op_q, op_d;
  logic [4:0]  cnt_q, cnt_d;          // SCK cycle within the segment
  logic [21:0] strm_q, strm_d;        // word address (see the header)
  logic [31:0] sh_q;
  logic        quad_q, quad_d;        // the flash has its quad-enable bit set
  logic        late_q, late_d;
  logic        sck_q, sck_d;
  logic [3:0]  sd_q, sd_d;
  logic        cs0_nq, cs1_nq, cs2_nq, cs0_nd, cs1_nd, cs2_nd;
  logic        oe_ctl_q, oe_sd0_q, oe_sd1_q, oe_sd23_q, oe_sd0_d, oe_sd1_d, oe_sd23_d;
  logic        i_rsp_valid_q, d_rsp_valid_q;

  // --- Next state --------------------------------------------------------------------------------
  logic       init, op_flash_rd, op_ram_rd, op_wr, rd_single, strm_zero;
  logic       i_done, d_done;
  logic [4:0] cmd_last, rd_last, wd_last;

  assign init        = (op_q != OP_FETCH) && (op_q != OP_DATA);
  // Start-up: the first cycle after reset. Afterwards: the open read stands at the end of the flash.
  assign strm_zero   = (strm_q == '0);
  // a read of the flash on behalf of the core
  assign op_flash_rd = (op_q == OP_FETCH) || ((op_q == OP_DATA) && !d_req_ram_i);
  assign op_ram_rd   = (op_q == OP_DATA) && d_req_ram_i && !d_req_we_i;
  assign op_wr       = (op_q == OP_DATA) && d_req_ram_i && d_req_we_i;
  // read data arrives one bit per SCK cycle on SD1
  assign rd_single   = (op_q == OP_SR2) || (op_flash_rd && !quad_q);

  // The wrap command has its 24 dummy bits and 8 wrap bits on four lines: 8 more clocks, all ones.
  assign cmd_last = ((op_q == OP_RQ66) || (op_q == OP_RQ99) || (op_q == OP_F2)) ? 5'd1 :
                    ((op_q == OP_F16) || (op_q == OP_WRAP)) ? 5'd15 : 5'd7;
  assign rd_last  = (rd_single && (op_q != OP_SR2)) ? 5'd31 : 5'd7;
  assign wd_last  = (d_req_strb_i == 4'b1111) ? 5'd7 :
                    (((d_req_strb_i[1:0] == 2'b11) || (d_req_strb_i[3:2] == 2'b11)) ? 5'd3 : 5'd1);

  always_comb begin
    st_d   = st_q;
    op_d   = op_q;
    cnt_d  = cnt_q;
    strm_d = strm_q;
    quad_d = quad_q;
    late_d = late_q;
    sck_d  = 1'b0;
    i_done = 1'b0;
    d_done = 1'b0;

    case (st_q)
      S_WAIT: begin
        strm_d = strm_q + 22'd1;
        if (strm_q == WAIT_LAST) begin
          st_d = S_IDLE;
          if (op_q == OP_RQ66) late_d = cfg_late_i;
        end
      end

      S_IDLE: begin
        cnt_d = 5'd0;
        if (init) begin
          st_d = S_CMD;
        end else if (d_req_valid_i) begin
          op_d   = OP_DATA;
          st_d   = S_CMD;
          strm_d = d_req_addr_i[23:2];
        end else if (i_req_valid_i) begin
          op_d   = OP_FETCH;
          st_d   = S_CMD;
          strm_d = i_req_addr_i;
        end
      end

      S_PAUSE: begin
        cnt_d = 5'd0;
        if (d_req_valid_i) begin
          if (!d_req_ram_i && (d_req_addr_i[23:2] == strm_q) && !strm_zero) begin
            op_d  = OP_DATA;
            st_d  = S_RDATA;
            sck_d = 1'b1;
          end else begin
            st_d = S_GAP;
          end
        end else if (i_req_valid_i) begin
          if ((i_req_addr_i == strm_q) && !strm_zero) begin
            op_d  = OP_FETCH;
            st_d  = S_RDATA;
            sck_d = 1'b1;
          end else begin
            st_d = S_GAP;
          end
        end
      end

      S_CMD: begin
        sck_d = !sck_q;
        if (sck_q) begin
          cnt_d = cnt_q + 5'd1;
          if (cnt_q == cmd_last) begin
            cnt_d = 5'd0;
            if (op_q == OP_SR2)  st_d = S_RDATA;
            else if (init)       st_d = S_END;
            else                 st_d = S_ADDR;
          end
        end
      end

      S_ADDR: begin
        sck_d = !sck_q;
        if (sck_q) begin
          cnt_d = cnt_q + 5'd1;
          if (cnt_q == (rd_single ? 5'd23 : 5'd5)) begin
            cnt_d = 5'd0;
            if (rd_single)   st_d = S_RDATA;
            else if (op_wr)  st_d = S_WDATA;
            else             st_d = S_DUMMY;
          end
        end
      end

      S_DUMMY: begin
        sck_d = !sck_q;
        if (sck_q) begin
          cnt_d = cnt_q + 5'd1;
          if (cnt_q == 5'd5) begin
            cnt_d = 5'd0;
            st_d  = S_RDATA;
          end
        end
      end

      S_RDATA: begin
        // SCK low: the bit launched by the last falling edge is on the lines. SCK high: the
        // next bit is being requested. The last bit needs no further SCK edge from the bridge's
        // side. The flash gets none, so that the read can go on later. The RAM gets the pulse
        // that completes the byte: its data sheet shows no read that ends in the middle of one.
        if (!sck_q) begin
          if (cnt_q == rd_last) begin
            sck_d = op_ram_rd;
            if (late_q) begin
              st_d = S_TAIL;
            end else begin
              if (op_q == OP_SR2)    st_d = S_END;
              else if (op_flash_rd)  st_d = S_PAUSE;
              else                   st_d = S_LAST;
              i_done = (op_q == OP_FETCH);
              d_done = (op_q == OP_DATA);
            end
          end else begin
            sck_d = 1'b1;
            cnt_d = cnt_q + 5'd1;
          end
        end
      end

      S_TAIL: begin
        if (op_q == OP_SR2)    st_d = S_END;
        else if (op_flash_rd)  st_d = S_PAUSE;
        else                   st_d = S_CLOSE;
        i_done = (op_q == OP_FETCH);
        d_done = (op_q == OP_DATA);
      end

      S_WDATA: begin
        sck_d = !sck_q;
        if (sck_q) begin
          cnt_d = cnt_q + 5'd1;
          if (cnt_q == wd_last) st_d = S_END;
        end
      end

      S_END: begin
        st_d = S_GAP;
        if (init) op_d = op_q + 4'd1;
        if (op_q == OP_SR2) begin
          quad_d = sh_q[25];                         // bit 1 of status register 2
          if (!sh_q[25]) op_d = OP_FETCH;            // 77h needs quad enable, and 03h does not wrap
        end
        d_done = (op_q == OP_DATA);                  // a write ends here
      end

      // The request has been transferred: from here on the data interface shows another one.
      S_LAST:  st_d = S_CLOSE;
      S_CLOSE: st_d = S_GAP;

      S_GAP: begin
        st_d = S_IDLE;
        // Behind the wake-up frame: 3 us until the flash listens, for which the long wait is taken again.
        if (op_q == OP_SR2) begin
          st_d   = S_WAIT;
          strm_d = 22'd1;
        end
      end

      default: st_d = S_IDLE;
    endcase

    if ((i_done || d_done) && op_flash_rd) strm_d = strm_q + 22'd1;

  end

  assign i_req_ready_o = i_done;
  assign d_req_ready_o = d_done;

  // --- Read data ---------------------------------------------------------------------------------
  // Bytes arrive lowest address first, most significant bit first. The top byte is assembled
  // in place; with the first bit of each byte the bytes already received move down one lane.
  logic smp, smp_first;

  always_comb begin
    if (!late_q) begin
      smp       = (st_q == S_RDATA) && !sck_q;
      smp_first = rd_single ? (cnt_q[2:0] == 3'd0) : !cnt_q[0];
    end else begin
      smp       = ((st_q == S_RDATA) && sck_q && (cnt_q != 5'd0)) || (st_q == S_TAIL);
      smp_first = (st_q != S_TAIL) && (rd_single ? (cnt_q[2:0] == 3'd1) : cnt_q[0]);
    end
  end

  // --- Pad values, as functions of the next state so that every pad is a flop -------------------
  logic        ramrst_d, flashrd_d, flash_d, single_d, wr_d, act_d;
  logic [7:0]  cmd_d;
  logic [23:0] a24;
  logic [3:0]  a_nib, wr_nib;
  logic        a_bit;
  logic [1:0]  wr_lane;
  logic [7:0]  wr_byte;

  assign ramrst_d  = (op_d <= OP_RS99);
  assign flashrd_d = (op_d == OP_FETCH) || ((op_d == OP_DATA) && !d_req_ram_i);
  assign flash_d   = ((op_d >= OP_F8) && (op_d <= OP_WRAP)) || flashrd_d;
  assign single_d  = (op_d == OP_SR2) || (flashrd_d && !quad_q);
  assign wr_d      = (op_d == OP_DATA) && d_req_ram_i && d_req_we_i;
  assign act_d     = (st_d == S_CMD) || (st_d == S_ADDR) || (st_d == S_DUMMY) || (st_d == S_RDATA) ||
                     (st_d == S_TAIL) || (st_d == S_WDATA) || (st_d == S_END);

  always_comb begin
    case (op_d)
      OP_RQ66, OP_RS66: cmd_d = 8'h66;
      OP_RQ99, OP_RS99: cmd_d = 8'h99;
      OP_F8, OP_F16, OP_F2: cmd_d = 8'hFF;
      OP_WAKE:          cmd_d = 8'hAB;
      OP_SR2:           cmd_d = 8'h35;
      OP_WRAP:          cmd_d = 8'h77;
      default: begin    // OP_FETCH, OP_DATA
        if (wr_d)                         cmd_d = 8'h38;
        else if (flashrd_d && !quad_q)    cmd_d = 8'h03;
        else                              cmd_d = 8'hEB;
      end
    endcase
  end

  // Reads start at the word, writes at the first byte written.
  assign a24     = {strm_q, wr_d ? d_req_addr_i[1:0] : 2'b00};
  assign a_nib   = 4'(a24 >> {3'd5 - cnt_d[2:0], 2'b00});   // quad: most significant first
  assign a_bit   = 1'(a24 >> (5'd23 - cnt_d));              // single: most significant first
  // Write data: the byte at the lowest address first, its high half first.
  assign wr_lane = d_req_addr_i[1:0] + cnt_d[2:1];
  assign wr_byte = 8'(d_req_wdata_i >> {wr_lane, 3'b000});
  assign wr_nib  = cnt_d[0] ? wr_byte[3:0] : wr_byte[7:4];

  always_comb begin
    case (st_d)
      S_WAIT:  sd_d = 4'h0;
      S_CMD: begin
        if ((op_d == OP_RQ66) || (op_d == OP_RQ99)) sd_d = cnt_d[0] ? cmd_d[3:0] : cmd_d[7:4];
        else                                        sd_d = {3'b111, cnt_d[3] || cmd_d[3'd7 - cnt_d[2:0]]};
      end
      S_ADDR:  sd_d = single_d ? {3'b111, a_bit} : a_nib;
      S_WDATA: sd_d = wr_nib;
      default: sd_d = 4'hF;
    endcase
  end

  // Output enables of the data lines. In a single-bit read SD0, SD2 and SD3 stay driven high
  // (SD2 and SD3 are /WP and /HOLD of a flash without the quad-enable bit); SD1 is the input.
  // A flash that the start-up finds in a continuous read may take the ones as the end of an address and
  // send data right behind them: after 8 clocks on all lines (EBh in QPI mode), after 16 on SD0 and SD1 (BBh).
  logic quiet0, quiet23;
  assign quiet0  = (op_q == OP_F8) || (op_q == OP_F16);
  assign quiet23 = (op_q == OP_F8);

  always_comb begin
    oe_sd0_d  = 1'b0;
    oe_sd1_d  = 1'b0;
    oe_sd23_d = 1'b0;
    case (st_d)
      S_WAIT: begin                        // not in the cycle in which the chip selects go high
        oe_sd0_d  = !strm_zero;
        oe_sd1_d  = !strm_zero;
        oe_sd23_d = !strm_zero;
      end
      S_IDLE, S_CMD, S_ADDR, S_WDATA: begin
        oe_sd0_d  = 1'b1;
        oe_sd1_d  = 1'b1;
        oe_sd23_d = 1'b1;
      end
      S_DUMMY: begin                       // the flash wants a mode byte, the RAM nothing
        oe_sd0_d  = flash_d && (cnt_d < 5'd2);
        oe_sd1_d  = flash_d && (cnt_d < 5'd2);
        oe_sd23_d = flash_d && (cnt_d < 5'd2);
      end
      S_RDATA, S_TAIL: begin
        oe_sd0_d  = single_d;
        oe_sd23_d = single_d;
      end
      S_PAUSE: begin
        oe_sd0_d  = !quad_q;
        oe_sd23_d = !quad_q;
      end
      S_END: begin
        oe_sd0_d  = !quiet0;
        oe_sd23_d = !quiet23;
      end
      S_GAP: begin
        // The lines are released for one cycle of turnaround, except the ones that no memory has
        // driven: they stay high while the chip select rises (SD3 is /HOLD in a single-bit read).
        oe_sd0_d  = ((st_q == S_END) && !quiet0) || ((st_q == S_PAUSE) && !quad_q);
        oe_sd23_d = ((st_q == S_END) && !quiet23) || ((st_q == S_PAUSE) && !quad_q);
      end
      default: begin                       // S_LAST, S_CLOSE: the RAM drives
        oe_sd0_d  = 1'b0;
      end
    endcase
  end

  assign cs0_nd = !((st_d == S_PAUSE) || (act_d && flash_d));
  assign cs1_nd = !((act_d && (ramrst_d || ((op_d == OP_DATA) && d_req_ram_i))) ||
                    (st_d == S_LAST) || (st_d == S_CLOSE));
  assign cs2_nd = !(act_d && ramrst_d);

  // --- Flops -------------------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q          <= S_WAIT;
      op_q          <= OP_RQ66;
      cnt_q         <= '0;
      strm_q        <= '0;
      sh_q          <= '0;
      quad_q        <= 1'b0;
      late_q        <= 1'b0;
      sck_q         <= 1'b0;
      sd_q          <= '0;
      cs0_nq        <= 1'b1;
      cs1_nq        <= 1'b1;
      cs2_nq        <= 1'b1;
      oe_ctl_q      <= 1'b0;
      oe_sd0_q      <= 1'b0;
      oe_sd1_q      <= 1'b0;
      oe_sd23_q     <= 1'b0;
      i_rsp_valid_q <= 1'b0;
      d_rsp_valid_q <= 1'b0;
    end else begin
      st_q          <= st_d;
      op_q          <= op_d;
      cnt_q         <= cnt_d;
      strm_q        <= strm_d;
      quad_q        <= quad_d;
      late_q        <= late_d;
      sck_q         <= sck_d;
      sd_q          <= sd_d;
      cs0_nq        <= cs0_nd;
      cs1_nq        <= cs1_nd;
      cs2_nq        <= cs2_nd;
      oe_ctl_q      <= 1'b1;
      oe_sd0_q      <= oe_sd0_d;
      oe_sd1_q      <= oe_sd1_d;
      oe_sd23_q     <= oe_sd23_d;
      i_rsp_valid_q <= i_done && i_req_valid_i;
      d_rsp_valid_q <= d_done && d_req_valid_i;
      if (smp) begin
        if (smp_first) sh_q[23:0] <= sh_q[31:8];
        if (rd_single) sh_q[31:24] <= {sh_q[30:24], uio_in_i[2]};
        else           sh_q[31:24] <= {sh_q[27:24], uio_in_i[5], uio_in_i[4], uio_in_i[2], uio_in_i[1]};
      end
    end
  end

  assign i_rsp_valid_o = i_rsp_valid_q;
  assign d_rsp_valid_o = d_rsp_valid_q;
  assign rsp_rdata_o   = sh_q;

  assign uio_out_o = {cs2_nq, cs1_nq, sd_q[3], sd_q[2], sck_q, sd_q[1], sd_q[0], cs0_nq};
  assign uio_oe_o  = {oe_ctl_q, oe_ctl_q, oe_sd23_q, oe_sd23_q, oe_ctl_q, oe_sd1_q, oe_sd0_q, oe_ctl_q};

  // The chip-select and SCK pins are never read.
  logic unused;
  assign unused = &{1'b0, uio_in_i[7:6], uio_in_i[3], uio_in_i[0]};

endmodule
