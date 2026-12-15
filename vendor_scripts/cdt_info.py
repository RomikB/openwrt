#!/usr/bin/env python3
"""
cdt_info.py - Inspect and validate Qualcomm IPQ53xx (Xiaomi BE3600) 0:CDT images.

Validates the CDT header, CDB descriptor bounds (matching SBL1 checks in
boot_get_config_data_block / boot_load_cdt), and Qualcomm MSB-first CRC-32,
then decodes CDB0 (Platform ID), CDB1 (DDR parameters), and CDB2 (board flags).

Reference: docs/cdt_and_ram_upgrade.md

Usage:
  python3 vendor_scripts/cdt_info.py <cdt_backup.bin> [--raw-cdb]
"""

import argparse
import struct
import sys
from pathlib import Path
from typing import List, NamedTuple, Tuple


CDT_MAGIC = 0x00544443  # "CDT\0" in little-endian
CDT_HEADER_MIN_SIZE = 14
CDT_MAX_BLOCK_END = 1024
CDT_MAX_PAYLOAD_SIZE = 588  # 0x24c enforced by SBL1

DDR_TYPE_NAMES = {
    1: "LPDDR1",
    2: "LPDDR2",
    3: "LPDDR3",
    4: "PCDDR2",
    5: "PCDDR3 / DDR3 (legacy)",
    6: "DDR3 / DDR3L",
    7: "LPDDR4",
    8: "LPDDR4X",
    10: "DDR4",
}


class CdbEntry(NamedTuple):
    index: int
    offset: int
    size: int
    data: bytes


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


