#!/usr/bin/env python3
"""The two checksums of sw/directed/corner_values.S, from the definitions of the operations in the
unprivileged specification. Prints them; the test holds the values."""

M = 0xFFFFFFFF
VALUES = [0, 1, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000, 0x5A3C96E1]


def s(x):
    return x - (1 << 32) if x >> 31 else x


def quotient(a, b):                    # signed, rounds towards zero
    q = abs(a) // abs(b)
    return -q if (a < 0) != (b < 0) else q


BASE = {
    "add": lambda a, b: a + b, "sub": lambda a, b: a - b, "sll": lambda a, b: a << (b & 31),
    "slt": lambda a, b: s(a) < s(b), "sltu": lambda a, b: a < b, "xor": lambda a, b: a ^ b,
    "srl": lambda a, b: a >> (b & 31), "sra": lambda a, b: s(a) >> (b & 31),
    "or": lambda a, b: a | b, "and": lambda a, b: a & b,
}
MULDIV = {
    "mul": lambda a, b: a * b, "mulh": lambda a, b: s(a) * s(b) >> 32,
    "mulhsu": lambda a, b: s(a) * b >> 32, "mulhu": lambda a, b: a * b >> 32,
    "div": lambda a, b: quotient(s(a), s(b)) if b else M, "divu": lambda a, b: a // b if b else M,
    "rem": lambda a, b: s(a) - s(b) * quotient(s(a), s(b)) if b else a, "remu": lambda a, b: a % b if b else a,
}
BRANCH = [lambda a, b: a == b, lambda a, b: a != b, lambda a, b: s(a) < s(b), lambda a, b: s(a) >= s(b),
          lambda a, b: a < b, lambda a, b: a >= b]


def checksum(ext_m):
    acc = 0

    def fold(x):
        nonlocal acc
        acc = ((acc << 1 | acc >> 31) + int(x)) & M
    for a in VALUES:
        for imm in (0, 1, -1, 2047, -2048):
            for op in ("add", "slt", "sltu", "xor", "or", "and"):
                fold(BASE[op](a, imm & M) & M)
        for sh in (0, 1, 31):
            for op in ("sll", "srl", "sra"):
                fold(BASE[op](a, sh) & M)
        for b in VALUES:
            for f in list(BASE.values()) + (list(MULDIV.values()) if ext_m else []):
                fold(f(a, b) & M)
            for f in BRANCH:
                fold(f(a, b))
    return acc


print(f"#define SUM_I 0x{checksum(False):08X}\n#define SUM_M 0x{checksum(True):08X}")
