// rvp_pkg: opcodes, cause codes and the control-bundle types shared by the core modules.
// Implements the encodings of docs/spec.md sections 3.1 to 3.4 and the pipeline register
// fields of section 5.1. Items are used with explicit scope (rvp_pkg::name); section 7,
// rule 1 says why nothing is imported.

package rvp_pkg;

  // --- Major opcodes (instruction bits 6:0) ---------------------------------------------------
  parameter logic [6:0] OPC_LOAD     = 7'b0000011;
  parameter logic [6:0] OPC_MISC_MEM = 7'b0001111;
  parameter logic [6:0] OPC_OP_IMM   = 7'b0010011;
  parameter logic [6:0] OPC_AUIPC    = 7'b0010111;
  parameter logic [6:0] OPC_STORE    = 7'b0100011;
  parameter logic [6:0] OPC_OP       = 7'b0110011;
  parameter logic [6:0] OPC_LUI      = 7'b0110111;
  parameter logic [6:0] OPC_BRANCH   = 7'b1100011;
  parameter logic [6:0] OPC_JALR     = 7'b1100111;
  parameter logic [6:0] OPC_JAL      = 7'b1101111;

  // --- Synchronous exception causes (section 3.3) ---------------------------------------------
  parameter logic [4:0] CAUSE_INSN_MISALIGNED  = 5'd0;
  parameter logic [4:0] CAUSE_INSN_FAULT       = 5'd1;
  parameter logic [4:0] CAUSE_ILLEGAL          = 5'd2;
  parameter logic [4:0] CAUSE_LOAD_MISALIGNED  = 5'd4;
  parameter logic [4:0] CAUSE_LOAD_FAULT       = 5'd5;
  parameter logic [4:0] CAUSE_STORE_MISALIGNED = 5'd6;
  parameter logic [4:0] CAUSE_STORE_FAULT      = 5'd7;

  // --- Instruction class (section 5.1) --------------------------------------------------------
  // Flush-class instructions (section 5.2) commit alone and restart fetch from WB; the
  // encoding gives them the top bit. A carrier is an instruction that has lost every action
  // except the trap it takes when it reaches WB.
  typedef enum logic [2:0] {
    CLS_ORDINARY = 3'b000,   // ALU, branch, jump, FENCE, multiply and divide
    CLS_LOAD     = 3'b001,
    CLS_STORE    = 3'b010,
    CLS_CSR      = 3'b011,
    CLS_FENCEI   = 3'b100,
    CLS_MRET     = 3'b101,
    CLS_EXC      = 3'b110,   // exception carrier
    CLS_IRQ      = 3'b111    // interrupt carrier
  } class_e;

  // There are no functions here: inside a package function the Yosys front end needs
  // rvp_pkg::NAME (without the scope it silently makes an undriven wire) and Icarus Verilog
  // rejects that spelling. Modules define the helpers they need.

  // --- ALU ------------------------------------------------------------------------------------
  typedef enum logic [3:0] {
    ALU_ADD  = 4'd0,
    ALU_SUB  = 4'd1,
    ALU_SLL  = 4'd2,
    ALU_SLT  = 4'd3,
    ALU_SLTU = 4'd4,
    ALU_XOR  = 4'd5,
    ALU_SRL  = 4'd6,
    ALU_SRA  = 4'd7,
    ALU_OR   = 4'd8,
    ALU_AND  = 4'd9
  } alu_op_e;

  // Operand A is rs1 or the PC. An instruction that needs 0 there (LUI, a carrier) names x0
  // as rs1, which always reads 0, so no third mux input is needed.
  typedef enum logic {
    OPA_RS1 = 1'b0,
    OPA_PC  = 1'b1
  } opa_e;

  typedef enum logic [1:0] {
    OPB_RS2  = 2'd0,
    OPB_IMM  = 2'd1,
    OPB_FOUR = 2'd2
  } opb_e;

  // --- Control transfers ----------------------------------------------------------------------
  typedef enum logic [1:0] {
    CT_NONE   = 2'd0,
    CT_BRANCH = 2'd1,
    CT_JAL    = 2'd2,
    CT_JALR   = 2'd3
  } ct_e;

  // Branch conditions keep their funct3 encoding.
  parameter logic [2:0] BR_EQ  = 3'b000;
  parameter logic [2:0] BR_NE  = 3'b001;
  parameter logic [2:0] BR_LT  = 3'b100;
  parameter logic [2:0] BR_GE  = 3'b101;
  parameter logic [2:0] BR_LTU = 3'b110;
  parameter logic [2:0] BR_GEU = 3'b111;

  // Access sizes keep the low two bits of funct3.
  parameter logic [1:0] SZ_BYTE = 2'b00;
  parameter logic [1:0] SZ_HALF = 2'b01;
  parameter logic [1:0] SZ_WORD = 2'b10;

  // --- Decoder output: what EX has to do ------------------------------------------------------
  // For a carrier every field except cls and funct3 is at its inactive value, and the operand
  // selection (x0 + immediate) passes the immediate, which holds the instruction word, to the
  // result. funct3 is always the field of the instruction word: only class, ct and md give it
  // a meaning.
  typedef struct packed {
    class_e     cls;
    alu_op_e    alu_op;
    opa_e       opa_sel;
    opb_e       opb_sel;
    ct_e        ct;
    logic [2:0] funct3;       // branch condition, access size and sign, mul/div operation
    logic       md;           // multiply or divide (an ordinary instruction that waits in EX)
  } ctrl_t;

endpackage
