// cache_views: the registers of rvp_cache_sys as cache_props.sv sees them. Included there.
//
// A wire with the hierarchical name as an escaped identifier and the attribute hierconn is connected to
// the register of that name by "flatten" (as in formal/props/core_props.sv). A name that does not exist
// leaves the wire without a driver, which the run script treats as an error. The words of the memories
// have names of their own because the script turns the memories into registers first.
//
//   d_  rvp_dcache    i_  rvp_icache    r_  rvp_axi_rd    w_  rvp_axi_wr    k_  axi_checker

  logic [WAYS-1:0][1:0]            d_val, d_dir, i_val;      // way, set
  logic [WAYS-1:0][1:0][TAG_W-1:0] d_tag, i_tag;
  logic [WAYS-1:0][TAG_W-1:0]      d_tag_out, i_tag_out;     // what the last read of the memory returned
  logic [WAYS-1:0][31:0]           d_out, i_out;
  logic [WAYS-1:0][2*LW-1:0][31:0] d_ram, i_ram;             // way, {set, word}
  logic [LW-1:0][31:0]             w_buf;

  (* hierconn *) wire [2:0] \dut.u_dcache.state_q ;  wire [2:0] d_state = \dut.u_dcache.state_q ;
  (* hierconn *) wire \dut.u_dcache.up_q ;  wire d_up = \dut.u_dcache.up_q ;
  (* hierconn *) wire \dut.u_dcache.s1_valid_q ;  wire d_s1_valid = \dut.u_dcache.s1_valid_q ;
  (* hierconn *) wire \dut.u_dcache.s1_cln_q ;  wire d_s1_cln = \dut.u_dcache.s1_cln_q ;
  (* hierconn *) wire \dut.u_dcache.s1_we_q ;  wire d_s1_we = \dut.u_dcache.s1_we_q ;
  (* hierconn *) wire [31:0] \dut.u_dcache.s1_addr_q ;  wire [31:0] d_s1_addr = \dut.u_dcache.s1_addr_q ;
  (* hierconn *) wire [3:0] \dut.u_dcache.s1_strb_q ;  wire [3:0] d_s1_strb = \dut.u_dcache.s1_strb_q ;
  (* hierconn *) wire [31:0] \dut.u_dcache.s1_wdata_q ;  wire [31:0] d_s1_wdata = \dut.u_dcache.s1_wdata_q ;
  (* hierconn *) wire \dut.u_dcache.way_q ;  wire d_way = \dut.u_dcache.way_q ;
  (* hierconn *) wire \dut.u_dcache.evict_q ;  wire d_evict = \dut.u_dcache.evict_q ;
  (* hierconn *) wire \dut.u_dcache.err_q ;  wire d_err = \dut.u_dcache.err_q ;
  (* hierconn *) wire \dut.u_dcache.first_q ;  wire d_first = \dut.u_dcache.first_q ;
  (* hierconn *) wire \dut.u_dcache.inv_pend_q ;  wire d_inv = \dut.u_dcache.inv_pend_q ;
  (* hierconn *) wire \dut.u_dcache.cln_lost_q ;  wire d_lost = \dut.u_dcache.cln_lost_q ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_dcache.vic_tag_q ;  wire [TAG_W-1:0] d_vic_tag = \dut.u_dcache.vic_tag_q ;
  (* hierconn *) wire [OFF_W-1:0] \dut.u_dcache.word_q ;  wire [OFF_W-1:0] d_word = \dut.u_dcache.word_q ;
  (* hierconn *) wire \dut.u_dcache.copy_q ;  wire d_copy = \dut.u_dcache.copy_q ;
  (* hierconn *) wire \dut.u_dcache.copied_q ;  wire d_copied = \dut.u_dcache.copied_q ;
  (* hierconn *) wire [OFF_W:0] \dut.u_dcache.copy_cnt_q ;  wire [OFF_W:0] d_copy_cnt = \dut.u_dcache.copy_cnt_q ;
  (* hierconn *) wire [OFF_W-1:0] \dut.u_dcache.copy_word_q ;  wire [OFF_W-1:0] d_copy_word = \dut.u_dcache.copy_word_q ;
  (* hierconn *) wire [OFF_W-1:0] \dut.u_dcache.copied_word_q ;  wire [OFF_W-1:0] d_copied_word = \dut.u_dcache.copied_word_q ;
  (* hierconn *) wire [LW-1:0] \dut.u_dcache.uncopied_q ;  wire [LW-1:0] d_uncopied = \dut.u_dcache.uncopied_q ;
  (* hierconn *) wire [OFF_W-1:0] \dut.u_dcache.start_q ;  wire [OFF_W-1:0] d_start = \dut.u_dcache.start_q ;
  (* hierconn *) wire \dut.u_dcache.cln_ack_o ;  wire d_cln_ack = \dut.u_dcache.cln_ack_o ;
  (* hierconn *) wire \dut.u_dcache.cln_err_o ;  wire d_cln_err = \dut.u_dcache.cln_err_o ;
  (* hierconn *) wire [2:0] \dut.u_icache.state_q ;  wire [2:0] i_state = \dut.u_icache.state_q ;
  (* hierconn *) wire \dut.u_icache.up_q ;  wire i_up = \dut.u_icache.up_q ;
  (* hierconn *) wire \dut.u_icache.s1_valid_q ;  wire i_s1_valid = \dut.u_icache.s1_valid_q ;
  (* hierconn *) wire \dut.u_icache.s1_got_q ;  wire i_s1_got = \dut.u_icache.s1_got_q ;
  (* hierconn *) wire [31:2] \dut.u_icache.s1_addr_q ;  wire [31:2] i_s1_addr = \dut.u_icache.s1_addr_q ;
  (* hierconn *) wire [31:LO] \dut.u_icache.miss_line_q ;  wire [31:LO] i_line = \dut.u_icache.miss_line_q ;
  (* hierconn *) wire \dut.u_icache.way_q ;  wire i_way = \dut.u_icache.way_q ;
  (* hierconn *) wire \dut.u_icache.err_q ;  wire i_err = \dut.u_icache.err_q ;
  (* hierconn *) wire \dut.u_icache.stale_q ;  wire i_stale = \dut.u_icache.stale_q ;
  (* hierconn *) wire [OFF_W-1:0] \dut.u_icache.word_q ;  wire [OFF_W-1:0] i_word = \dut.u_icache.word_q ;
  (* hierconn *) wire [LW-1:0] \dut.u_icache.got_q ;  wire [LW-1:0] i_got = \dut.u_icache.got_q ;
  (* hierconn *) wire \dut.u_icache.inv_cmp_q ;  wire i_inv_cmp = \dut.u_icache.inv_cmp_q ;
  (* hierconn *) wire [OFF_W-1:0] \dut.u_icache.first_q ;  wire [OFF_W-1:0] i_first = \dut.u_icache.first_q ;
  (* hierconn *) wire \dut.u_rd.up_q ;  wire r_up = \dut.u_rd.up_q ;
  (* hierconn *) wire \dut.u_rd.arvalid_q ;  wire r_arvalid = \dut.u_rd.arvalid_q ;
  (* hierconn *) wire \dut.u_rd.id_q ;  wire r_id = \dut.u_rd.id_q ;
  (* hierconn *) wire \dut.u_rd.line_q ;  wire r_line = \dut.u_rd.line_q ;
  (* hierconn *) wire [31:0] \dut.u_rd.addr_q ;  wire [31:0] r_addr = \dut.u_rd.addr_q ;
  (* hierconn *) wire [2:0] \dut.u_rd.size_q ;  wire [2:0] r_size = \dut.u_rd.size_q ;
  (* hierconn *) wire \dut.u_rd.beat_q ;  wire r_beat = \dut.u_rd.beat_q ;
  (* hierconn *) wire \dut.u_rd.rid_q ;  wire r_rid = \dut.u_rd.rid_q ;
  (* hierconn *) wire \dut.u_rd.err_q ;  wire r_err = \dut.u_rd.err_q ;
  (* hierconn *) wire \dut.u_rd.last_q ;  wire r_last = \dut.u_rd.last_q ;
  (* hierconn *) wire [31:0] \dut.u_rd.data_q ;  wire [31:0] r_data = \dut.u_rd.data_q ;
  (* hierconn *) wire \dut.u_wr.up_q ;  wire w_up = \dut.u_wr.up_q ;
  (* hierconn *) wire \dut.u_wr.busy_q ;  wire w_busy = \dut.u_wr.busy_q ;
  (* hierconn *) wire \dut.u_wr.line_q ;  wire w_line = \dut.u_wr.line_q ;
  (* hierconn *) wire \dut.u_wr.aw_q ;  wire w_aw = \dut.u_wr.aw_q ;
  (* hierconn *) wire \dut.u_wr.w_q ;  wire w_w = \dut.u_wr.w_q ;
  (* hierconn *) wire \dut.u_wr.b_q ;  wire w_b = \dut.u_wr.b_q ;
  (* hierconn *) wire \dut.u_wr.err_q ;  wire w_err = \dut.u_wr.err_q ;
  (* hierconn *) wire [31:0] \dut.u_wr.addr_q ;  wire [31:0] w_addr = \dut.u_wr.addr_q ;
  (* hierconn *) wire [2:0] \dut.u_wr.size_q ;  wire [2:0] w_size = \dut.u_wr.size_q ;
  (* hierconn *) wire [3:0] \dut.u_wr.strb_q ;  wire [3:0] w_strb = \dut.u_wr.strb_q ;
  (* hierconn *) wire [OFF_W:0] \dut.u_wr.loaded_q ;  wire [OFF_W:0] w_loaded = \dut.u_wr.loaded_q ;
  (* hierconn *) wire [OFF_W-1:0] \dut.u_wr.beat_q ;  wire [OFF_W-1:0] w_beat = \dut.u_wr.beat_q ;
  (* hierconn *) wire [1:0] \u_axi.rd_open_q ;  wire [1:0] k_rd_open = \u_axi.rd_open_q ;
  (* hierconn *) wire \u_axi.r_held_q ;  wire k_r_held = \u_axi.r_held_q ;
  (* hierconn *) wire [7:0] \u_axi.rd_left_q[0] ;  wire [7:0] k_left0 = \u_axi.rd_left_q[0] ;
  (* hierconn *) wire [7:0] \u_axi.rd_left_q[1] ;  wire [7:0] k_left1 = \u_axi.rd_left_q[1] ;
  (* hierconn *) wire \u_axi.aw_open_q ;  wire k_aw_open = \u_axi.aw_open_q ;
  (* hierconn *) wire \u_axi.wdone_q ;  wire k_wdone = \u_axi.wdone_q ;
  (* hierconn *) wire [7:0] \u_axi.aw_len_q ;  wire [7:0] k_aw_len = \u_axi.aw_len_q ;
  (* hierconn *) wire [7:0] \u_axi.w_cnt_q ;  wire [7:0] k_w_cnt = \u_axi.w_cnt_q ;
  (* hierconn *) wire [3:0] \u_axi.lanes_q ;  wire [3:0] k_lanes = \u_axi.lanes_q ;
  (* hierconn *) wire \u_axi.first_q ;  wire k_first = \u_axi.first_q ;

  (* hierconn *) wire [1:0] \dut.u_dcache.g_way[0].valid_q ;  assign d_val[0] = \dut.u_dcache.g_way[0].valid_q ;
  (* hierconn *) wire [1:0] \dut.u_dcache.g_way[0].dirty_q ;  assign d_dir[0] = \dut.u_dcache.g_way[0].dirty_q ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_dcache.g_way[0].u_tag.mem[0] ;  assign d_tag[0][0] = \dut.u_dcache.g_way[0].u_tag.mem[0] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_dcache.g_way[0].u_tag.mem[1] ;  assign d_tag[0][1] = \dut.u_dcache.g_way[0].u_tag.mem[1] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_dcache.g_way[0].u_tag.rdata_o ;  assign d_tag_out[0] = \dut.u_dcache.g_way[0].u_tag.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.rdata_o ;  assign d_out[0] = \dut.u_dcache.g_way[0].u_data.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[0] ;  assign d_ram[0][0] = \dut.u_dcache.g_way[0].u_data.mem[0] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[1] ;  assign d_ram[0][1] = \dut.u_dcache.g_way[0].u_data.mem[1] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[2] ;  assign d_ram[0][2] = \dut.u_dcache.g_way[0].u_data.mem[2] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[3] ;  assign d_ram[0][3] = \dut.u_dcache.g_way[0].u_data.mem[3] ;