def calc_cs_size_mib(rows: int, cols: int, banks: int, bus_width_bits: int) -> float:
    """Compute theoretical DRAM rank capacity in MiB from geometry."""
    if rows == 0 or cols == 0 or banks == 0 or bus_width_bits == 0:
        return 0.0
    total_bytes = (1 << rows) * (1 << cols) * banks * (bus_width_bits // 8)
    return total_bytes / (1024 * 1024)


def parse_and_validate_cdt(raw: bytes) -> Tuple[dict, List[CdbEntry], List[str], List[str]]:
    """Parse CDT image and perform SBL1-equivalent format and CRC checks."""
    errors: List[str] = []
    warnings: List[str] = []

    if len(raw) < CDT_HEADER_MIN_SIZE + 4:
        raise ValueError(f"File too small ({len(raw)} bytes) to contain a valid CDT header")

    magic, version, stored_crc, reserved = struct.unpack_from("<IHII", raw, 0)
    if magic != CDT_MAGIC:
        raise ValueError(
            f"Invalid CDT magic: 0x{magic:08X} (expected 0x{CDT_MAGIC:08X} 'CDT\\0')"
        )

    # First CDB offset determines the size of the metadata table
    (off0,) = struct.unpack_from("<H", raw, CDT_HEADER_MIN_SIZE)
    if off0 == 0 or off0 >= CDT_MAX_BLOCK_END:
        raise ValueError(f"Invalid CDB0 offset 0x{off0:04X} (must be in 1..{CDT_MAX_BLOCK_END - 1})")
    if off0 < CDT_HEADER_MIN_SIZE:
        raise ValueError(f"CDB0 offset 0x{off0:04X} overlaps 14-byte CDT header")

    # SBL1 formula: num_blocks = (max(off0, 14) - 11) >> 2
    num_blocks = (max(off0, CDT_HEADER_MIN_SIZE) - 11) >> 2
    meta_bytes = off0 - CDT_HEADER_MIN_SIZE
    if meta_bytes % 4 != 0:
        warnings.append(
            f"Metadata table length ({meta_bytes} B) is not a multiple of 4 bytes"
        )

    entries: List[CdbEntry] = []
    max_end = off0
    total_cdb_size = 0

    for idx in range(num_blocks):
        meta_off = CDT_HEADER_MIN_SIZE + idx * 4
        if meta_off + 4 > off0 or meta_off + 4 > len(raw):
            errors.append(f"CDB{idx} metadata descriptor at 0x{meta_off:04X} exceeds off0 (0x{off0:04X})")
            break

        c_off, c_sz = struct.unpack_from("<HH", raw, meta_off)
        if c_off < off0 or c_off >= CDT_MAX_BLOCK_END:
            errors.append(f"CDB{idx} offset 0x{c_off:04X} out of valid range [0x{off0:04X}..0x{CDT_MAX_BLOCK_END - 1:04X}]")
            continue
        if c_sz == 0 or c_off + c_sz >= CDT_MAX_BLOCK_END:
            errors.append(f"CDB{idx} range [0x{c_off:04X}..0x{c_off + c_sz:04X}) exceeds {CDT_MAX_BLOCK_END} B limit")
            continue
        if c_off + c_sz > len(raw):
            errors.append(
                f"CDB{idx} range [0x{c_off:04X}..0x{c_off + c_sz:04X}) truncated in file (size {len(raw)} B)"
            )
            continue

        total_cdb_size += c_sz
        if c_off + c_sz > max_end:
            max_end = c_off + c_sz

        entries.append(CdbEntry(idx, c_off, c_sz, raw[c_off : c_off + c_sz]))

    if total_cdb_size > CDT_MAX_PAYLOAD_SIZE:
        errors.append(
            f"Total CDB payload size ({total_cdb_size} B) exceeds SBL1 limit ({CDT_MAX_PAYLOAD_SIZE} B)"
        )

    # Check overlaps between CDB blocks
    sorted_entries = sorted(entries, key=lambda e: e.offset)
    for prev, curr in zip(sorted_entries, sorted_entries[1:]):
        prev_end = prev.offset + prev.size
        if curr.offset < prev_end:
            errors.append(
                f"CDB{prev.index} [0x{prev.offset:04X}..0x{prev_end:04X}) overlaps "
                f"CDB{curr.index} [0x{curr.offset:04X}..0x{curr.offset + curr.size:04X})"
            )

    # CRC-32 check (SBL1 checks CRC for version >= 2 over [0x0e : last_cdb_end])
    crc_slice = raw[CDT_HEADER_MIN_SIZE:max_end]
    calc_crc = xcrc32(crc_slice, init=0)
    crc_valid = (calc_crc == stored_crc) if version >= 2 else None
    if version >= 2 and not crc_valid:
        errors.append(
            f"CRC-32 mismatch: stored=0x{stored_crc:08X}, calculated=0x{calc_crc:08X} "
            f"(range [0x{CDT_HEADER_MIN_SIZE:04X}:0x{max_end:04X}], {len(crc_slice)} B)"
        )

    header = {
        "magic": magic,
        "version": version,
        "stored_crc": stored_crc,
        "calc_crc": calc_crc,
        "crc_valid": crc_valid,
        "crc_start": CDT_HEADER_MIN_SIZE,
        "crc_end": max_end,
        "reserved": reserved,
        "off0": off0,
        "num_blocks": num_blocks,
        "total_cdb_size": total_cdb_size,
        "payload_end": max_end,
    }
    return header, entries, errors, warnings


def decode_ddr_entry(entry_bytes: bytes) -> dict:
    """Decode a 244..252 byte IPQ53xx DDR parameter block (little-endian uint32 fields)."""
    def u32(off: int) -> int:
        if off + 4 <= len(entry_bytes):
            return struct.unpack_from("<I", entry_bytes, off)[0]
        return 0

    ddr_type = u32(0x00)
    row_cs0 = u32(0x04)
    col_cs0 = u32(0x08)
    bank_cs0 = u32(0x0C)
    addr_mode = u32(0x10)
    row_cs1 = u32(0x14)
    col_cs1 = u32(0x18)
    bank_cs1 = u32(0x1C)
    ranks = u32(0x24)
    max_mb = u32(0x28)
    bus_width = u32(0x30)
    t_rfc_ps = u32(0x34)
    t_ras_ps = u32(0x38)
    t_refi_ps = u32(0x40)
    flags = u32(0xA4)

    cs0_mib = calc_cs_size_mib(row_cs0, col_cs0, bank_cs0, bus_width) if (ranks & 1) else 0.0
    cs1_mib = calc_cs_size_mib(row_cs1, col_cs1, bank_cs1, bus_width) if (ranks & 2) else 0.0

    return {
        "ddr_type": ddr_type,
        "ddr_type_name": DDR_TYPE_NAMES.get(ddr_type, f"Unknown ({ddr_type})"),
        "row_cs0": row_cs0,
        "col_cs0": col_cs0,
        "bank_cs0": bank_cs0,
        "addr_mode": addr_mode,
        "row_cs1": row_cs1,
        "col_cs1": col_cs1,
        "bank_cs1": bank_cs1,
        "populated_ranks": ranks,
        "max_ddr_mb": max_mb,
        "bus_width": bus_width,
        "t_rfc_ps": t_rfc_ps,
        "t_ras_ps": t_ras_ps,
        "t_refi_ps": t_refi_ps,
        "flags": flags,
        "cs0_mib": cs0_mib,
        "cs1_mib": cs1_mib,
        "total_geom_mib": cs0_mib + cs1_mib,
    }


def print_cdb0(entry: CdbEntry) -> None:
    print(f"  ── CDB0 (Platform ID)  offset=0x{entry.offset:04X}, size={entry.size} B")
    print(f"     raw                : {entry.data.hex(' ')}")
    if entry.size >= 5:
        cdt_ver, plat_id, maj_id, min_id, subtype = struct.unpack_from("<5B", entry.data, 0)
        print(
            f"     decoded            : CDT Version={cdt_ver}, Platform ID={plat_id}, "
            f"Major={maj_id}, Minor={min_id}, Subtype={subtype}"
        )


def print_cdb1(entry: CdbEntry) -> None:
    print(f"  ── CDB1 (DDR Params)   offset=0x{entry.offset:04X}, size={entry.size} B")
    if entry.size < 0x34:
        print(f"     [!] CDB1 too short ({entry.size} B) to contain DDR header")
        return

    cdb1_ver = struct.unpack_from("<I", entry.data, 0x00)[0]
    tag = entry.data[0x04:0x08]
    entry_stride = struct.unpack_from("<I", entry.data, 0x10)[0]
    print(f"     cdb1_version       : {cdb1_ver}")
    print(f"     marker / tag       : {tag.hex(' ')} ({tag.decode('ascii', errors='replace')!r})")
    print(f"     entry_stride       : {entry_stride} B (0x{entry_stride:X})")

    e0_off = 0x34
    if entry_stride == 0:
        entry_stride = 252
    e0_data = entry.data[e0_off : e0_off + entry_stride]
    e0 = decode_ddr_entry(e0_data)

    print("     Entry 0 (file 0x%04X..0x%04X, %d B):" % (entry.offset + e0_off, entry.offset + e0_off + len(e0_data) - 1, len(e0_data)))
    print(f"       DDR Type         : {e0['ddr_type_name']}")
    print(f"       Bus Width        : {e0['bus_width']}-bit")
    print(f"       Populated Ranks  : 0x{e0['populated_ranks']:X} (CS0={'yes' if e0['populated_ranks'] & 1 else 'no'}, CS1={'yes' if e0['populated_ranks'] & 2 else 'no'})")
    print(f"       CS0 Geometry     : row={e0['row_cs0']}, col={e0['col_cs0']}, banks={e0['bank_cs0']} -> {e0['cs0_mib']:.0f} MiB")
    print(f"       CS1 Geometry     : row={e0['row_cs1']}, col={e0['col_cs1']}, banks={e0['bank_cs1']} -> {e0['cs1_mib']:.0f} MiB")
    print(f"       Total Geometry   : {e0['total_geom_mib']:.0f} MiB")
    print(f"       Configured Limit : {e0['max_ddr_mb']} MiB (0x{e0['max_ddr_mb']:X} at +0x28)")
    print(f"       Key Timings      : tRFC={e0['t_rfc_ps']} ps ({e0['t_rfc_ps'] / 1000:.1f} ns), "
          f"tREFI={e0['t_refi_ps']} ps ({e0['t_refi_ps'] / 1e6:.2f} us), flags=0x{e0['flags']:08X}")

    e1_off = e0_off + entry_stride
    if e1_off < entry.size:
        e1_data = entry.data[e1_off:]
        e1 = decode_ddr_entry(e1_data)
        same_prefix = (e0_data[:len(e1_data)] == e1_data)
        print("     Entry 1 (file 0x%04X..0x%04X, %d B):" % (entry.offset + e1_off, entry.offset + entry.size - 1, len(e1_data)))
        print(f"       Matches Entry 0  : {'YES (identical prefix)' if same_prefix else 'NO (differs from Entry 0!)'}")
        if not same_prefix:
            print(f"       Entry 1 CS0/Max  : row={e1['row_cs0']}, ranks=0x{e1['populated_ranks']:X}, limit={e1['max_ddr_mb']} MiB")


def print_cdb_generic(entry: CdbEntry) -> None:
    label = "Board Flags" if entry.index == 2 else "Custom Data"
    print(f"  ── CDB{entry.index} ({label}) offset=0x{entry.offset:04X}, size={entry.size} B")
    print(f"     raw                : {entry.data.hex(' ')}")
    if entry.size == 4:
        val = struct.unpack_from("<I", entry.data, 0)[0]
        print(f"     uint32 LE          : 0x{val:08X} ({val})")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Inspect and validate Qualcomm IPQ53xx 0:CDT partition backups."
    )
    parser.add_argument("cdt_file", type=Path, help="Path to 0:CDT / 0:CDT_1 backup or raw cdt.bin")
    parser.add_argument(
        "--raw-cdb",
        action="store_true",
        help="Also print full hex dump of each CDB block",
    )
    args = parser.parse_args()

    if not args.cdt_file.is_file():
        print(f"Error: file not found: {args.cdt_file}", file=sys.stderr)
        return 2

    raw_file = args.cdt_file.read_bytes()

    try:
        header, entries, errors, warnings = parse_and_validate_cdt(raw_file)
    except ValueError as exc:
        print(f"Validation FAILED: {exc}", file=sys.stderr)
        return 1

    bar = "═" * 66
    print(f"\n{bar}")
    print(f"  Qualcomm CDT Info: {args.cdt_file.name}")
    print(f"{bar}")
    print(f"  File size             : {len(raw_file):,} B (active payload: {header['payload_end']} B)")
    print(f"  Magic                 : 0x{header['magic']:08X} ('CDT\\0')")
    print(f"  Version               : {header['version']}")
    print(f"  CDB0 offset (off0)    : 0x{header['off0']:04X} ({header['off0']} B)")
    print(f"  CDB count             : {header['num_blocks']} (total CDB payload: {header['total_cdb_size']} / {CDT_MAX_PAYLOAD_SIZE} B)")
    print(f"  Reserved              : 0x{header['reserved']:08X}")

    if header["crc_valid"] is None:
        crc_status = "N/A (version < 2)"
    elif header["crc_valid"]:
        crc_status = "OK"
    else:
        crc_status = "MISMATCH!"

    print(
        f"  CRC-32 (MSB 0x04C11DB7): stored=0x{header['stored_crc']:08X}, "
        f"calc=0x{header['calc_crc']:08X}  [{crc_status}]"
    )
    print(f"  CRC range             : [0x{header['crc_start']:04X}..0x{header['crc_end']:04X}) "
          f"({header['crc_end'] - header['crc_start']} B)")

    print(f"\n{'─' * 66}")
    print("  Config Data Blocks (CDB)")
    print(f"{'─' * 66}")

    for entry in entries:
        if entry.index == 0:
            print_cdb0(entry)
        elif entry.index == 1:
            print_cdb1(entry)
        else:
            print_cdb_generic(entry)
        if args.raw_cdb:
            for off in range(0, len(entry.data), 16):
                chunk = entry.data[off : off + 16]
                print(f"       +0x{off:03X}: {chunk.hex(' ')}")

    if warnings:
        print("\nWarnings:")
        for w in warnings:
            print(f"  [WARN] {w}")

    if errors:
        print("\nValidation ERRORS:")
        for e in errors:
            print(f"  [ERR]  {e}")
        print("\nStatus: INVALID")
        return 1

    print("\nStatus: VALID (SBL1 magic, bounds, and CRC-32 checks passed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
