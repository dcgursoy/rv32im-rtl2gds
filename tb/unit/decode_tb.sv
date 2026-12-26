// Unit test of rvp_decode against a table of the instruction encodings.
//
// The table is a casez over whole 32-bit patterns copied from the instruction listings of the
// ISA manual, so it is independent of the opcode-by-opcode structure of the RTL. Stimulus:
// every pattern with random free bits, the same with one bit flipped (most of the decoder's
// mistakes would be near misses), and uniform random words. RV32E and EXT_M come from the
// command line; the four combinations are run.
module decode_tb;
  parameter bit RV32E = 1'b0;
  parameter bit EXT_M = 1'b0;

  logic [31:0]    insn;
  logic           fetch_err;
  rvp_pkg::ctrl_t ctrl;
  rvp_pkg::csr_acc_t csr;
  logic [31:0]    imm;
  logic [4:0]     rd, rs1, rs2, cause;

  rvp_decode #(.RV32E(RV32E), .EXT_M(EXT_M)) dut (
    .insn_i(insn), .fetch_err_i(fetch_err), .ctrl_o(ctrl), .csr_o(csr), .imm_o(imm),
    .rd_o(rd), .rs1_o(rs1), .rs2_o(rs2), .cause_o(cause));

  int errors = 0, checks = 0, legal_seen = 0, system_seen = 0;

  // Formats
  localparam int F_ILL = 0, F_R = 1, F_I = 2, F_S = 3, F_B = 4, F_U = 5, F_J = 6, F_FENCE = 7,
                 F_FENCEI = 8, F_LOAD = 9, F_JALR = 10, F_M = 11, F_AUIPC = 12, F_CSR = 13, F_CSRI = 14,
                 F_ECALL = 15, F_EBREAK = 16, F_MRET = 17, F_WFI = 18;

  // The CSR addresses of docs/spec.md section 3.2, as ranges copied from its table.
  function automatic logic csr_there(input logic [11:0] a);
    csr_there = (a == 12'h300) || (a == 12'h301) || (a == 12'h304) || (a == 12'h305) || (a == 12'h310) ||
                (a == 12'h320) || ((a >= 12'h323) && (a <= 12'h33F)) || ((a >= 12'h340) && (a <= 12'h344)) ||
                (a == 12'hB00) || ((a >= 12'hB02) && (a <= 12'hB1F)) || (a == 12'hB80) ||
                ((a >= 12'hB82) && (a <= 12'hB9F)) || ((a >= 12'hF11) && (a <= 12'hF15));
  endfunction

  int fmt;
  rvp_pkg::alu_op_e aop;

  task automatic lookup(input logic [31:0] w);
    fmt = F_ILL;
    aop = rvp_pkg::ALU_ADD;
    casez (w)
      32'b?????????????????????????_0110111: fmt = F_U;                                         // LUI
      32'b?????????????????????????_0010111: fmt = F_AUIPC;                                     // AUIPC
      32'b?????????????????????????_1101111: fmt = F_J;                                         // JAL
      32'b????????????_?????_000_?????_1100111: fmt = F_JALR;                                   // JALR
      32'b???????_?????_?????_000_?????_1100011: fmt = F_B;                                     // BEQ
      32'b???????_?????_?????_001_?????_1100011: fmt = F_B;                                     // BNE
      32'b???????_?????_?????_100_?????_1100011: fmt = F_B;                                     // BLT
      32'b???????_?????_?????_101_?????_1100011: fmt = F_B;                                     // BGE
      32'b???????_?????_?????_110_?????_1100011: fmt = F_B;                                     // BLTU
      32'b???????_?????_?????_111_?????_1100011: fmt = F_B;                                     // BGEU
      32'b????????????_?????_000_?????_0000011: fmt = F_LOAD;                                   // LB
      32'b????????????_?????_001_?????_0000011: fmt = F_LOAD;                                   // LH
      32'b????????????_?????_010_?????_0000011: fmt = F_LOAD;                                   // LW
      32'b????????????_?????_100_?????_0000011: fmt = F_LOAD;                                   // LBU
      32'b????????????_?????_101_?????_0000011: fmt = F_LOAD;                                   // LHU
      32'b???????_?????_?????_000_?????_0100011: fmt = F_S;                                     // SB
      32'b???????_?????_?????_001_?????_0100011: fmt = F_S;                                     // SH
      32'b???????_?????_?????_010_?????_0100011: fmt = F_S;                                     // SW
      32'b????????????_?????_000_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_ADD;  end   // ADDI
      32'b????????????_?????_010_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_SLT;  end   // SLTI
      32'b????????????_?????_011_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_SLTU; end   // SLTIU
      32'b????????????_?????_100_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_XOR;  end   // XORI
      32'b????????????_?????_110_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_OR;   end   // ORI
      32'b????????????_?????_111_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_AND;  end   // ANDI
      32'b0000000_?????_?????_001_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_SLL; end   // SLLI
      32'b0000000_?????_?????_101_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_SRL; end   // SRLI
      32'b0100000_?????_?????_101_?????_0010011: begin fmt = F_I; aop = rvp_pkg::ALU_SRA; end   // SRAI
      32'b0000000_?????_?????_000_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_ADD; end   // ADD
      32'b0100000_?????_?????_000_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_SUB; end   // SUB
      32'b0000000_?????_?????_001_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_SLL; end   // SLL
      32'b0000000_?????_?????_010_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_SLT; end   // SLT
      32'b0000000_?????_?????_011_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_SLTU; end  // SLTU
      32'b0000000_?????_?????_100_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_XOR; end   // XOR
      32'b0000000_?????_?????_101_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_SRL; end   // SRL
      32'b0100000_?????_?????_101_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_SRA; end   // SRA
      32'b0000000_?????_?????_110_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_OR;  end   // OR
      32'b0000000_?????_?????_111_?????_0110011: begin fmt = F_R; aop = rvp_pkg::ALU_AND; end   // AND
      32'b????????????_?????_000_?????_0001111: fmt = F_FENCE;                                  // FENCE
      32'b????????????_?????_001_?????_0001111: fmt = F_FENCEI;                                 // FENCE.I
      32'b0000001_?????_?????_???_?????_0110011: fmt = EXT_M ? F_M : F_ILL;                     // M
      32'b????????????_?????_001_?????_1110011: fmt = F_CSR;                                    // CSRRW
      32'b????????????_?????_010_?????_1110011: fmt = F_CSR;                                    // CSRRS
      32'b????????????_?????_011_?????_1110011: fmt = F_CSR;                                    // CSRRC
      32'b????????????_?????_101_?????_1110011: fmt = F_CSRI;                                   // CSRRWI
      32'b????????????_?????_110_?????_1110011: fmt = F_CSRI;                                   // CSRRSI
      32'b????????????_?????_111_?????_1110011: fmt = F_CSRI;                                   // CSRRCI
      32'b000000000000_00000_000_00000_1110011: fmt = F_ECALL;                                  // ECALL
      32'b000000000001_00000_000_00000_1110011: fmt = F_EBREAK;                                 // EBREAK
      32'b001100000010_00000_000_00000_1110011: fmt = F_MRET;                                   // MRET
      32'b000100000101_00000_000_00000_1110011: fmt = F_WFI;                                    // WFI
      default: fmt = F_ILL;
    endcase
    if ((fmt == F_CSR) || (fmt == F_CSRI)) begin
      if (!csr_there(w[31:20])) fmt = F_ILL;
      if ((w[31:30] == 2'b11) && ((w[13:12] == 2'b01) || (w[19:15] != 5'd0))) fmt = F_ILL;      // read-only
    end
  endtask

  // Immediates computed arithmetically, not by the bit wiring the RTL uses.
  function automatic logic [31:0] want_imm(input int f, input logic [31:0] w);
    int v;
    case (f)
      F_I, F_LOAD, F_JALR: v = $signed(w) >>> 20;
      F_S: v = (($signed(w) >>> 25) * 32) + int'(w[11:7]);
      F_B: v = (w[31] ? -4096 : 0) + int'(w[7]) * 2048 + int'(w[30:25]) * 32 + int'(w[11:8]) * 2;
      F_U, F_AUIPC: v = w & 32'hFFFF_F000;
      F_CSR: v = 0;
      F_CSRI: v = int'(w[19:15]);
      F_J: v = (w[31] ? -1048576 : 0) + int'(w[19:12]) * 4096 + int'(w[20]) * 2048 +
               int'(w[30:21]) * 2;
      default: v = w;
    endcase
    want_imm = v;
  endfunction

  task automatic expect_eq(input string what, input logic [31:0] got, input logic [31:0] want);
    checks++;
    if (got !== want) begin
      errors++;
      if (errors < 20) $display("decode_tb: insn %h err %b: %s got %h want %h", insn, fetch_err, what, got, want);
    end
  endtask

  task automatic check(input logic [31:0] w, input logic err);
    logic u_rd, u_rs1, u_rs2;
    insn = w; fetch_err = err;
    #1;
    lookup(w);
    u_rd  = (fmt == F_R) || (fmt == F_M) || (fmt == F_I) || (fmt == F_LOAD) || (fmt == F_JALR) ||
            (fmt == F_U) || (fmt == F_AUIPC) || (fmt == F_J) || (fmt == F_CSR) || (fmt == F_CSRI);
    u_rs1 = (fmt == F_R) || (fmt == F_M) || (fmt == F_I) || (fmt == F_LOAD) || (fmt == F_JALR) ||
            (fmt == F_S) || (fmt == F_B) || (fmt == F_CSR);
    u_rs2 = (fmt == F_R) || (fmt == F_M) || (fmt == F_S) || (fmt == F_B);
    if (RV32E && ((u_rd && w[11:7] > 15) || (u_rs1 && w[19:15] > 15) || (u_rs2 && w[24:20] > 15)))
      fmt = F_ILL;
    if (err || (fmt == F_ILL)) begin
      expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_EXC));
      expect_eq("cause", 32'(cause), err ? 32'd1 : 32'd2);
      expect_eq("regs", 32'({rd, rs1, rs2}), 32'd0);
      expect_eq("ct", 32'(ctrl.ct), 32'd0);
      expect_eq("md", 32'(ctrl.md), 32'd0);
      // The instruction word has to reach the result through 0 + immediate.
      expect_eq("imm", imm, w);
      expect_eq("pass", 32'({ctrl.alu_op, ctrl.opa_sel, ctrl.opb_sel}),
                32'({rvp_pkg::ALU_ADD, rvp_pkg::OPA_RS1, rvp_pkg::OPB_IMM}));
    end else if ((fmt == F_ECALL) || (fmt == F_EBREAK)) begin
      system_seen++;
      expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_EXC));
      expect_eq("cause", 32'(cause), (fmt == F_ECALL) ? 32'd11 : 32'd3);
      expect_eq("regs", 32'({rd, rs1, rs2}), 32'd0);
      expect_eq("ct", 32'(ctrl.ct), 32'd0);
      expect_eq("md", 32'(ctrl.md), 32'd0);
    end else begin
      legal_seen++;
      if (w[6:0] == 7'b1110011) system_seen++;
      case (fmt)
        F_CSR, F_CSRI: begin
          expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_CSR));
          expect_eq("csr", 32'(csr.addr), 32'(w[31:20]));
          expect_eq("csr op", 32'(csr.op), ((w[13:12] != 2'b01) && (w[19:15] == 5'd0)) ? 32'(rvp_pkg::CSR_READ) :
                    (w[13:12] == 2'b01) ? 32'(rvp_pkg::CSR_WRITE) :
                    (w[13:12] == 2'b10) ? 32'(rvp_pkg::CSR_SET) : 32'(rvp_pkg::CSR_CLEAR));
        end
        F_MRET:   expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_MRET));
        F_LOAD:   expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_LOAD));
        F_S:      expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_STORE));
        F_FENCEI: expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_FENCEI));
        default:  expect_eq("class", 32'(ctrl.cls), 32'(rvp_pkg::CLS_ORDINARY));
      endcase
      expect_eq("rd",  32'(rd),  u_rd  ? 32'(w[11:7])  : 32'd0);
      expect_eq("rs1", 32'(rs1), u_rs1 ? 32'(w[19:15]) : 32'd0);
      expect_eq("rs2", 32'(rs2), u_rs2 ? 32'(w[24:20]) : 32'd0);
      expect_eq("md",  32'(ctrl.md), (fmt == F_M) ? 32'd1 : 32'd0);
      expect_eq("ct",  32'(ctrl.ct), (fmt == F_B) ? 32'd1 : (fmt == F_J) ? 32'd2 :
                                     (fmt == F_JALR) ? 32'd3 : 32'd0);
      if (fmt != F_R && fmt != F_M && fmt != F_FENCE && fmt != F_FENCEI && fmt != F_MRET && fmt != F_WFI)
        expect_eq("imm", imm, want_imm(fmt, w));
      if (fmt == F_R || fmt == F_I) expect_eq("alu", 32'(ctrl.alu_op), 32'(aop));
      if (fmt != F_R && fmt != F_I && fmt != F_M && fmt != F_B && fmt != F_FENCE && fmt != F_FENCEI &&
          fmt != F_MRET && fmt != F_WFI)
        expect_eq("alu add", 32'(ctrl.alu_op), 32'(rvp_pkg::ALU_ADD));
      if (fmt != F_FENCE && fmt != F_FENCEI && fmt != F_MRET && fmt != F_WFI) begin
        expect_eq("opa", 32'(ctrl.opa_sel), ((fmt == F_AUIPC) || (fmt == F_J) || (fmt == F_JALR)) ? 32'd1 : 32'd0);
        if (fmt != F_B)
          expect_eq("opb", 32'(ctrl.opb_sel), ((fmt == F_R) || (fmt == F_M)) ? 32'd0 :
                                              ((fmt == F_J) || (fmt == F_JALR)) ? 32'd2 : 32'd1);
      end
      expect_eq("funct3", 32'(ctrl.funct3), 32'(w[14:12]));
    end
  endtask

  // A word with a legal major opcode and otherwise random bits, with the constrained fields
  // of shifts and register-register operations legal most of the time.
  function automatic logic [31:0] near_legal;
    logic [31:0] w;
    w = $urandom;
    case ($urandom % 12)
      0: w[6:0] = 7'b0110111;
      1: w[6:0] = 7'b0010111;
      2: w[6:0] = 7'b1101111;
      3: begin w[6:0] = 7'b1100111; w[14:12] = 3'b000; end
      4: w[6:0] = 7'b1100011;
      5: w[6:0] = 7'b0000011;
      6: w[6:0] = 7'b0100011;
      7: begin w[6:0] = 7'b0010011; w[31:25] = ($urandom % 2 == 0) ? 7'h00 : 7'h20; end
      8: w[6:0] = 7'b0010011;
      9: begin
        w[6:0] = 7'b0110011;
        case ($urandom % 3)
          0: w[31:25] = 7'h00;
          1: w[31:25] = 7'h20;
          default: w[31:25] = 7'h01;
        endcase
      end
      10: begin w[6:0] = 7'b0001111; w[14:13] = 2'b00; end
      default: w[6:0] = 7'b1110011;
    endcase
    near_legal = w;
  endfunction

  initial begin
    logic [31:0] w;
    check(32'h0000_0000, 1'b0);
    check(32'hFFFF_FFFF, 1'b0);
    // Every CSR address with every access form; every SYSTEM word with funct3 000, one bit off.
    for (int a = 0; a < 4096; a++) begin
      for (int f = 0; f < 8; f++) begin
        check({a[11:0], 5'd0, f[2:0], 5'd9, 7'h73}, 1'b0);
        check({a[11:0], 5'd6, f[2:0], 5'd0, 7'h73}, 1'b0);
      end
    end
    for (int b = 0; b < 32; b++) begin
      check(32'h0000_0073 ^ (32'd1 << b), 1'b0);
      check(32'h0010_0073 ^ (32'd1 << b), 1'b0);
      check(32'h3020_0073 ^ (32'd1 << b), 1'b0);
      check(32'h1050_0073 ^ (32'd1 << b), 1'b0);
    end
    for (int n = 0; n < 60000; n++) begin
      w = near_legal();
      check(w, 1'b0);
      check(w ^ (32'd1 << ($urandom % 32)), 1'b0);
      check($urandom, 1'b0);
      if (n % 16 == 0) check(w, 1'b1);
    end
    if (legal_seen < 20000) begin errors++; $display("decode_tb: only %0d legal words seen", legal_seen); end
    if (errors == 0) $display("UNIT PASS decode_tb RV32E=%0d EXT_M=%0d: %0d checks, %0d legal words, %0d of them SYSTEM", RV32E, EXT_M, checks, legal_seen, system_seen);
    else             $display("UNIT FAIL decode_tb RV32E=%0d EXT_M=%0d: %0d of %0d checks", RV32E, EXT_M, errors, checks);
    $finish;
  end
endmodule
