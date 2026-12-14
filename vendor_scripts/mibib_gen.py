#!/usr/bin/env python3
"""Generate, inspect, and verify IPQ5332 (Xiaomi RD15) 0:MIBIB NAND partition images."""

import argparse
import hashlib
import struct
import sys
from pathlib import Path

PAGE_SIZE = 2048
BLOCK_SIZE = 128 * 1024
MIBIB_PART_SIZE = 8 * BLOCK_SIZE  # 1 MiB (0x100000)
DEFAULT_TOTAL_BLOCKS = 1024       # 128 MiB NAND (0x400 blocks)
MAX_PARTITIONS = 32

MBN_HEADER_MAGIC1 = 0xFE569FAC
MBN_HEADER_MAGIC2 = 0xCD7F127A
MBN_HEADER_VERSION = 4

SYS_TABLE_MAGIC1 = 0x55EE73AA
SYS_TABLE_MAGIC2 = 0xE35EBDDB
USR_TABLE_MAGIC1 = 0xAA7D1B9A
USR_TABLE_MAGIC2 = 0x1F7D48BC
TABLE_VERSION = 4

CRC_FOOTER_MAGIC1 = 0x9D41BEA1
CRC_FOOTER_MAGIC2 = 0xF1DED2EA
CRC_FOOTER_VERSION = 1


def xcrc32(buf: bytes, init: int = 0) -> int:
    """Compute Qualcomm MSB-first CRC32 (poly 0x04c11db7, no reflection, no final XOR)."""
    poly = 0x04C11DB7
    table = []
    for i in range(256):
        c = (i << 24) & 0xFFFFFFFF
        for _ in range(8):
            c = ((c << 1) ^ poly) & 0xFFFFFFFF if (c & 0x80000000) else ((c << 1) & 0xFFFFFFFF)
        table.append(c)

    crc = init & 0xFFFFFFFF
    for b in buf:
        crc = ((crc << 8) & 0xFFFFFFFF) ^ table[((crc >> 24) ^ b) & 0xFF]
    return crc


def parse_conf(path: Path) -> list[tuple[str, int, int, int]]:
    """Parse partition layout entries from a text config file."""
    parts = []
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        fields = line.split()
        if len(fields) != 4:
            raise ValueError(f"{path}:{lineno}: expected 4 columns (name blocks img_kb pad_kb), got {len(fields)}")
        name = fields[0]
        if len(name.encode("ascii")) >= 16:
            raise ValueError(f"{path}:{lineno}: partition name '{name}' exceeds 15 ASCII bytes")
        blocks = int(fields[1], 0)
        img_kb = int(fields[2], 0)
        pad_kb = int(fields[3], 0)
        if blocks <= 0:
            raise ValueError(f"{path}:{lineno}: block count must be > 0")
        parts.append((name, blocks, img_kb, pad_kb))

    if not parts or len(parts) > MAX_PARTITIONS:
        raise ValueError(f"Partition count must be 1..{MAX_PARTITIONS}, got {len(parts)}")
    return parts


