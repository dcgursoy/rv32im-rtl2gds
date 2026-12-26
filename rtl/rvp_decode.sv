// rvp_decode: instruction decoder and immediate generator, combinational
// (docs/spec.md sections 3.1 and 5.4).
//
// Everything section 3.1 does not list as legal leaves here as an exception carrier with
// cause 2, whose immediate is the instruction word (it becomes mtval). An instruction whose
// fetch failed becomes a carrier with cause 1, ECALL one with cause 11 and EBREAK one with
// cause 3. A carrier names no register and has no action.
//
// A CSR instruction passes its write operand, rs1 or the zero-extended immediate, through the
// ALU as x0 + immediate or rs1 + 0. The access itself happens in WB (rvp_csr.sv), but whether
// the address exists and may be written is decided here.
//
// rs1_o and rs2_o are 0 when the instruction does not read that operand, so the hazard logic
// and the trace port need no separate "used" flags: x0 never causes a hazard and reads 0.

module rvp_decode #(
  parameter bit RV32E = 1'b0,
  parameter bit EXT_M = 1'b1
) (
  input  logic [31:0]    insn_i,
  input  logic           fetch_err_i,
  output rvp_pkg::ctrl_t ctrl_o,
  output rvp_pkg::csr_acc_t csr_o,    // meaningful for a CSR instruction only
  output logic [31:0]    imm_o,
  output logic [4:0]     rd_o,        // 0 when no register is written
  output logic [4:0]     rs1_o,
  output logic [4:0]     rs2_o,
  output logic [4:0]     cause_o      // meaningful for an exception carrier only
);

  logic [6:0] opcode, funct7;
  logic [2:0] funct3;

  assign opcode = insn_i[6:0];
  assign funct3 = insn_i[14:12];
  assign funct7 = insn_i[31:25];

  // --- Immediates -----------------------------------------------------------------------------
  logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;

  assign imm_i = {{20{insn_i[31]}}, insn_i[31:20]};
  assign imm_s = {{20{insn_i[31]}}, insn_i[31:25], insn_i[11:7]};
  assign imm_b = {{19{insn_i[31]}}, insn_i[31], insn_i[7], insn_i[30:25], insn_i[11:8], 1'b0};
  assign imm_u = {insn_i[31:12], 12'b0};
  assign imm_j = {{11{insn_i[31]}}, insn_i[31], insn_i[19:12], insn_i[20], insn_i[30:21], 1'b0};

  // --- CSR access (section 3.2) ---------------------------------------------------------------
  logic csr_exists, csr_writes, csr_legal;

  always_comb begin
    case (insn_i[31:20])
      rvp_pkg::CSR_MSTATUS, rvp_pkg::CSR_MISA, rvp_pkg::CSR_MIE, rvp_pkg::CSR_MTVEC,
      rvp_pkg::CSR_MSTATUSH, rvp_pkg::CSR_MCOUNTINHIBIT, rvp_pkg::CSR_MSCRATCH,
      rvp_pkg::CSR_MEPC, rvp_pkg::CSR_MCAUSE, rvp_pkg::CSR_MTVAL, rvp_pkg::CSR_MIP,
      rvp_pkg::CSR_MCYCLE, rvp_pkg::CSR_MCYCLEH, rvp_pkg::CSR_MINSTRET,
      rvp_pkg::CSR_MINSTRETH, rvp_pkg::CSR_MVENDORID, rvp_pkg::CSR_MARCHID,
      rvp_pkg::CSR_MIMPID, rvp_pkg::CSR_MHARTID, rvp_pkg::CSR_MCONFIGPTR: csr_exists = 1'b1;
      default:
        // mhpmevent3 to 31 (0x323), mhpmcounter3 to 31 (0xB03) and their high halves (0xB83)
        csr_exists = ((insn_i[31:25] == 7'b0011_001) || (insn_i[31:25] == 7'b1011_000) ||
                      (insn_i[31:25] == 7'b1011_100)) && (insn_i[24:20] >= 5'd3);
    endcase
  end

  // CSRRW and CSRRWI always write; the others only if rs1 is not x0 or the immediate not 0.
  assign csr_writes = (funct3[1:0] == 2'b01) || (insn_i[19:15] != 5'd0);
  assign csr_legal  = csr_exists && !(csr_writes && (insn_i[31:30] == 2'b11));

  always_comb begin
    csr_o.addr = insn_i[31:20];
    if (!csr_writes) begin
      csr_o.op = rvp_pkg::CSR_READ;
    end else begin
      case (funct3[1:0])
        2'b10:   csr_o.op = rvp_pkg::CSR_SET;
        2'b11:   csr_o.op = rvp_pkg::CSR_CLEAR;
        default: csr_o.op = rvp_pkg::CSR_WRITE;
      endcase
    end
  end

  // --- Decode ---------------------------------------------------------------------------------
  // legal, and which register fields the format uses, before the RV32E and fetch-error checks
  logic           legal, use_rd, use_rs1, use_rs2;
  logic           env_call, env_break;      // ECALL, EBREAK: legal, but they always trap
  rvp_pkg::ctrl_t ctrl;
  logic [31:0]    imm;

  // funct3 of a register-register or register-immediate operation, to the ALU operation.
  // alt is instruction bit 30 where the encoding gives it a meaning.
  function automatic rvp_pkg::alu_op_e alu_decode(input logic alt, input logic [2:0] f3);
    case ({alt, f3})
      4'b0_000: alu_decode = rvp_pkg::ALU_ADD;
      4'b1_000: alu_decode = rvp_pkg::ALU_SUB;
      4'b0_001: alu_decode = rvp_pkg::ALU_SLL;
      4'b0_010: alu_decode = rvp_pkg::ALU_SLT;
      4'b0_011: alu_decode = rvp_pkg::ALU_SLTU;
      4'b0_100: alu_decode = rvp_pkg::ALU_XOR;
      4'b0_101: alu_decode = rvp_pkg::ALU_SRL;
      4'b1_101: alu_decode = rvp_pkg::ALU_SRA;
      4'b0_110: alu_decode = rvp_pkg::ALU_OR;
      4'b0_111: alu_decode = rvp_pkg::ALU_AND;
      default:  alu_decode = rvp_pkg::ALU_ADD;   // encodings the caller rejects as illegal
    endcase
  endfunction

  always_comb begin
    legal        = 1'b0;
    use_rd       = 1'b0;
    use_rs1      = 1'b0;
    use_rs2      = 1'b0;
    env_call     = 1'b0;
    env_break    = 1'b0;
    ctrl.cls     = rvp_pkg::CLS_ORDINARY;
    ctrl.alu_op  = rvp_pkg::ALU_ADD;
    ctrl.opa_sel = rvp_pkg::OPA_RS1;
    ctrl.opb_sel = rvp_pkg::OPB_IMM;
    ctrl.ct      = rvp_pkg::CT_NONE;
    ctrl.funct3  = funct3;
    ctrl.md      = 1'b0;
    imm          = imm_i;

    case (opcode)
      rvp_pkg::OPC_LUI: begin
        legal  = 1'b1;
        use_rd = 1'b1;
        imm    = imm_u;
      end

      rvp_pkg::OPC_AUIPC: begin
        legal        = 1'b1;
        use_rd       = 1'b1;
        ctrl.opa_sel = rvp_pkg::OPA_PC;
        imm          = imm_u;
      end

      // Jumps: the ALU computes the link value pc + 4, the target adder uses the immediate.
      rvp_pkg::OPC_JAL: begin
        legal        = 1'b1;
        use_rd       = 1'b1;
        ctrl.opa_sel = rvp_pkg::OPA_PC;
        ctrl.opb_sel = rvp_pkg::OPB_FOUR;
        ctrl.ct      = rvp_pkg::CT_JAL;
        imm          = imm_j;
      end

      rvp_pkg::OPC_JALR: begin
        legal        = (funct3 == 3'b000);
        use_rd       = 1'b1;
        use_rs1      = 1'b1;
        ctrl.opa_sel = rvp_pkg::OPA_PC;
        ctrl.opb_sel = rvp_pkg::OPB_FOUR;
        ctrl.ct      = rvp_pkg::CT_JALR;
      end

      rvp_pkg::OPC_BRANCH: begin
        legal        = (funct3[2:1] != 2'b01);
        use_rs1      = 1'b1;
        use_rs2      = 1'b1;
        ctrl.opb_sel = rvp_pkg::OPB_RS2;
        ctrl.ct      = rvp_pkg::CT_BRANCH;
        imm          = imm_b;
      end

      rvp_pkg::OPC_LOAD: begin
        legal    = (funct3 == 3'b000) || (funct3 == 3'b001) || (funct3 == 3'b010) ||
                   (funct3 == 3'b100) || (funct3 == 3'b101);
        use_rd   = 1'b1;
        use_rs1  = 1'b1;
        ctrl.cls = rvp_pkg::CLS_LOAD;
      end

      rvp_pkg::OPC_STORE: begin
        legal    = (funct3 == 3'b000) || (funct3 == 3'b001) || (funct3 == 3'b010);
        use_rs1  = 1'b1;
        use_rs2  = 1'b1;
        ctrl.cls = rvp_pkg::CLS_STORE;
        imm      = imm_s;
      end

      rvp_pkg::OPC_OP_IMM: begin
        // Bits 31:25 are part of the immediate except for the shifts, where they must be
        // 0000000, or 0100000 for SRAI. A shift amount is taken from imm[4:0] by the ALU.
        case (funct3)
          3'b001:  legal = (funct7 == 7'b0000000);
          3'b101:  legal = (funct7 == 7'b0000000) || (funct7 == 7'b0100000);
          default: legal = 1'b1;
        endcase
        use_rd      = 1'b1;
        use_rs1     = 1'b1;
        ctrl.alu_op = alu_decode((funct3 == 3'b101) && insn_i[30], funct3);
      end

      rvp_pkg::OPC_OP: begin
        use_rd       = 1'b1;
        use_rs1      = 1'b1;
        use_rs2      = 1'b1;
        ctrl.opb_sel = rvp_pkg::OPB_RS2;
        case (funct7)
          7'b0000000: begin
            legal       = 1'b1;
            ctrl.alu_op = alu_decode(1'b0, funct3);
          end
          7'b0100000: begin
            legal       = (funct3 == 3'b000) || (funct3 == 3'b101);
            ctrl.alu_op = alu_decode(1'b1, funct3);
          end
          7'b0000001: begin
            legal   = EXT_M;
            ctrl.md = EXT_M;
          end
          default: legal = 1'b0;
        endcase
      end

      // FENCE is a no-op. Its other fields, and those of FENCE.I, are ignored.
      rvp_pkg::OPC_MISC_MEM: begin
        legal = (funct3 == 3'b000) || (funct3 == 3'b001);
        if (funct3 == 3'b001) ctrl.cls = rvp_pkg::CLS_FENCEI;
      end

      // funct3 = 000 holds four instructions that are single words; 100 is not used. WFI is a
      // no-op: x0 + immediate, with no destination.
      rvp_pkg::OPC_SYSTEM: begin
        case (funct3)
          3'b000: begin
            env_call  = (insn_i == rvp_pkg::INSN_ECALL);
            env_break = (insn_i == rvp_pkg::INSN_EBREAK);
            legal     = env_call || env_break || (insn_i == rvp_pkg::INSN_MRET) ||
                        (insn_i == rvp_pkg::INSN_WFI);
            if (insn_i == rvp_pkg::INSN_MRET) ctrl.cls = rvp_pkg::CLS_MRET;
          end
          3'b100: legal = 1'b0;
          default: begin
            legal    = csr_legal;
            use_rd   = 1'b1;
            use_rs1  = !funct3[2];
            ctrl.cls = rvp_pkg::CLS_CSR;
            imm      = funct3[2] ? {27'd0, insn_i[19:15]} : 32'd0;
          end
        endcase
      end

      default: legal = 1'b0;
    endcase
  end

  // --- Register fields above 15 are illegal with RV32E ----------------------------------------
  logic bad_reg;
  assign bad_reg = RV32E && ((use_rd  && insn_i[11]) ||
                             (use_rs1 && insn_i[19]) ||
                             (use_rs2 && insn_i[24]));

  // --- Result, or an exception carrier --------------------------------------------------------
  logic carrier;
  assign carrier = fetch_err_i || !legal || bad_reg || env_call || env_break;

  always_comb begin
    ctrl_o = ctrl;
    imm_o  = imm;
    if (carrier) begin
      ctrl_o.cls     = rvp_pkg::CLS_EXC;
      ctrl_o.alu_op  = rvp_pkg::ALU_ADD;
      ctrl_o.opa_sel = rvp_pkg::OPA_RS1;
      ctrl_o.opb_sel = rvp_pkg::OPB_IMM;
      ctrl_o.ct      = rvp_pkg::CT_NONE;
      ctrl_o.md      = 1'b0;
      imm_o          = insn_i;
    end
  end

  always_comb begin
    if (fetch_err_i) begin
      cause_o = rvp_pkg::CAUSE_INSN_FAULT;
    end else if (env_call) begin
      cause_o = rvp_pkg::CAUSE_ECALL_M;
    end else if (env_break) begin
      cause_o = rvp_pkg::CAUSE_BREAKPOINT;
    end else begin
      cause_o = rvp_pkg::CAUSE_ILLEGAL;
    end
  end

  assign rd_o  = (use_rd  && !carrier) ? insn_i[11:7]  : 5'd0;
  assign rs1_o = (use_rs1 && !carrier) ? insn_i[19:15] : 5'd0;
  assign rs2_o = (use_rs2 && !carrier) ? insn_i[24:20] : 5'd0;

endmodule
