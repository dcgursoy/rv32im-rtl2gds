#!/usr/bin/env python3
"""Turn an RV32 ELF file into the testbench memory image.

  elf2hex.py PROGRAM.elf OUT.hex [--flat]

OUT.hex is a $readmemh file indexed by {address bit 31, address bits 21:2}, the word index of
tb/tb_top.sv, or with --flat by address bits 31:2, as tb/tb_tiny_sys.sv wants it. Segments go
where they are loaded (their physical address). The address of the symbol tohost is written to OUT.args as a plusarg. Uses the
standard library only.
"""
import struct
import sys

BANK = 1 << 22


def word_index(addr):
    if addr & 0x7FC00000:
        raise SystemExit(f"elf2hex: address {addr:#010x} is outside the testbench RAM")
    return ((addr >> 31) << 20) | ((addr & (BANK - 1)) >> 2)


def main(elf_path, hex_path, flat):
    data = open(elf_path, "rb").read()
    if data[:4] != b"\x7fELF" or data[4] != 1 or data[5] != 1:
        raise SystemExit("elf2hex: not a little-endian 32-bit ELF file")
    phoff, shoff = struct.unpack_from("<II", data, 28)
    phentsize, phnum, shentsize, shnum = struct.unpack_from("<HHHH", data, 42)

    memory = {}
    for i in range(phnum):
        ptype, offset, _, paddr, filesz, _, _, _ = struct.unpack_from("<8I", data, phoff + i * phentsize)
        if ptype != 1:
            continue
        for k in range(filesz):
            a = paddr + k
            w = a & ~3
            memory[w] = memory.get(w, 0) | data[offset + k] << (8 * (a & 3))

    tohost = None
    for i in range(shnum):
        sh = struct.unpack_from("<10I", data, shoff + i * shentsize)
        if sh[1] != 2:                                  # SHT_SYMTAB
            continue
        strtab = struct.unpack_from("<10I", data, shoff + sh[6] * shentsize)
        for s in range(sh[5] // 16):
            name, value = struct.unpack_from("<II", data, sh[4] + s * 16)
            start = strtab[4] + name
            if data[start:data.index(b"\0", start)] == b"tohost":
                tohost = value

    with open(hex_path, "w") as f:
        expected = None
        for w in sorted(memory):
            idx = w >> 2 if flat else word_index(w)
            if idx != expected:
                f.write(f"@{idx:x}\n")
            f.write(f"{memory[w]:08x}\n")
            expected = idx + 1
    if tohost is None:
        raise SystemExit("elf2hex: the program has no symbol tohost")
    with open(hex_path.rsplit(".", 1)[0] + ".args", "w") as f:
        f.write(f"+tohost={tohost:08x}\n")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--flat"]
    if len(args) != 2:
        raise SystemExit(__doc__)
    main(*args, flat="--flat" in sys.argv)