def build_mibib(
    parts: list[tuple[str, int, int, int]],
    total_size: int = MIBIB_PART_SIZE,
    parts_new: list[tuple[str, int, int, int]] | None = None,
) -> bytes:
    """Build a 2-copy (age 0 and age 1) 0:MIBIB NAND binary image.

    By default both copies carry the same table. If parts_new is given, block 0
    (age 0, the older copy) holds `parts` and block 1 (age 1, the newer copy,
    which SBL prefers) holds `parts_new`.
    """
    out = bytearray(b"\xff" * total_size)
    for blk_idx, age in enumerate((0, 1)):
        parts_cur = parts_new if (blk_idx == 1 and parts_new is not None) else parts
        base = blk_idx * BLOCK_SIZE
        if base + 4 * PAGE_SIZE > len(out):
            raise ValueError("Output buffer too small for redundant MIBIB block")

        # Page 0: MBN header
        p0 = bytearray(b"\xff" * PAGE_SIZE)
        struct.pack_into("<4I", p0, 0, MBN_HEADER_MAGIC1, MBN_HEADER_MAGIC2, MBN_HEADER_VERSION, age)

        # Page 1: System partition table (offsets/lengths in eraseblocks)
        p1 = bytearray(b"\xff" * PAGE_SIZE)
        struct.pack_into("<4I", p1, 0, SYS_TABLE_MAGIC1, SYS_TABLE_MAGIC2, TABLE_VERSION, len(parts_cur))
        p1[16 : 16 + MAX_PARTITIONS * 28] = b"\x00" * (MAX_PARTITIONS * 28)
        off_blk = 0
        for idx, (name, blocks, _, _) in enumerate(parts_cur):
            struct.pack_into("<16sIIBBBB", p1, 16 + idx * 28, name.encode("ascii"), off_blk, blocks, 0xFF, 0xFF, 0, 0)
            off_blk += blocks

        # Page 2: User partition table (img_size_kb, pad_kb, flags 0xff/0xff/0x00/0xff)
        p2 = bytearray(b"\xff" * PAGE_SIZE)
        struct.pack_into("<4I", p2, 0, USR_TABLE_MAGIC1, USR_TABLE_MAGIC2, TABLE_VERSION, len(parts_cur))
        p2[16 : 16 + MAX_PARTITIONS * 28] = b"\x00" * (MAX_PARTITIONS * 28)
        for idx, (name, _, img_kb, pad_kb) in enumerate(parts_cur):
            struct.pack_into("<16sIIBBBB", p2, 16 + idx * 28, name.encode("ascii"), img_kb, pad_kb, 0xFF, 0xFF, 0, 0xFF)

        # Page 3: CRC32 over pages 0..2 (0x1800 bytes)
        crc = xcrc32(bytes(p0 + p1 + p2))
        p3 = bytearray(b"\xff" * PAGE_SIZE)
        struct.pack_into("<4I", p3, 0, CRC_FOOTER_MAGIC1, CRC_FOOTER_MAGIC2, CRC_FOOTER_VERSION, crc)

        out[base : base + 4 * PAGE_SIZE] = p0 + p1 + p2 + p3
    return bytes(out)