`ifdef CP_FOUR_WORDS
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[4] ;  assign d_ram[0][4] = \dut.u_dcache.g_way[0].u_data.mem[4] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[5] ;  assign d_ram[0][5] = \dut.u_dcache.g_way[0].u_data.mem[5] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[6] ;  assign d_ram[0][6] = \dut.u_dcache.g_way[0].u_data.mem[6] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[0].u_data.mem[7] ;  assign d_ram[0][7] = \dut.u_dcache.g_way[0].u_data.mem[7] ;
`endif
`ifdef CP_TWO_WAYS
  (* hierconn *) wire [1:0] \dut.u_dcache.g_way[1].valid_q ;  assign d_val[1] = \dut.u_dcache.g_way[1].valid_q ;
  (* hierconn *) wire [1:0] \dut.u_dcache.g_way[1].dirty_q ;  assign d_dir[1] = \dut.u_dcache.g_way[1].dirty_q ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_dcache.g_way[1].u_tag.mem[0] ;  assign d_tag[1][0] = \dut.u_dcache.g_way[1].u_tag.mem[0] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_dcache.g_way[1].u_tag.mem[1] ;  assign d_tag[1][1] = \dut.u_dcache.g_way[1].u_tag.mem[1] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_dcache.g_way[1].u_tag.rdata_o ;  assign d_tag_out[1] = \dut.u_dcache.g_way[1].u_tag.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.rdata_o ;  assign d_out[1] = \dut.u_dcache.g_way[1].u_data.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[0] ;  assign d_ram[1][0] = \dut.u_dcache.g_way[1].u_data.mem[0] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[1] ;  assign d_ram[1][1] = \dut.u_dcache.g_way[1].u_data.mem[1] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[2] ;  assign d_ram[1][2] = \dut.u_dcache.g_way[1].u_data.mem[2] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[3] ;  assign d_ram[1][3] = \dut.u_dcache.g_way[1].u_data.mem[3] ;
`ifdef CP_FOUR_WORDS
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[4] ;  assign d_ram[1][4] = \dut.u_dcache.g_way[1].u_data.mem[4] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[5] ;  assign d_ram[1][5] = \dut.u_dcache.g_way[1].u_data.mem[5] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[6] ;  assign d_ram[1][6] = \dut.u_dcache.g_way[1].u_data.mem[6] ;
  (* hierconn *) wire [31:0] \dut.u_dcache.g_way[1].u_data.mem[7] ;  assign d_ram[1][7] = \dut.u_dcache.g_way[1].u_data.mem[7] ;
