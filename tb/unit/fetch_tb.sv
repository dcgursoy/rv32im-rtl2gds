// Unit test of rvp_fetch under random protocol stimulus (docs/spec.md sections 5.3 and 8.2).
//
// The memory answers with a word that is a function of the address, and with an error at some
// addresses. The reference model is one PC: it starts at RESET_PC, moves by 4 with every
// instruction taken from the FIFO and jumps on a redirect. Every delivered instruction has to
// carry that PC, that address's word and that address's error bit. The protocol checker of the
// testbench watches the request side and this test's own memory model.
//
// The answers of the branch target buffer are random in every cycle, as if any instruction could be
// followed by any address (docs/predictor.md section 3). With PREDICT = 0 they have to be
// ignored. The test writes down every request that is not withdrawn by a redirect when it is
// presented: its address has to be the one after the last, or the one the buffer named in that
// very cycle. What ID gets has to be this list, and in the cycle after an instruction has left
// ID, the PC at the FIFO head and jumped_o have to say what followed it in the list.
//
// Phases differ in how often ready, responses, pops and redirects happen; the first one is the
// zero-wait case, in which the delivery rate of section 5.3 is checked as well.

module fetch_tb;
  parameter int unsigned FETCH_DEPTH = 3;
  parameter int unsigned PREDICT     = 0;
  localparam logic [31:0] RESET_PC = 32'h8000_0000;
  localparam int PHASES = 15;
  localparam int CYCLES = 20000;                 // per phase

  logic clk = 1'b0;
  logic rst_n = 1'b1;
  always #5 clk = !clk;

  logic        req_valid, req_ready, rsp_valid, rsp_err;
  logic [31:0] req_addr, rsp_rdata;
  logic        ex_redirect, wb_flush, id_valid, id_err, id_pop;
  logic [31:2] ex_target, wb_target, id_pc;
  logic [31:0] id_insn;
  logic [7:0]  outstanding;
  logic [31:2] btb_seq, btb_target;
  logic        btb_hit, jumped;

  rvp_fetch #(.FETCH_DEPTH(FETCH_DEPTH), .PREDICT(PREDICT), .RESET_PC(RESET_PC)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .imem_req_valid_o(req_valid), .imem_req_ready_i(req_ready), .imem_req_addr_o(req_addr),
    .imem_rsp_valid_i(rsp_valid), .imem_rsp_rdata_i(rsp_rdata), .imem_rsp_err_i(rsp_err),
    .ex_redirect_i(ex_redirect), .ex_target_i(ex_target),
    .wb_flush_i(wb_flush), .wb_target_i(wb_target),
    .btb_seq_o(btb_seq), .btb_hit_i(btb_hit), .btb_target_i(btb_target),
    .id_valid_o(id_valid), .id_pc_o(id_pc), .id_insn_o(id_insn), .id_err_o(id_err), .id_pop_i(id_pop),
    .jumped_o(jumped));

  bus_checker #(.MAX_OUT(FETCH_DEPTH), .PAYLOAD_W(32)) u_chk (
    .clk_i(clk), .rst_ni(rst_n), .req_valid_i(req_valid), .req_ready_i(req_ready),
    .req_payload_i(req_addr), .rsp_valid_i(rsp_valid), .outstanding_o(outstanding));

  function automatic logic [31:0] word_at(input logic [31:0] a);
    word_at = (a ^ 32'h5bd1_e995) * 32'h9e37_79b1;
  endfunction
  function automatic logic err_at(input logic [31:0] a);
    err_at = (a[6:2] == 5'd19);
  endfunction

  // --- Stimulus -------------------------------------------------------------------------------
  int          phase = 0;
  int          p_ready, p_rsp, p_pop, p_redir;   // probabilities in 1/16
  int          p_hit;
  logic [31:0] queue [0:7];                      // requests waiting for a response
  int          q_rd = 0, q_wr = 0;
  logic        want_pop;
  logic [31:2] exp_pc;
  int          checks = 0, errors = 0, redirects = 0, pops = 0, idle = 0, phase_pops = 0, both = 0;

  // The requests that count, in the order in which they were presented
  logic [31:2] l_addr [0:15];
  logic        l_jump [0:15];                    // the next one is at a predicted address
  int          l_rd = 0, l_wr = 0;
  logic [31:2] l_next;                           // the address after the last one, or the target
  logic        l_last;                           // there is a last one
  logic        waiting = 1'b0;                   // the request was there in the last cycle already
  logic        left = 1'b0, left_jump = 1'b0;    // an instruction left ID, and what followed it
  logic [31:2] left_next;
  int          open = 0, jumps = 0, same = 0, blocked = 0;

  function automatic logic chance(input int p);
    chance = (int'($urandom & 32'd15) < p);
  endfunction

  always_comb begin
    case (phase)
      0:       begin p_ready = 16; p_rsp = 16; p_pop = 16; p_redir = 0; end
      1:       begin p_ready = 16; p_rsp = 16; p_pop = 16; p_redir = 4; end
      2:       begin p_ready = 16; p_rsp = 16; p_pop = 16; p_redir = 12; end
      3:       begin p_ready = 8;  p_rsp = 8;  p_pop = 8;  p_redir = 1; end
      4:       begin p_ready = 8;  p_rsp = 8;  p_pop = 16; p_redir = 4; end
      5:       begin p_ready = 2;  p_rsp = 16; p_pop = 16; p_redir = 3; end
      6:       begin p_ready = 16; p_rsp = 2;  p_pop = 16; p_redir = 3; end
      7:       begin p_ready = 2;  p_rsp = 2;  p_pop = 16; p_redir = 2; end
      8:       begin p_ready = 16; p_rsp = 16; p_pop = 3;  p_redir = 2; end
      9:       begin p_ready = 12; p_rsp = 12; p_pop = 12; p_redir = 10; end
      10:      begin p_ready = 4;  p_rsp = 14; p_pop = 14; p_redir = 6; end
      11:      begin p_ready = 14; p_rsp = 4;  p_pop = 14; p_redir = 6; end
      // Long runs without a redirect, in which predictions follow each other
      12:      begin p_ready = 16; p_rsp = 16; p_pop = 16; p_redir = 0; end
      13:      begin p_ready = 10; p_rsp = 10; p_pop = 14; p_redir = 0; end
      default: begin p_ready = 16; p_rsp = 16; p_pop = 8;  p_redir = 1; end
    endcase
    p_hit = (phase == 0) ? 0 : (phase % 3 == 0) ? 12 : (phase % 3 == 1) ? 3 : 8;
  end

  // No pop in a redirect cycle: the core never does that (section 5.8).
  assign id_pop = id_valid && want_pop && !ex_redirect && !wb_flush;

  task automatic drive();
    logic answer;
    req_ready   = chance(p_ready);
    want_pop    = chance(p_pop);
    ex_redirect = chance(p_redir);
    wb_flush    = chance(p_redir / 2);
    // Targets are often close together, so that a wrong word could go unnoticed only by luck.
    ex_target   = RESET_PC[31:2] + 30'($urandom & 32'h3f);
    wb_target   = (($urandom & 7) == 0) ? 30'h3fff_ffff : RESET_PC[31:2] + 30'($urandom & 32'h3f);
    btb_hit     = chance(p_hit);
    btb_target  = RESET_PC[31:2] + 30'($urandom & 32'h3f);
    answer      = (q_rd != q_wr) && chance(p_rsp);
    rsp_valid   = answer;
    rsp_err     = answer ? err_at(queue[q_rd % 8]) : 1'($urandom);
    rsp_rdata   = (answer && !rsp_err) ? word_at(queue[q_rd % 8]) : $urandom;
    if (answer) q_rd = q_rd + 1;
  endtask

  task automatic check(input logic ok, input string what);
    checks = checks + 1;
    if (!ok) begin
      errors = errors + 1;
      if (errors < 10)
        $display("fetch_tb: phase %0d: %s: pc %h insn %h err %b, expected pc %h", phase, what,
                 {id_pc, 2'b00}, id_insn, id_err, {exp_pc, 2'b00});
    end
  endtask

  // Looks at one cycle just before its clock edge.
  task automatic follow_requests();
    logic redir, jump;
    redir = ex_redirect || wb_flush;
    // An instruction left ID at the last edge: the FIFO head has the PC of the one behind it.
    check(jumped == (left && left_jump), "jumped_o");
    if (left) check(id_pc == left_next, "PC behind the one that left");
    if (redir) begin
      l_rd = l_wr; l_last = 1'b0; open = 0;
      l_next = wb_flush ? wb_target : ex_target;
    end
    if (req_valid && !waiting) begin
      jump = (PREDICT != 0) && !redir && l_last && btb_hit;
      check(req_addr == {jump ? btb_target : l_next, 2'b00}, "request address");
      if (jump) begin
        check(open == 0, "second prediction");
        l_jump[(l_wr + 15) % 16] = 1'b1;
        open  = 1;
        jumps = jumps + 1;
        if (id_pop && (l_wr == l_rd + 1)) same = same + 1;
      end
      l_addr[l_wr % 16] = req_addr[31:2];
      l_jump[l_wr % 16] = 1'b0;
      l_wr   = l_wr + 1;
      l_next = req_addr[31:2] + 30'd1;
      l_last = 1'b1;
    end else if (!req_valid && (open != 0) && btb_hit) begin
      blocked = blocked + 1;
    end
    if (id_valid && !redir) check((l_rd < l_wr) && (id_pc == l_addr[l_rd % 16]), "PC against the requests");
    left = id_pop;
    if (id_pop) begin
      // With a FIFO of three the request behind an instruction has been presented when it leaves.
      check((FETCH_DEPTH != 3) || (l_rd + 1 < l_wr), "it left before its successor was chosen");
      left_jump = l_jump[l_rd % 16];
      left_next = left_jump ? l_addr[(l_rd + 1) % 16] : l_addr[l_rd % 16] + 30'd1;
      if (left_jump) open = 0;
      l_rd = l_rd + 1;
      exp_pc = left_next;
    end
    waiting = req_valid && !req_ready;
  endtask

  int   timer = 0;
  initial begin
    req_ready = 0; want_pop = 0; ex_redirect = 0; wb_flush = 0; rsp_valid = 0; rsp_err = 0;
    ex_target = 0; wb_target = 0; rsp_rdata = 0; btb_hit = 0; btb_target = 0;
    exp_pc = RESET_PC[31:2]; l_next = RESET_PC[31:2]; l_last = 1'b0;
    #1 rst_n = 1'b0;
    repeat (3) @(posedge clk);
    #1;
    check(!req_valid, "request during reset");
    rst_n = 1'b1;
    #1 check(!req_valid, "request in cycle 0");
    for (phase = 0; phase < PHASES; phase = phase + 1) begin
      phase_pops = 0;
      idle = 0;
      for (timer = 0; timer < CYCLES; timer = timer + 1) begin
        // Inputs change shortly after the edge; outputs are looked at just before the next.
        @(posedge clk);
        #1 drive();
        #7;
        if (id_valid) begin
          check(id_pc == exp_pc, "PC");
          check(id_insn == (err_at({exp_pc, 2'b00}) ? 32'd0 : word_at({exp_pc, 2'b00})), "word");
          check(id_err == err_at({exp_pc, 2'b00}), "error bit");
        end
        idle = (id_valid || ex_redirect || wb_flush) ? 0 : idle + 1;
        if (idle == 400) check(1'b0, "nothing delivered for 400 cycles");
        follow_requests();
        if (id_pop) begin
          pops = pops + 1;
          phase_pops = phase_pops + 1;
        end
        if (wb_flush)         exp_pc = wb_target;
        else if (ex_redirect) exp_pc = ex_target;
        if (wb_flush || ex_redirect) redirects = redirects + 1;
        if (wb_flush && ex_redirect) both = both + 1;
        if (req_valid && req_ready) begin
          queue[q_wr % 8] = req_addr;
          q_wr = q_wr + 1;
        end
      end
      // Delivery rate with zero-wait memory and a consumer that is always ready (section 5.3)
      if (phase == 0) begin
        case (FETCH_DEPTH)
          3:       check(phase_pops >= CYCLES - 5, "rate");
          2:       check((phase_pops >= 2 * CYCLES / 3 - 5) && (phase_pops <= 2 * CYCLES / 3 + 5), "rate");
          default: check((phase_pops >= CYCLES / 3 - 5) && (phase_pops <= CYCLES / 3 + 5), "rate");
        endcase
      end
    end
    if (errors == 0 && pops > 10000 && redirects > 10000 && both > 1000 &&
        ((PREDICT == 0) || (jumps > 20000 && same > 2000 && blocked > 10000)))
      $display("UNIT PASS fetch depth=%0d checks=%0d delivered=%0d redirects=%0d jumps=%0d", FETCH_DEPTH, checks, pops, redirects, jumps);
    else
      $display("UNIT FAIL fetch depth=%0d errors=%0d delivered=%0d redirects=%0d jumps=%0d same=%0d blocked=%0d",
               FETCH_DEPTH, errors, pops, redirects, jumps, same, blocked);
    $finish;
  end
endmodule
