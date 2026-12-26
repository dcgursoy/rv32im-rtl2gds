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
  parameter logic [6:0] OPC_SYSTEM   = 7'b1110011;

  // SYSTEM instructions that are one single word
  parameter logic [31:0] INSN_ECALL  = 32'h0000_0073;
  parameter logic [31:0] INSN_EBREAK = 32'h0010_0073;
  parameter logic [31:0] INSN_MRET   = 32'h3020_0073;
  parameter logic [31:0] INSN_WFI    = 32'h1050_0073;

  // --- CSR addresses (section 3.2) ------------------------------------------------------------
  // The hardware performance monitors, which read 0, have address ranges of their own; the
  // decoder knows them.
  parameter logic [11:0] CSR_MSTATUS       = 12'h300;
  parameter logic [11:0] CSR_MISA          = 12'h301;
  parameter logic [11:0] CSR_MIE           = 12'h304;
  parameter logic [11:0] CSR_MTVEC         = 12'h305;
  parameter logic [11:0] CSR_MSTATUSH      = 12'h310;
  parameter logic [11:0] CSR_MCOUNTINHIBIT = 12'h320;
  parameter logic [11:0] CSR_MSCRATCH      = 12'h340;
  parameter logic [11:0] CSR_MEPC          = 12'h341;
  parameter logic [11:0] CSR_MCAUSE        = 12'h342;
  parameter logic [11:0] CSR_MTVAL         = 12'h343;
  parameter logic [11:0] CSR_MIP           = 12'h344;
  parameter logic [11:0] CSR_MCYCLE        = 12'hB00;
  parameter logic [11:0] CSR_MINSTRET      = 12'hB02;
  parameter logic [11:0] CSR_MCYCLEH       = 12'hB80;
  parameter logic [11:0] CSR_MINSTRETH     = 12'hB82;
  parameter logic [11:0] CSR_MVENDORID     = 12'hF11;
  parameter logic [11:0] CSR_MARCHID       = 12'hF12;
  parameter logic [11:0] CSR_MIMPID        = 12'hF13;
  parameter logic [11:0] CSR_MHARTID       = 12'hF14;
  parameter logic [11:0] CSR_MCONFIGPTR    = 12'hF15;

  // --- Synchronous exception causes (section 3.3) ---------------------------------------------
  parameter logic [4:0] CAUSE_INSN_MISALIGNED  = 5'd0;
  parameter logic [4:0] CAUSE_INSN_FAULT       = 5'd1;
  parameter logic [4:0] CAUSE_ILLEGAL          = 5'd2;
  parameter logic [4:0] CAUSE_BREAKPOINT       = 5'd3;
  parameter logic [4:0] CAUSE_LOAD_MISALIGNED  = 5'd4;
  parameter logic [4:0] CAUSE_LOAD_FAULT       = 5'd5;
  parameter logic [4:0] CAUSE_STORE_MISALIGNED = 5'd6;
  parameter logic [4:0] CAUSE_STORE_FAULT      = 5'd7;
  parameter logic [4:0] CAUSE_ECALL_M          = 5'd11;

  // --- Interrupt causes (section 3.4) ---------------------------------------------------------
  parameter logic [4:0] CAUSE_IRQ_SOFT  = 5'd3;
  parameter logic [4:0] CAUSE_IRQ_TIMER = 5'd7;
  parameter logic [4:0] CAUSE_IRQ_EXT   = 5'd11;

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

  // Operand A is rs1 or the PC. An instruction that needs 0 there (LUI, an exception carrier)
  // names x0 as rs1, which always reads 0, so no third mux input is needed.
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

  // --- CSR access -----------------------------------------------------------------------------
  // What a CSR instruction does to the register. READ is a set or clear without a write
  // (section 3.2): it changes nothing and is legal on a read-only register.
  typedef enum logic [1:0] {
    CSR_READ  = 2'd0,
    CSR_WRITE = 2'd1,
    CSR_SET   = 2'd2,
    CSR_CLEAR = 2'd3
  } csr_op_e;

  typedef struct packed {
    csr_op_e     op;
    logic [11:0] addr;
  } csr_acc_t;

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

  // --- Trace: the CSRs that have a group on the trace port (section 4.7) ----------------------
  // Used only where RVP_RVFI is defined.
  typedef struct packed {
    logic [31:0] mstatus;
    logic [31:0] misa;
    logic [31:0] mie;
    logic [31:0] mip;
    logic [31:0] mtvec;
    logic [31:0] mscratch;
    logic [31:0] mepc;
    logic [31:0] mcause;
    logic [31:0] mtval;
    logic [31:0] mcountinhibit;
    logic [63:0] mcycle;
    logic [63:0] minstret;
  } csr_trace_t;

endpackage