def verify_and_dump(data: bytes, as_conf: bool = False) -> int:
    """Verify magic numbers and CRC32 in a 0:MIBIB binary and print partitions."""
    ok = True
    parsed_blocks = []
    for base in (0x0, BLOCK_SIZE):
        if base + 4 * PAGE_SIZE > len(data):
            continue
        m1, m2, mver, age = struct.unpack_from("<4I", data, base)
        if m1 != MBN_HEADER_MAGIC1 or m2 != MBN_HEADER_MAGIC2:
            print(f"[0x{base:05x}] Missing MBN header magic: {m1:#x} {m2:#x}", file=sys.stderr)
            ok = False
            continue
        t1, t2, tver, nparts = struct.unpack_from("<4I", data, base + PAGE_SIZE)
        u1, u2, uver, uparts = struct.unpack_from("<4I", data, base + 2 * PAGE_SIZE)
        c1, c2, cver, stored_crc = struct.unpack_from("<4I", data, base + 3 * PAGE_SIZE)
        calc_crc = xcrc32(data[base : base + 3 * PAGE_SIZE])
        crc_match = (c1 == CRC_FOOTER_MAGIC1 and c2 == CRC_FOOTER_MAGIC2 and stored_crc == calc_crc)
        if not crc_match:
            ok = False
        if not as_conf:
            status = "OK" if crc_match else f"MISMATCH (calc={calc_crc:#010x})"
            print(
                f"Block 0x{base:05x}: age={age} ver={mver} sys_magic={t1:#x}/{t2:#x} "
                f"usr_magic={u1:#x}/{u2:#x} nparts={nparts} crc={stored_crc:#010x} [{status}]"
            )

        entries = []
        for idx in range(nparts):
            name_b, p_off, p_len, *_ = struct.unpack_from("<16sIIBBBB", data, base + PAGE_SIZE + 16 + idx * 28)
            _, img_kb, pad_kb, *_ = struct.unpack_from("<16sIIBBBB", data, base + 2 * PAGE_SIZE + 16 + idx * 28)
            name = name_b.split(b"\x00", 1)[0].decode("ascii")
            entries.append((name, p_off, p_len, img_kb, pad_kb))
        parsed_blocks.append(entries)

    for n, entries in enumerate(parsed_blocks):
        if n and entries == parsed_blocks[0]:
            continue
        if n:
            print(f"\n# --- table of copy {n} differs from copy 0 ---")
        if as_conf:
            print("# name  blocks  img_size_kb  pad_kb")
            for name, _, blocks, img_kb, pad_kb in entries:
                print(f"{name:<15s} 0x{blocks:03x}   0x{img_kb:04x}  0x{pad_kb:04x}")
        else:
            print("\nID  Name            StartBlk  Blocks  SizeMiB   ImgKB    PadKB")
            for idx, (name, off_b, len_b, img_kb, pad_kb) in enumerate(entries):
                mib = (len_b * BLOCK_SIZE) / (1024 * 1024)
                print(f"{idx:2d}  {name:<15s} 0x{off_b:04x}    0x{len_b:03x}   {mib:6.2f}    0x{img_kb:04x}   0x{pad_kb:04x}")

    return 0 if ok else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or verify IPQ5332 0:MIBIB partition table images.")
    parser.add_argument("-i", "--input", type=Path, help="Input text partition config")
    parser.add_argument(
        "-i2", "--input-new", type=Path,
        help="Config for block 1 (age 1, preferred by SBL); -i then describes block 0 (age 0)",
    )
    parser.add_argument("-o", "--output", type=Path, help="Output 0:MIBIB binary image (default: <input>.mibib)")
    parser.add_argument("--verify", type=Path, help="Verify and print an existing 0:MIBIB dump")
    parser.add_argument("--dump-conf", type=Path, help="Dump an existing 0:MIBIB binary into text config format")
    parser.add_argument("--ref", type=Path, help="Compare generated image SHA-256 against a reference dump")
    parser.add_argument(
        "--total-blocks",
        type=lambda s: int(s, 0),
        default=DEFAULT_TOTAL_BLOCKS,
        help=f"Expected total NAND blocks (default: {DEFAULT_TOTAL_BLOCKS} / 128 MiB)",
    )
    parser.add_argument("--allow-size-mismatch", action="store_true", help="Allow total blocks != --total-blocks")
    args = parser.parse_args()

    if args.verify:
        return verify_and_dump(args.verify.read_bytes(), as_conf=False)

    if args.dump_conf:
        return verify_and_dump(args.dump_conf.read_bytes(), as_conf=True)

    if not args.input:
        parser.error("Provide -i/--input, or --verify / --dump-conf")
    if not args.output:
        args.output = args.input.with_suffix(".mibib")

    parts = parse_conf(args.input)
    sum_blocks = sum(p[1] for p in parts)
    if sum_blocks != args.total_blocks and not args.allow_size_mismatch:
        raise SystemExit(
            f"Error: total partition blocks = {sum_blocks} (0x{sum_blocks:x}), expected {args.total_blocks} "
            f"(0x{args.total_blocks:x}). Use --allow-size-mismatch to override."
        )

    parts_new = None
    if args.input_new:
        parts_new = parse_conf(args.input_new)
        sum_new = sum(p[1] for p in parts_new)
        if sum_new != args.total_blocks and not args.allow_size_mismatch:
            raise SystemExit(
                f"Error: {args.input_new}: total partition blocks = {sum_new} (0x{sum_new:x}), "
                f"expected {args.total_blocks} (0x{args.total_blocks:x}). Use --allow-size-mismatch to override."
            )

    img = build_mibib(parts, parts_new=parts_new)
    args.output.write_bytes(img)
    sha = hashlib.sha256(img).hexdigest()
    print(f"Wrote {args.output} ({len(img)} bytes, {len(parts)} partitions, {sum_blocks} blocks)")
    print(f"SHA-256: {sha}")
    verify_and_dump(img, as_conf=False)

    if args.ref:
        ref_sha = hashlib.sha256(args.ref.read_bytes()).hexdigest()
        match = (sha == ref_sha)
        print(f"\nReference {args.ref} SHA-256: {ref_sha} -> {'EXACT MATCH' if match else 'DIFFERS'}")
        return 0 if match else 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
