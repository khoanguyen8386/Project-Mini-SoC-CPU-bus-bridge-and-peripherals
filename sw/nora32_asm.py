#!/usr/bin/env python3
"""
Nora32 v2.0 - Self-Contained Two-Pass MIPS32 Assembler
Supports labels, comments (# and //), .org, .word, .asciiz, pseudo-ops
(move, li, la, nop), and all Nora32 v2.0 MIPS32 instructions.

Outputs:
  - sw/firmware.hex       (2048 x 32-bit hex words for Icarus Verilog $readmemh)
  - sw/firmware.mif       (32-bit Quartus MIF)
  - sw/firmware_b0..b3.mif (4 x 8-bit byte-lane MIFs for Cyclone IV M9K init)
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

SRAM_WORDS = 2048  # 8 KB

REG_MAP = {
    "$zero": 0, "$0": 0,
    "$at": 1, "$1": 1,
    "$v0": 2, "$2": 2, "$v1": 3, "$3": 3,
    "$a0": 4, "$4": 4, "$a1": 5, "$5": 5, "$a2": 6, "$6": 6, "$a3": 7, "$7": 7,
    "$t0": 8, "$8": 8, "$t1": 9, "$9": 9, "$t2": 10, "$10": 10, "$t3": 11, "$11": 11,
    "$t4": 12, "$12": 12, "$t5": 13, "$13": 13, "$t6": 14, "$14": 14, "$t7": 15, "$15": 15,
    "$s0": 16, "$16": 16, "$s1": 17, "$17": 17, "$s2": 18, "$18": 18, "$s3": 19, "$19": 19,
    "$s4": 20, "$20": 20, "$s5": 21, "$21": 21, "$s6": 22, "$22": 22, "$s7": 23, "$23": 23,
    "$t8": 24, "$24": 24, "$t9": 25, "$25": 25,
    "$k0": 26, "$26": 26, "$k1": 27, "$27": 27,
    "$gp": 28, "$28": 28, "$sp": 29, "$29": 29, "$fp": 30, "$30": 30, "$ra": 31, "$31": 31,
}

R_FUNCTS = {
    "sll": 0x00, "srl": 0x02, "sra": 0x03, "jr": 0x08,
    "add": 0x20, "addu": 0x21, "sub": 0x22, "subu": 0x23,
    "and": 0x24, "or": 0x25, "xor": 0x26, "nor": 0x27,
    "slt": 0x2A, "sltu": 0x2B,
}

I_OPCODES = {
    "beq": 0x04, "bne": 0x05,
    "addi": 0x08, "addiu": 0x09, "slti": 0x0A, "sltiu": 0x0B,
    "andi": 0x0C, "ori": 0x0D, "xori": 0x0E, "lui": 0x0F,
    "lb": 0x20, "lh": 0x21, "lw": 0x23, "lbu": 0x24, "lhu": 0x25,
    "sb": 0x28, "sh": 0x29, "sw": 0x2B,
}

J_OPCODES = {"j": 0x02, "jal": 0x03}


def strip_comment(line: str) -> str:
    in_str = False
    out = []
    i = 0
    while i < len(line):
        ch = line[i]
        if ch == '"' and (i == 0 or line[i - 1] != "\\"):
            in_str = not in_str
            out.append(ch)
            i += 1
            continue
        if not in_str:
            if ch == "#":
                break
            if ch == "/" and i + 1 < len(line) and line[i + 1] == "/":
                break
        out.append(ch)
        i += 1
    return "".join(out).strip()


def parse_reg(tok: str) -> int:
    t = tok.strip().lower()
    if t not in REG_MAP:
        raise ValueError(f"Unknown register: {tok}")
    return REG_MAP[t]


def parse_imm(tok: str, labels: dict[str, int] | None = None) -> int:
    t = tok.strip()
    if labels is not None and t in labels:
        return labels[t]
    return int(t, 0)


def split_args(arg_str: str) -> list[str]:
    if not arg_str.strip():
        return []
    return [a.strip() for a in arg_str.split(",")]


def parse_mem_operand(tok: str, labels: dict[str, int]) -> tuple[int, int]:
    m = re.fullmatch(r"([^()]+)?\(\s*(\$\w+)\s*\)", tok.strip())
    if not m:
        raise ValueError(f"Invalid memory operand: {tok}")
    off_str, reg_str = m.group(1), m.group(2)
    off = parse_imm(off_str, labels) if off_str else 0
    return off, parse_reg(reg_str)


def decode_c_string(literal: str) -> bytes:
    m = re.fullmatch(r'"(.*)"', literal.strip())
    if not m:
        raise ValueError(f"Invalid string literal: {literal}")
    raw = m.group(1)
    decoded = bytes(raw, "utf-8").decode("unicode_escape").encode("latin1")
    return decoded + b"\x00"


def encode_r(rs: int, rt: int, rd: int, shamt: int, funct: int) -> int:
    return ((rs & 0x1F) << 21) | ((rt & 0x1F) << 16) | ((rd & 0x1F) << 11) | ((shamt & 0x1F) << 6) | (funct & 0x3F)


def encode_i(op: int, rs: int, rt: int, imm: int) -> int:
    return ((op & 0x3F) << 26) | ((rs & 0x1F) << 21) | ((rt & 0x1F) << 16) | (imm & 0xFFFF)


def encode_j(op: int, target_byte_addr: int) -> int:
    return ((op & 0x3F) << 26) | ((target_byte_addr >> 2) & 0x03FFFFFF)


def expand_pseudo(mnem: str, arg_str: str) -> list[tuple[str, str]]:
    m = mnem.lower()
    args = split_args(arg_str)
    if m == "nop":
        return [("sll", "$zero, $zero, 0")]
    if m == "move":
        if len(args) != 2:
            raise ValueError(f"move expects 2 operands, got: {arg_str}")
        return [("addu", f"{args[0]}, {args[1]}, $zero")]
    if m == "li":
        if len(args) != 2:
            raise ValueError(f"li expects 2 operands, got: {arg_str}")
        # Always expand 2 instructions in pass 1 for stable label addresses
        rd, imm_tok = args[0], args[1]
        return [("__li_hi", f"{rd}, {imm_tok}"), ("__li_lo", f"{rd}, {imm_tok}")]
    if m == "la":
        if len(args) != 2:
            raise ValueError(f"la expects 2 operands, got: {arg_str}")
        rd, sym = args[0], args[1]
        return [("__li_hi", f"{rd}, {sym}"), ("__li_lo", f"{rd}, {sym}")]
    return [(m, arg_str)]


def assemble(src_text: str) -> tuple[list[int], dict[str, int]]:
    items: list[tuple[int, int, str, str]] = []  # (lineno, pc, mnem, arg_str)
    labels: dict[str, int] = {}
    pc = 0

    # Pass 1: Collect labels and expand pseudo-instructions
    for lineno, raw_line in enumerate(src_text.splitlines(), start=1):
        line = strip_comment(raw_line)
        if not line:
            continue

        while ":" in line:
            lbl, rest = line.split(":", 1)
            lbl = lbl.strip()
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", lbl):
                if lbl in labels:
                    raise ValueError(f"Line {lineno}: duplicate label '{lbl}'")
                labels[lbl] = pc
                line = rest.strip()
            else:
                break

        if not line:
            continue

        parts = line.split(None, 1)
        mnem = parts[0].lower()
        arg_str = parts[1].strip() if len(parts) > 1 else ""

        if mnem == ".org":
            new_pc = parse_imm(arg_str)
            if new_pc % 4 != 0 or new_pc < 0 or new_pc >= SRAM_WORDS * 4:
                raise ValueError(f"Line {lineno}: invalid .org address {arg_str}")
            pc = new_pc
        elif mnem == ".word":
            vals = split_args(arg_str)
            for v in vals:
                items.append((lineno, pc, ".word", v))
                pc += 4
        elif mnem == ".asciiz":
            data = decode_c_string(arg_str)
            # Pad to 4-byte word boundary
            while len(data) % 4 != 0:
                data += b"\x00"
            for i in range(0, len(data), 4):
                word = int.from_bytes(data[i:i + 4], "little")
                items.append((lineno, pc, ".word", f"0x{word:08X}"))
                pc += 4
        else:
            for em, ea in expand_pseudo(mnem, arg_str):
                items.append((lineno, pc, em, ea))
                pc += 4

    # Pass 2: Encode machine words
    mem = [0] * SRAM_WORDS
    max_word = 0
    for lineno, ipc, mnem, arg_str in items:
        idx = ipc >> 2
        if idx < 0 or idx >= SRAM_WORDS:
            raise ValueError(f"Line {lineno}: address 0x{ipc:08X} exceeds 8 KB SRAM")
        max_word = max(max_word, idx)

        if mnem == ".word":
            word = parse_imm(arg_str, labels) & 0xFFFFFFFF
        elif mnem == "__li_hi":
            args = split_args(arg_str)
            rt = parse_reg(args[0])
            val = parse_imm(args[1], labels) & 0xFFFFFFFF
            word = encode_i(I_OPCODES["lui"], 0, rt, (val >> 16) & 0xFFFF)
        elif mnem == "__li_lo":
            args = split_args(arg_str)
            rt = parse_reg(args[0])
            val = parse_imm(args[1], labels) & 0xFFFFFFFF
            word = encode_i(I_OPCODES["ori"], rt, rt, val & 0xFFFF)
        elif mnem == "eret":
            word = 0x42000018
        elif mnem in R_FUNCTS:
            args = split_args(arg_str)
            funct = R_FUNCTS[mnem]
            if mnem in ("sll", "srl", "sra"):
                rd, rt, sh = parse_reg(args[0]), parse_reg(args[1]), parse_imm(args[2])
                word = encode_r(0, rt, rd, sh, funct)
            elif mnem == "jr":
                rs = parse_reg(args[0])
                word = encode_r(rs, 0, 0, 0, funct)
            else:
                rd, rs, rt = parse_reg(args[0]), parse_reg(args[1]), parse_reg(args[2])
                word = encode_r(rs, rt, rd, 0, funct)
        elif mnem in I_OPCODES:
            args = split_args(arg_str)
            op = I_OPCODES[mnem]
            if mnem == "lui":
                rt = parse_reg(args[0])
                imm = parse_imm(args[1], labels)
                word = encode_i(op, 0, rt, imm)
            elif mnem in ("lw", "lh", "lhu", "lb", "lbu", "sw", "sh", "sb"):
                rt = parse_reg(args[0])
                off, rs = parse_mem_operand(args[1], labels)
                word = encode_i(op, rs, rt, off)
            elif mnem in ("beq", "bne"):
                rs, rt = parse_reg(args[0]), parse_reg(args[1])
                target = parse_imm(args[2], labels)
                rel = (target - (ipc + 4)) >> 2
                if rel < -32768 or rel > 32767:
                    raise ValueError(f"Line {lineno}: branch target out of range")
                word = encode_i(op, rs, rt, rel)
            else:
                rt, rs = parse_reg(args[0]), parse_reg(args[1])
                imm = parse_imm(args[2], labels)
                word = encode_i(op, rs, rt, imm)
        elif mnem in J_OPCODES:
            target = parse_imm(arg_str.strip(), labels)
            word = encode_j(J_OPCODES[mnem], target)
        else:
            raise ValueError(f"Line {lineno}: unsupported mnemonic '{mnem}'")

        mem[idx] = word

    print(f"Assembled OK: peak word index = {max_word} ({(max_word + 1) * 4} bytes / {SRAM_WORDS * 4} bytes).")
    return mem, labels


def write_outputs(mem: list[int], out_dir: Path) -> None:
    hex_path = out_dir / "firmware.hex"
    with hex_path.open("w", encoding="ascii", newline="\n") as f:
        for w in mem:
            f.write(f"{w:08X}\n")

    mif_path = out_dir / "firmware.mif"
    with mif_path.open("w", encoding="ascii", newline="\n") as f:
        f.write("-- Nora32 v2.0 8 KB On-Chip SRAM Image (2048 x 32-bit)\n")
        f.write("WIDTH=32;\nDEPTH=2048;\n\nADDRESS_RADIX=HEX;\nDATA_RADIX=HEX;\n\nCONTENT BEGIN\n")
        for idx, w in enumerate(mem):
            f.write(f"    {idx:03X} : {w:08X};\n")
        f.write("END;\n")

    # Emit 4 x 8-bit byte-lane MIFs matching Cyclone IV M9K byte arrays
    for lane in range(4):
        shift = lane * 8
        lane_path = out_dir / f"firmware_b{lane}.mif"
        with lane_path.open("w", encoding="ascii", newline="\n") as f:
            f.write(f"-- Nora32 v2.0 SRAM Byte Lane {lane} (2048 x 8-bit)\n")
            f.write("WIDTH=8;\nDEPTH=2048;\n\nADDRESS_RADIX=HEX;\nDATA_RADIX=HEX;\n\nCONTENT BEGIN\n")
            for idx, w in enumerate(mem):
                f.write(f"    {idx:03X} : {(w >> shift) & 0xFF:02X};\n")
            f.write("END;\n")


def main() -> None:
    if len(sys.argv) < 2:
        print("Usage: python sw/nora32_asm.py <source.asm> [output_dir]")
        sys.exit(1)

    src_path = Path(sys.argv[1]).resolve()
    out_dir = Path(sys.argv[2]).resolve() if len(sys.argv) >= 3 else src_path.parent
    mem, _ = assemble(src_path.read_text(encoding="utf-8"))
    write_outputs(mem, out_dir)
    print(f"Wrote firmware.hex, firmware.mif, and firmware_b0..b3.mif to {out_dir}")


if __name__ == "__main__":
    main()
