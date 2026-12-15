#!/usr/bin/env python3
"""
cdt_generate.py - Create a 512 MiB hybrid 0:CDT image from a 256 MiB CDT backup.

Takes a valid 256 MiB Qualcomm IPQ53xx 0:CDT image (e.g. Xiaomi RD15 backup),
preserves board-specific blocks (CDB0 Platform ID / Subtype and CDB2 board flags),
updates CDB1 DDR geometry and capacity to 512 MiB (either algorithmically or by
importing CDB1 from a 512 MiB reference CDT such as BE6500), recalculates the
Qualcomm MSB-first CRC-32 checksum, and validates the resulting image.

Reference: docs/cdt_and_ram_upgrade.md

Usage:
  python3 vendor_scripts/cdt_generate.py backup/mtd11_0CDT.bin -o rd15_512m_cdt.bin
  python3 vendor_scripts/cdt_generate.py backup/mtd11_0CDT.bin -o rd15_512m_cdt.bin --ref be6500/mtd11_cdt.bin
"""

import argparse
import hashlib
import struct
import sys
from pathlib import Path
from typing import Optional

from cdt_info import (
    CDT_HEADER_MIN_SIZE,
    decode_ddr_entry,
    parse_and_validate_cdt,
    xcrc32,
)


CDB1_HEADER_SIZE = 0x34
DDR_TYPE_DDR3 = 6


def patch_ddr_entry(
    buf: bytearray,
    entry_off: int,
    entry_len: int,
    row_cs0: int,
    row_cs1: int,
    ranks: int,
    max_mb: int,
) -> None:
    """Patch geometry and capacity fields in a CDB1 DDR entry (or prefix)."""
    def write_u32(rel_off: int, val: int) -> None:
        if rel_off + 4 <= entry_len:
            struct.pack_into("<I", buf, entry_off + rel_off, val)

    write_u32(0x04, row_cs0)
    write_u32(0x14, row_cs1)
    write_u32(0x24, ranks)
    write_u32(0x28, max_mb)


