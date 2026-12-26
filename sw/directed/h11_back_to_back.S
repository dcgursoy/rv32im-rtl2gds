// H11: load or store in EX directly behind another memory instruction: the request is presented
//      in the cycle the older response arrives, at no cost.
// H19: load from an address written by a store just ahead: the new data, no hazard logic.
#include "test_m1.h"
TEST_BEGIN
  ROW(11)
  ROW(19)
  la   x9, buf
  li   x1, 0x11223344
  li   x2, 0xA5A5A5A5
  nop
  nop
  nop

  TEST(1)                       // four stores, then four loads, no lost cycle
  T_BEGIN
  sw   x1, 0(x9)
  sw   x2, 4(x9)
  sw   x9, 8(x9)
  sw   x0, 12(x9)
  lw   x7, 0(x9)
  lw   x8, 4(x9)
  lw   x10, 8(x9)
  lw   x11, 12(x9)
  T_END(8, 0, 0)
  CHECK_REG(x7, x1)
  CHECK_REG(x8, x2)
  CHECK_REG(x10, x9)
  CHECK(x11, 0)

  TEST(2)                       // store, load of the same word
  T_BEGIN
  sw   x2, 0(x9)
  lw   x7, 0(x9)
  sw   x1, 0(x9)
  lw   x8, 0(x9)
  T_END(4, 0, 0)
  CHECK_REG(x7, x2)
  CHECK_REG(x8, x1)

  TEST(3)                       // partial overwrite: bytes and halves of the word just written
  sw   x1, 0(x9)
  sb   x2, 1(x9)
  lw   x7, 0(x9)
  CHECK(x7, 0x1122A544)
  sh   x0, 2(x9)
  lw   x7, 0(x9)
  CHECK(x7, 0x0000A544)
  sb   x2, 3(x9)
  lb   x7, 3(x9)
  CHECK(x7, 0xFFFFFFA5)
  sb   x2, 0(x9)
  lhu  x7, 0(x9)
  CHECK(x7, 0xA5A5)
  sb   x1, 2(x9)
  lw   x7, 0(x9)
  CHECK(x7, 0xA544A5A5)

  TEST(4)                       // sub-word loads of every lane, signed and unsigned
  li   x7, 0x80FF7F01
  sw   x7, 0(x9)
  lb   x8, 0(x9);   CHECK(x8, 1)
  lb   x8, 1(x9);   CHECK(x8, 0x7F)
  lb   x8, 2(x9);   CHECK(x8, -1)
  lb   x8, 3(x9);   CHECK(x8, -128)
  lbu  x8, 2(x9);   CHECK(x8, 0xFF)
  lbu  x8, 3(x9);   CHECK(x8, 0x80)
  lh   x8, 0(x9);   CHECK(x8, 0x7F01)
  lh   x8, 2(x9);   CHECK(x8, 0xFFFF80FF)
  lhu  x8, 2(x9);   CHECK(x8, 0x80FF)

  TEST(5)                       // read, modify, write in a row
  li   x7, 0
  sw   x7, 0(x9)
  .rept 8
  lw   x7, 0(x9)
  addi x7, x7, 3
  sw   x7, 0(x9)
  .endr
  lw   x8, 0(x9)
  CHECK(x8, 24)

  TEST(6)                       // copy loop, loads and stores interleaved
  la   x7, src
  addi x8, x9, 0
  li   x10, 8
1:lw   x11, 0(x7)
  addi x10, x10, -1
  sw   x11, 0(x8)
  addi x7, x7, 4
  addi x8, x8, 4
  bnez x10, 1b
  lw   x11, 0(x9);  CHECK(x11, 0x10000001)
  lw   x11, 16(x9); CHECK(x11, 0x50000005)
  lw   x11, 28(x9); CHECK(x11, 0x80000008)

  TEST(7)                       // negative offsets and the ends of the offset range
  addi x7, x9, 2047
  addi x7, x7, 1
  sw   x1, -2048(x7)
  lw   x8, 0(x9)
  CHECK_REG(x8, x1)
  addi x7, x9, -2044
  sw   x2, 2044(x7)
  lw   x8, 2044(x7)
  CHECK_REG(x8, x2)
TEST_END
buf: .word 0, 0, 0, 0, 0, 0, 0, 0
src: .word 0x10000001, 0x20000002, 0x30000003, 0x40000004
     .word 0x50000005, 0x60000006, 0x70000007, 0x80000008