`endif
`endif
  (* hierconn *) wire [1:0] \dut.u_icache.g_way[0].valid_q ;  assign i_val[0] = \dut.u_icache.g_way[0].valid_q ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_icache.g_way[0].u_tag.mem[0] ;  assign i_tag[0][0] = \dut.u_icache.g_way[0].u_tag.mem[0] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_icache.g_way[0].u_tag.mem[1] ;  assign i_tag[0][1] = \dut.u_icache.g_way[0].u_tag.mem[1] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_icache.g_way[0].u_tag.rdata_o ;  assign i_tag_out[0] = \dut.u_icache.g_way[0].u_tag.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.rdata_o ;  assign i_out[0] = \dut.u_icache.g_way[0].u_data.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[0] ;  assign i_ram[0][0] = \dut.u_icache.g_way[0].u_data.mem[0] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[1] ;  assign i_ram[0][1] = \dut.u_icache.g_way[0].u_data.mem[1] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[2] ;  assign i_ram[0][2] = \dut.u_icache.g_way[0].u_data.mem[2] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[3] ;  assign i_ram[0][3] = \dut.u_icache.g_way[0].u_data.mem[3] ;
`ifdef CP_FOUR_WORDS
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[4] ;  assign i_ram[0][4] = \dut.u_icache.g_way[0].u_data.mem[4] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[5] ;  assign i_ram[0][5] = \dut.u_icache.g_way[0].u_data.mem[5] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[6] ;  assign i_ram[0][6] = \dut.u_icache.g_way[0].u_data.mem[6] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[0].u_data.mem[7] ;  assign i_ram[0][7] = \dut.u_icache.g_way[0].u_data.mem[7] ;
`endif
`ifdef CP_TWO_WAYS
  (* hierconn *) wire [1:0] \dut.u_icache.g_way[1].valid_q ;  assign i_val[1] = \dut.u_icache.g_way[1].valid_q ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_icache.g_way[1].u_tag.mem[0] ;  assign i_tag[1][0] = \dut.u_icache.g_way[1].u_tag.mem[0] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_icache.g_way[1].u_tag.mem[1] ;  assign i_tag[1][1] = \dut.u_icache.g_way[1].u_tag.mem[1] ;
  (* hierconn *) wire [TAG_W-1:0] \dut.u_icache.g_way[1].u_tag.rdata_o ;  assign i_tag_out[1] = \dut.u_icache.g_way[1].u_tag.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.rdata_o ;  assign i_out[1] = \dut.u_icache.g_way[1].u_data.rdata_o ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[0] ;  assign i_ram[1][0] = \dut.u_icache.g_way[1].u_data.mem[0] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[1] ;  assign i_ram[1][1] = \dut.u_icache.g_way[1].u_data.mem[1] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[2] ;  assign i_ram[1][2] = \dut.u_icache.g_way[1].u_data.mem[2] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[3] ;  assign i_ram[1][3] = \dut.u_icache.g_way[1].u_data.mem[3] ;
`ifdef CP_FOUR_WORDS
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[4] ;  assign i_ram[1][4] = \dut.u_icache.g_way[1].u_data.mem[4] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[5] ;  assign i_ram[1][5] = \dut.u_icache.g_way[1].u_data.mem[5] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[6] ;  assign i_ram[1][6] = \dut.u_icache.g_way[1].u_data.mem[6] ;
  (* hierconn *) wire [31:0] \dut.u_icache.g_way[1].u_data.mem[7] ;  assign i_ram[1][7] = \dut.u_icache.g_way[1].u_data.mem[7] ;
`endif
`endif
  (* hierconn *) wire [31:0] \dut.u_wr.buf_q[0] ;  assign w_buf[0] = \dut.u_wr.buf_q[0] ;
  (* hierconn *) wire [31:0] \dut.u_wr.buf_q[1] ;  assign w_buf[1] = \dut.u_wr.buf_q[1] ;
`ifdef CP_FOUR_WORDS
  (* hierconn *) wire [31:0] \dut.u_wr.buf_q[2] ;  assign w_buf[2] = \dut.u_wr.buf_q[2] ;
  (* hierconn *) wire [31:0] \dut.u_wr.buf_q[3] ;  assign w_buf[3] = \dut.u_wr.buf_q[3] ;
`endif
