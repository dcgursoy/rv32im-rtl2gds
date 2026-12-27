// Unit test of rvp_qspi_bridge: random requests on both interfaces, the flash and RAM models of
// tb/models on the pins, resets at random points. Checked: every word read (against the address for
// the flash, against a copy of all writes for the RAM), exactly one response in the cycle after each
// transfer, the longest wait of a data request (docs/bridge.md section 10), the pin rules, and what
// the memory models check. After a reset in the middle of a RAM write each byte of that word may be
// old or new; every other word must be untouched.

module bridge_tb #(
  parameter bit          LATE        = 1'b0,
  parameter bit          QUAD        = 1'b1,
  parameter int          FLASH_START = 1,     // state of the flash at every start (START_STATE of the model)
  parameter bit          FLASH_WRAP  = 1'b0,  // 1: burst wrap (77h) left on in the flash, 8 bytes
  parameter int          RAM_START   = 1,     // state of the RAMs at the first start
  parameter int unsigned DELAY_NS    = 5,     // each way between a pad and a memory
  parameter int unsigned REQUESTS    = 3000,
  parameter int unsigned RESETS      = 12
);
  timeunit 1ns;
  timeprecision 1ps;

  localparam int WAIT_MAX = QUAD ? 115 : 259;

  logic clk = 1'b0, rst_n = 1'b0;
  always #20 clk = !clk;

  logic        i_valid = 1'b0, i_ready, i_rsp, d_valid = 1'b0, d_ready, d_rsp, d_ram = 1'b0, d_we = 1'b0;
  logic [23:2] i_addr = '0;
  logic [23:0] d_addr = '0;
  logic [3:0]  d_strb = '0;
  logic [31:0] d_wdata = '0, rdata;
  logic [7:0]  uio_in, uio_out, uio_oe;

  rvp_qspi_bridge #(.STARTUP_CYCLES(80)) dut (
    .clk_i(clk), .rst_ni(rst_n), .cfg_late_i(LATE),
    .i_req_valid_i(i_valid), .i_req_ready_o(i_ready), .i_req_addr_i(i_addr), .i_rsp_valid_o(i_rsp),
    .d_req_valid_i(d_valid), .d_req_ready_o(d_ready), .d_req_ram_i(d_ram), .d_req_addr_i(d_addr),
    .d_req_we_i(d_we), .d_req_strb_i(d_strb), .d_req_wdata_i(d_wdata), .d_rsp_valid_o(d_rsp),
    .rsp_rdata_o(rdata), .uio_in_i(uio_in), .uio_out_o(uio_out), .uio_oe_o(uio_oe)
  );

  bridge_pin_props u_pins (.clk_i(clk), .rst_ni(rst_n), .uio_out_i(uio_out), .uio_oe_i(uio_oe));

  // --- Board ------------------------------------------------------------------------------------
  logic [7:0] pad_o = 8'h00, pad_oe = 8'h00;
  always @(uio_out) pad_o  <= #(DELAY_NS) uio_out;
  always @(uio_oe)  pad_oe <= #(DELAY_NS) uio_oe;
  wire cs0_n = pad_oe[0] ? pad_o[0] : 1'b1;
  wire cs1_n = pad_oe[6] ? pad_o[6] : 1'b1;
  wire cs2_n = pad_oe[7] ? pad_o[7] : 1'b1;
  wire sck   = pad_oe[3] ? pad_o[3] : 1'b0;
  wire [3:0] sd;
  assign sd[0] = pad_oe[1] ? pad_o[1] : 1'bz;
  assign sd[1] = pad_oe[2] ? pad_o[2] : 1'bz;
  assign sd[2] = pad_oe[4] ? pad_o[4] : 1'bz;
  assign sd[3] = pad_oe[5] ? pad_o[5] : 1'bz;
  spi_flash_model #(.QE_FIXED(1'b0), .QE_INIT(QUAD), .START_STATE(FLASH_START), .START_WRAP(FLASH_WRAP)) flash (.cs_n(cs0_n), .sck(sck), .sd(sd));
  spi_psram_model #(.START_STATE(RAM_START)) ram_a (.cs_n(cs1_n), .sck(sck), .sd(sd));
  spi_psram_model #(.START_STATE(RAM_START)) ram_b (.cs_n(cs2_n), .sck(sck), .sd(sd));
  wire  [7:0] board = {cs2_n, cs1_n, sd[3], sd[2], sck, sd[1], sd[0], cs0_n};
  logic [7:0] board_late;
  always @(board) board_late <= #(DELAY_NS) board;
  assign uio_in = board_late;

  // A line that the chip and a memory drive at the same time
  int both = 0;
  always @(posedge clk)
    if (({pad_oe[5], pad_oe[4], pad_oe[2], pad_oe[1]} & (flash.o_en | ram_a.o_en | ram_b.o_en)) != 4'd0) both = both + 1;

  // The frames in which the bridge does not know the state of the memories: two for the RAMs, four
  // for the flash after every reset, and whatever the reset cut.
  int ram_frames = 0, flash_frames = 0;
  always @(posedge cs1_n) if (rst_n) ram_frames = ram_frames + 1;
  always @(posedge cs0_n) if (rst_n) flash_frames = flash_frames + 1;
  always @(negedge rst_n) begin
    ram_frames   = 0;
    flash_frames = 0;
  end
  always @(ram_frames or flash_frames or rst_n) begin
    #1;
    flash.recovery = !rst_n || (flash_frames < 4);
    ram_a.recovery = !rst_n || (ram_frames < 2);
    ram_b.recovery = !rst_n || (ram_frames < 2);
  end

  // A reset cuts a frame at any time, also right behind a clock edge. What the models report while the
  // reset is low is its doing and does not count.
  int excused = 0, at_reset = 0;
  wire [31:0] reported = flash.errors + ram_a.errors + ram_b.errors;
  always @(negedge rst_n) at_reset = reported;
  always @(posedge rst_n) excused = excused + (reported - at_reset);

  // --- Contents ----------------------------------------------------------------------------------
  // Four windows of 64 words in each memory: the start, one across a page boundary, one in the
  // middle and the end.
  function automatic logic [23:0] window(input logic ram, input logic [1:0] w);
    case (w)
      2'd0:    window = 24'h000000;
      2'd1:    window = 24'h012380;
      2'd2:    window = ram ? 24'h5A5B00 : 24'hA5A500;
      default: window = ram ? 24'h7FFF00 : 24'hFFFF00;
    endcase
  endfunction
  function automatic logic [31:0] flash_word(input logic [23:2] a);
    flash_word = ({10'd0, a} * 32'h9E37_79B1) ^ {a[9:2], 2'b01, a};
  endfunction

  logic [31:0] copy [0:255];                // of the RAM windows
  int          errors = 0;

  task automatic fail(input string msg);
    errors = errors + 1;
    if (errors < 10) $display("UNIT FAIL %0t: %s", $time, msg);
  endtask

  logic [31:0] rnd = 32'h1BAD_CAFE;
  function automatic logic [31:0] next(input logic [31:0] x);
    logic [31:0] y;
    y = x ^ (x << 13);
    y = y ^ (y >> 17);
    next = y ^ (y << 5);
  endfunction

  // --- Traffic and checks ---------------------------------------------------------------------------
  int          i_count = 0, d_count = 0, i_seq = 0, waited = 0, longest = 0, starting = 0, resets = 0, gap_i = 0, gap_d = 0;
  int          reset_in = 0;                // cycles until the next reset
  logic        i_due = 1'b0, d_due = 1'b0, d_check = 1'b0;
  logic [31:0] i_exp = '0, d_exp = '0;
  logic [7:0]  i_slot = '0, d_slot = '0;    // window and word of the request presented
  logic        running = 1'b0, up = 1'b0;   // up: one request has been served since the reset

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] now, input logic [3:0] be);
    merge = {be[3] ? now[31:24] : old[31:24], be[2] ? now[23:16] : old[23:16], be[1] ? now[15:8] : old[15:8], be[0] ? now[7:0] : old[7:0]};
  endfunction

  always @(posedge clk) if (running && rst_n) begin
    logic [31:0] r;
    logic [1:0]  low;
    logic [3:0]  lanes;
    r = next(rnd);
    // Responses: exactly one, in the cycle after the transfer.
    if (i_rsp !== i_due) fail("instruction response at the wrong time");
    if (d_rsp !== d_due) fail("data response at the wrong time");
    if (i_due && (rdata !== i_exp)) fail($sformatf("instruction %h, expected %h", rdata, i_exp));
    if (d_due && d_check && (rdata !== d_exp)) fail($sformatf("data %h, expected %h", rdata, d_exp));
    i_due <= i_valid && i_ready;
    d_due <= d_valid && d_ready;
    i_exp <= flash_word(i_addr);
    d_check <= !d_we;
    d_exp <= d_ram ? copy[d_slot] : flash_word(d_addr[23:2]);
    if ((i_valid && i_ready) || (d_valid && d_ready)) up <= 1'b1;

    // The wait of a data request, once the start-up is over
    if (d_valid && !d_ready && up) waited <= waited + 1;
    else                           waited <= 0;
    if (waited > longest) longest <= waited;

    // Instruction side: mostly sequential
    if (i_valid && i_ready) begin
      i_count <= i_count + 1;
      i_valid <= 1'b0;
      gap_i   <= (r[3:0] < 4'd9) ? 0 : int'(r[7:4]) * 4;
      if ((r[10:8] != 3'd0) && (i_slot[5:0] != 6'h3F)) begin
        i_addr <= i_addr + 22'd1;
        i_slot <= i_slot + 8'd1;
        i_seq  <= i_seq + 1;
      end else begin
        r = next(r);
        i_addr <= 22'((window(1'b0, r[11:10]) >> 2) + 24'(r[9:4]));
        i_slot <= r[11:4];
      end
    end else if (!i_valid) begin
      if (gap_i == 0) i_valid <= 1'b1;
      else            gap_i   <= gap_i - 1;
    end

    // Data side
    if (d_valid && d_ready) begin
      d_count <= d_count + 1;
      d_valid <= 1'b0;
      if (d_ram && d_we) copy[d_slot] <= merge(copy[d_slot], d_wdata, d_strb);
      r = next(r);
      gap_d <= (r[2:0] == 3'd0) ? 0 : int'(r[8:3]) * 3;
    end else if (!d_valid) begin
      if (gap_d == 0) begin
        r = next(r);
        d_valid <= 1'b1;
        d_ram   <= (r[2:0] != 3'd0);
        d_we    <= (r[2:0] != 3'd0) && r[3];
        d_slot  <= r[11:4];
        // Words, halfwords and bytes; the two low address bits agree with the lanes (section 4.4).
        case (r[14:12])
          3'd0, 3'd1: {low, lanes} = {2'd0, 4'b1111};
          3'd2:       {low, lanes} = {2'd0, 4'b0011};
          3'd3:       {low, lanes} = {2'd2, 4'b1100};
          default:    {low, lanes} = {r[13:12], 4'b0001 << r[13:12]};
        endcase
        d_addr  <= window(r[2:0] != 3'd0, r[11:10]) + {16'd0, r[9:4], low};
        d_strb  <= lanes;
        r = next(r);
        d_wdata <= r;
      end else begin
        gap_d <= gap_d - 1;
      end
    end
    rnd <= r;
    if (reset_in != 0) reset_in <= reset_in - 1;
  end

  task automatic do_reset();
    logic [31:0] seen;
    running = 1'b0;
    rst_n   = 1'b0;
    #200;
    // A write that was under way
    if (d_valid && d_ram && d_we) begin
      for (int k = 0; k < 4; k++) begin
        seen[8*k +: 8] = ram_a.peek({8'd0, d_addr[23:2], 2'(k)});
        if ((seen[8*k +: 8] !== copy[d_slot][8*k +: 8]) && !(d_strb[k] && (seen[8*k +: 8] === d_wdata[8*k +: 8])))
          fail("a write cut by the reset left a byte that is neither old nor new");
      end
      copy[d_slot] = seen;
    end
    // Between the two runs another project has used the flash.
    flash.set_state(FLASH_START, FLASH_WRAP);
    i_valid = 1'b0;
    d_valid = 1'b0;
    i_due   = 1'b0;
    d_due   = 1'b0;
    up      = 1'b0;
    waited  = 0;
    #203 rst_n = 1'b1;
    running = 1'b1;
    resets  = resets + 1;
  endtask

  initial begin
    logic [23:0] a;
    #3;
    for (int s = 0; s < 256; s++) begin
      a = window(1'b0, s[7:6]) + {16'd0, s[5:0], 2'b00};
      for (int k = 0; k < 4; k++) flash.poke({8'd0, a} + k, flash_word(a[23:2]) >> (8 * k));
      a = window(1'b1, s[7:6]) + {16'd0, s[5:0], 2'b00};
      copy[s] = s * 32'h0123_4567 + 32'h89AB_CDEF;
      for (int k = 0; k < 4; k++) ram_a.poke({8'd0, a} + k, copy[s] >> (8 * k));
    end
    #300 rst_n = 1'b1;
    running = 1'b1;
    for (int n = 1; n <= RESETS; n++) begin
      while (i_count + d_count < n * (REQUESTS / (RESETS + 1))) @(posedge clk);
      // anywhere in a transaction, and in the start-up of every fourth run
      reset_in = int'(rnd[6:0]);
      while (reset_in != 0) @(posedge clk);
      #(1 + rnd[4:0]);
      do_reset();
      if (n % 4 == 0) begin
        #(rnd[12:0] % 5000);
        do_reset();
      end
    end
    while (i_count + d_count < REQUESTS) @(posedge clk);
    // Let the last write leave the chip, then compare the whole RAM windows.
    @(posedge clk);
    running = 1'b0;
    #4000;
    for (int s = 0; s < 256; s++) begin
      a = window(1'b1, s[7:6]) + {16'd0, s[5:0], 2'b00};
      for (int k = 0; k < 4; k++)
        if (ram_a.peek({8'd0, a} + k) !== copy[s][8*k +: 8] && !(d_valid && d_ram && d_we && (d_slot == 8'(s))))
          fail($sformatf("RAM byte %h differs from what was written", a + 24'(k)));
    end
    if (longest > WAIT_MAX) fail($sformatf("a data request waited %0d cycles, more than %0d", longest, WAIT_MAX));
    if (reported != excused) fail("the memory models report violations");
    if (both != 0) fail($sformatf("a data line was driven from two sides in %0d cycles", both));
    if ((i_seq < REQUESTS / 4) || (d_count < REQUESTS / 5)) fail("too little traffic of one kind");
    if (errors == 0)
      $display("UNIT PASS bridge: %0d fetches (%0d sequential), %0d data accesses, %0d resets, longest data wait %0d cycles",
               i_count, i_seq, d_count, resets, longest);
    else $display("UNIT FAIL bridge: %0d errors", errors);
    $finish;
  end

  initial begin
    #400ms;
    $display("UNIT FAIL bridge: timeout after %0d fetches and %0d data accesses", i_count, d_count);
    $finish;
  end
endmodule