def build_512m_hybrid_cdt(
    base_raw: bytes,
    ranks: int = 1,
    ref_raw: Optional[bytes] = None,
    import_cdb1_from_ref: bool = False,
    raw_output: bool = False,
) -> bytes:
    """Build a 512 MiB hybrid CDT image preserving CDB0/CDB2 from base_raw."""
    header, entries, errors, _ = parse_and_validate_cdt(base_raw)
    if errors:
        raise ValueError("Base CDT image failed validation:\n  " + "\n  ".join(errors))

    cdb1 = next((e for e in entries if e.index == 1), None)
    if cdb1 is None or cdb1.size < CDB1_HEADER_SIZE + 0x30:
        raise ValueError("Base CDT does not contain a valid CDB1 DDR block")

    out = bytearray(base_raw[: header["payload_end"]] if raw_output else base_raw)

    if import_cdb1_from_ref:
        if ref_raw is None:
            raise ValueError("--from-ref requires --ref <reference_512m_cdt.bin>")
        _, ref_entries, ref_errors, _ = parse_and_validate_cdt(ref_raw)
        if ref_errors:
            raise ValueError("Reference CDT failed validation:\n  " + "\n  ".join(ref_errors))
        ref_cdb1 = next((e for e in ref_entries if e.index == 1), None)
        if ref_cdb1 is None:
            raise ValueError("Reference CDT does not contain CDB1")
        if ref_cdb1.size != cdb1.size:
            raise ValueError(
                f"CDB1 size mismatch: base={cdb1.size} B, ref={ref_cdb1.size} B"
            )
        out[cdb1.offset : cdb1.offset + cdb1.size] = ref_cdb1.data
    else:
        entry_stride = struct.unpack_from("<I", out, cdb1.offset + 0x10)[0] or 252
        e0_off = cdb1.offset + CDB1_HEADER_SIZE
        e0_len = min(entry_stride, cdb1.offset + cdb1.size - e0_off)
        e0 = decode_ddr_entry(bytes(out[e0_off : e0_off + e0_len]))

        if e0["ddr_type"] != DDR_TYPE_DDR3:
            raise ValueError(
                f"Unsupported DDR type {e0['ddr_type_name']}; expected DDR3 / DDR3L (6)"
            )
        if e0["bus_width"] != 16:
            raise ValueError(
                f"Unexpected bus width {e0['bus_width']}-bit; expected 16-bit"
            )

        if ranks == 1:
            # Single-rank 4Gb x16 (512 MiB on CS0): 15 row bits on CS0, 16 on CS1 template
            target_row_cs0 = e0["row_cs0"] + 1 if e0["row_cs0"] == 14 else 15
            target_row_cs1 = e0["row_cs1"] + 1 if e0["row_cs1"] == 15 else 16
            target_ranks = 1
        elif ranks == 2:
            # Dual-rank 2x 2Gb x16 (256 MiB on CS0 + 256 MiB on CS1)
            target_row_cs0 = 14
            target_row_cs1 = 14
            target_ranks = 3
        else:
            raise ValueError(f"Unsupported rank count: {ranks} (must be 1 or 2)")

        patch_ddr_entry(out, e0_off, e0_len, target_row_cs0, target_row_cs1, target_ranks, 512)

        e1_off = e0_off + entry_stride
        if e1_off < cdb1.offset + cdb1.size:
            e1_len = cdb1.offset + cdb1.size - e1_off
            patch_ddr_entry(out, e1_off, e1_len, target_row_cs0, target_row_cs1, target_ranks, 512)

    # Recalculate Qualcomm MSB-first CRC-32 over [0x0e : payload_end]
    if header["version"] >= 2:
        crc_end = header["payload_end"]
        new_crc = xcrc32(bytes(out[CDT_HEADER_MIN_SIZE:crc_end]), init=0)
        struct.pack_into("<I", out, 6, new_crc)

    # Re-validate the final output buffer before returning
    _, _, out_errors, _ = parse_and_validate_cdt(bytes(out))
    if out_errors:
        raise RuntimeError("Generated CDT failed self-validation:\n  " + "\n  ".join(out_errors))

    return bytes(out)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Generate a 512 MiB hybrid 0:CDT image from a 256 MiB Qualcomm IPQ53xx CDT backup."
    )
    parser.add_argument("input_cdt", type=Path, help="Input 256 MiB 0:CDT backup or raw cdt.bin")
    parser.add_argument(
        "-o", "--output", type=Path,
        help="Output 512 MiB CDT path (default: <input>_512m<ext>)",
    )
    parser.add_argument(
        "--ranks", type=int, choices=[1, 2], default=1,
        help="Target DRAM rank count: 1=single-rank 4Gb x16 (default), 2=dual-rank 2x2Gb x16",
    )
    parser.add_argument(
        "--ref", type=Path,
        help="Optional 512 MiB reference CDT (e.g. be6500/mtd11_cdt.bin) to verify CDB1 match",
    )
    parser.add_argument(
        "--from-ref", action="store_true",
        help="Copy entire CDB1 DDR block from --ref while keeping CDB0 and CDB2 from input_cdt",
    )
    parser.add_argument(
        "--raw", action="store_true",
        help="Write trimmed active CDT payload instead of preserving full NAND partition size",
    )
    args = parser.parse_args()

    if not args.input_cdt.is_file():
        print(f"Error: input file not found: {args.input_cdt}", file=sys.stderr)
        return 2

    if args.from_ref and not args.ref:
        parser.error("--from-ref requires --ref")

    output_path = args.output
    if output_path is None:
        output_path = args.input_cdt.with_name(f"{args.input_cdt.stem}_512m{args.input_cdt.suffix}")

    base_raw = args.input_cdt.read_bytes()
    ref_raw = args.ref.read_bytes() if args.ref else None

    try:
        out_bytes = build_512m_hybrid_cdt(
            base_raw=base_raw,
            ranks=args.ranks,
            ref_raw=ref_raw,
            import_cdb1_from_ref=args.from_ref,
            raw_output=args.raw,
        )
    except (ValueError, RuntimeError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    output_path.write_bytes(out_bytes)

    _, out_entries, _, _ = parse_and_validate_cdt(out_bytes)
    out_header, _, _, _ = parse_and_validate_cdt(out_bytes)
    cdb0 = next(e for e in out_entries if e.index == 0)
    cdb1 = next(e for e in out_entries if e.index == 1)
    cdb2 = next((e for e in out_entries if e.index == 2), None)
    ddr = decode_ddr_entry(cdb1.data[CDB1_HEADER_SIZE : CDB1_HEADER_SIZE + 252])

    print(f"Generated : {output_path} ({len(out_bytes):,} B)")
    print(f"SHA-256   : {hashlib.sha256(out_bytes).hexdigest()}")
    print(f"CRC-32    : 0x{out_header['stored_crc']:08X} (VALID)")
    print(f"CDB0      : {cdb0.data.hex(' ')} (preserved)")
    if cdb2 is not None:
        print(f"CDB2      : {cdb2.data.hex(' ')} (preserved)")
    print(
        f"DDR       : {ddr['ddr_type_name']}, {ddr['bus_width']}-bit, "
        f"ranks=0x{ddr['populated_ranks']:X}, CS0 row={ddr['row_cs0']}, "
        f"CS1 row={ddr['row_cs1']}, geom={ddr['total_geom_mib']:.0f} MiB, "
        f"limit={ddr['max_ddr_mb']} MiB"
    )

    if ref_raw is not None:
        _, ref_entries, ref_err, _ = parse_and_validate_cdt(ref_raw)
        if not ref_err:
            ref_cdb1 = next((e for e in ref_entries if e.index == 1), None)
            if ref_cdb1 is not None:
                cdb1_match = (cdb1.data == ref_cdb1.data)
                print(
                    f"Ref CDB1  : vs {args.ref.name} -> "
                    f"{'EXACT MATCH (byte-for-byte)' if cdb1_match else 'DIFFERS'}"
                )

    return 0


if __name__ == "__main__":
    sys.exit(main())
