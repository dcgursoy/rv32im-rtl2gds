// Configuration header for the group E architecture tests on the TINY core. The framework
// generates this file from its configuration database, which has no RV32E; this one is
// written by hand in the same form (docs/verification.md section 3).
#ifndef RVP_ACT4_TINY_CONFIG_H
#define RVP_ACT4_TINY_CONFIG_H

#define E_SUPPORTED
#define SM_SUPPORTED
#define SM1P11P0_SUPPORTED
#define ZIFENCEI_SUPPORTED
#define ZIFENCEI2P0_SUPPORTED

#define UDB_MXLEN 32
#define UDB_MXLEN_32
#define UDB_PHYS_ADDR_WIDTH 32
#define UDB_PHYS_ADDR_WIDTH_32
#define UDB_M_MODE_ENDIANNESS_LITTLE
#define UDB_MISALIGNED_LDST_EXCEPTION_PRIORITY_HIGH
#define UDB_PRECISE_SYNCHRONOUS_EXCEPTIONS
#define UDB_TRAP_ON_UNIMPLEMENTED_INSTRUCTION
#define UDB_TRAP_ON_RESERVED_INSTRUCTION
#define UDB_NUM_PMP_ENTRIES 0
#define UDB_NUM_PMP_ENTRIES_0
#define UDB_HPM_COUNTER_EN_MASK 0x0
#define UDB_MCOUNTENABLE_EN_MASK 0x0
#define UDB_MTVEC_MODES_0

#endif
