// The statements of btb_props.sv. They look at an entry whose number is free, and Yosys has no "bind", so
// scripts/props.py puts this text in front of the last line of a copy of rvp_btb.
//
// A model of the entry is kept that is written from the tables of docs/predictor.md section 2. It remembers whole
// addresses. The choice of the entry is free, so what holds for it holds for all.

  (* anyconst *) logic [IW-1:0] entry;
  logic        m_valid, m_strong;
  logic [31:2] m_seq, m_target;               // of the instruction that was entered last

  // The write table, line by line.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      m_valid  <= 1'b0;
      m_strong <= 1'b0;
    end else if (wr_valid_i && (wr_seq_i[2 +: IW] == entry)) begin
      if (wr_taken_i && wr_right_i) begin
        m_strong <= 1'b1;
      end else if (wr_taken_i && (wr_target_i[31:14] == wr_seq_i[31:14])) begin
        if (m_strong) begin
          m_strong <= 1'b0;
        end else begin
          m_valid  <= 1'b1;
          m_seq    <= wr_seq_i;
          m_target <= wr_target_i;
        end
      end else if (wr_jumped_i) begin
        if (m_strong) m_strong <= 1'b0;
        else          m_valid  <= 1'b0;
      end
    end
  end

  logic here, first;
  assign here  = rd_seq_i[2 +: IW] == entry;
  assign first = rd_seq_i == m_seq;           // the instruction that was entered asks, and not one that looks like it

  always_ff @(posedge clk_i) begin
    if (rst_ni) begin
      // The answer: a hit is a valid entry with an equal tag, and the address is put together from the two.
      p_hit:    assert (!here || (rd_hit_o == (m_valid && (m_seq[2+IW +: 8] == rd_seq_i[2+IW +: 8]))));
      p_target: assert (!(here && rd_hit_o) || (rd_target_o == {rd_seq_i[31:14], m_target[13:2]}));
      // For the instruction that was entered this is the very address it went to.
      p_exact:  assert (!(here && rd_hit_o && first) || (rd_target_o == m_target));
      // For the induction: the entry and its model say the same.
      i_valid:  assert (valid_q[entry] == m_valid);
      i_strong: assert (strong_q[entry] == m_strong);
      i_data:   assert (!m_valid || (data_q[entry] == {m_seq[2+IW +: 8], m_target[13:2]}));
      i_near:   assert (!m_valid || (m_target[31:14] == m_seq[31:14]));
    end
  end

`ifdef PROPS_COVER_BTB
  // How often the entry has become strong or weak, up to 3.
  logic [1:0] turns_q;
  logic       was_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      turns_q <= 2'd0;
      was_q   <= 1'b0;
    end else begin
      was_q <= m_strong;
      if ((m_strong != was_q) && (turns_q != 2'd3)) turns_q <= turns_q + 2'd1;
    end
  end
  always_ff @(posedge clk_i) begin
    if (rst_ni) begin
      c_exact:    cover (here && rd_hit_o && first);
      c_alias:    cover (here && rd_hit_o && !first);              // the price of short tags
      c_miss:     cover (here && !rd_hit_o && m_valid);
      c_survives: cover (here && rd_hit_o && first && (turns_q == 2'd2));
      c_again:    cover (here && rd_hit_o && (turns_q == 2'd3));
      c_dropped:  cover (!m_valid && (turns_q == 2'd2));
    end
  end
`endif

