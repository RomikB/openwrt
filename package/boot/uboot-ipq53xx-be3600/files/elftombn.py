#!/usr/bin/env python3
#
# Copyright (C) 2026 OpenWrt.org
#
# Qualcomm MBN v6 Image Packager for APPSBL (IPQ5332 U-Boot)
# Wraps raw U-Boot binary or ELF into an SBL1-compatible MBN v6 container
# with SHA-256 segment hashes.
#

import argparse
import hashlib
import struct
import sys


def parse_args():
    parser = argparse.ArgumentParser(
        description="Qualcomm IPQ5332 MBN v6 Packager for APPSBL (U-Boot)"
    )
    parser.add_argument(
        "-i", "--input", required=True, help="Input raw U-Boot binary or ELF file"
    )
    parser.add_argument(
        "-o", "--output", required=True, help="Output MBN v6 image file"
    )
    parser.add_argument(
        "--entry",
        type=lambda x: int(x, 0),
        default=0x4A400000,
        help="Entry point address (default: 0x4a400000)",
    )
    parser.add_argument(
        "--load",
        type=lambda x: int(x, 0),
        default=0x4A400000,
        help="Load address in RAM (default: 0x4a400000)",
    )
    parser.add_argument(
        "--image-id",
        type=lambda x: int(x, 0),
        default=21,
        help="Qualcomm Image ID (default: 21 for APPSBL)",
    )
    return parser.parse_args()


def extract_code_data(input_path, default_entry, default_load):
    with open(input_path, "rb") as f:
        data = f.read()

    # Check if input is ELF
    if data.startswith(b"\x7fELF"):
        # Parse 32-bit ELF
        e_entry, e_phoff, e_phentsize, e_phnum = struct.unpack(
            "<IIHH", data[24:36]
        )
        entry_point = e_entry if e_entry != 0 else default_entry
        load_addr = default_load

        # Find first PT_LOAD segment
        code_chunks = []
        for i in range(e_phnum):
            ph_offset = e_phoff + i * e_phentsize
            p_type, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz = (
                struct.unpack("<IIIIII", data[ph_offset : ph_offset + 24])
            )
            if p_type == 1 and p_filesz > 0:  # PT_LOAD
                if not code_chunks:
                    load_addr = p_vaddr
                code_chunks.append(data[p_offset : p_offset + p_filesz])

        if code_chunks:
            code_data = b"".join(code_chunks)
        else:
            # Fallback if no PT_LOAD found
            code_data = data
    else:
        # Raw binary
        entry_point = default_entry
        load_addr = default_load
        code_data = data

    return code_data, entry_point, load_addr


def pack_mbn_v6(code_data, entry_point, load_addr, image_id):
    code_size = len(code_data)

    # 1. ELF Header (52 bytes)
    e_ident = b"\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00"
    e_type = 3  # ET_DYN
    e_machine = 40  # EM_ARM
    e_version = 1
    e_entry = entry_point
    e_phoff = 52  # Program headers immediately follow ELF header
    e_shoff = 0
    e_flags = 0x05000202  # EABI v5, soft-float / VFP flags
    e_ehsize = 52
    e_phentsize = 32
    e_phnum = 4
    e_shentsize = 40
    e_shnum = 0
    e_shstrndx = 0

    elf_hdr = e_ident + struct.pack(
        "<HHIIIIIHHHHHH",
        e_type,
        e_machine,
        e_version,
        e_entry,
        e_phoff,
        e_shoff,
        e_flags,
        e_ehsize,
        e_phentsize,
        e_phnum,
        e_shentsize,
        e_shnum,
        e_shstrndx,
    )

    # 2. Program Headers (4 * 32 = 128 bytes)
    # PH 0: ELF Header segment (0 to 0xb4)
    ph0 = struct.pack("<IIIIIIII", 0, 0, 0, 0, 0xB4, 0, 0x07000000, 0)
    # PH 1: MBN v6 metadata segment (offset 0x1000, 176 bytes)
    mbn_vaddr = entry_point + 0x7F000
    ph1 = struct.pack(
        "<IIIIIIII", 0, 0x1000, mbn_vaddr, mbn_vaddr, 0xB0, 0x1000, 0x02200000, 0x1000
    )
    # PH 2: U-Boot Code/Data LOAD segment (offset 0x12000)
    ph2 = struct.pack(
        "<IIIIIIII",
        1,
        0x12000,
        load_addr,
        load_addr,
        code_size,
        code_size,
        0x7,
        0x10000,
    )
    # PH 3: GNU_STACK segment
    ph3 = struct.pack("<IIIIIIII", 0x6474E551, 0x2000, 0, 0, 0, 0, 0x7, 0x10)

    head_block = elf_hdr + ph0 + ph1 + ph2 + ph3
    if len(head_block) != 0xB4:
        raise ValueError(
            f"ELF header block size mismatch: expected 0xb4, got {len(head_block)}"
        )

    # 3. Calculate SHA-256 hashes for segments
    h0 = hashlib.sha256(head_block).digest()
    h1 = b"\x00" * 32  # MBN segment hash is empty
    h2 = hashlib.sha256(code_data).digest()
    h3 = b"\x00" * 32  # Empty stack segment
    hash_table = h0 + h1 + h2 + h3

    # 4. MBN v6 Header (176 bytes = 0xb0)
    mbn_hdr = struct.pack(
        "<IIIIIIIIII",
        image_id,  # Image ID (21 for APPSBL)
        6,  # Header Version 6
        0,  # Image source
        0,  # Image destination
        128,  # Hash table size
        128,  # Code size / hash size
        0,  # Signature pointer
        0,  # Signature size
        0,  # Certificate chain pointer
        0,  # Certificate chain size
    )
    mbn_hdr += b"\x00" * 8  # Reserved padding
    mbn_hdr += hash_table

    if len(mbn_hdr) != 0xB0:
        raise ValueError(
            f"MBN header size mismatch: expected 0xb0, got {len(mbn_hdr)}"
        )

    # 5. Assemble final image
    total_size = 0x12000 + code_size
    out = bytearray(total_size)
    out[0:0xB4] = head_block
    out[0x1000 : 0x1000 + 0xB0] = mbn_hdr
    out[0x12000 : 0x12000 + code_size] = code_data

    return bytes(out)


def main():
    args = parse_args()
    code_data, entry_point, load_addr = extract_code_data(
        args.input, args.entry, args.load
    )
    mbn_image = pack_mbn_v6(code_data, entry_point, load_addr, args.image_id)

    with open(args.output, "wb") as f:
        f.write(mbn_image)

    print(
        f"MBN v6 generated successfully: {args.output} ({len(mbn_image)} bytes, code: {len(code_data)} bytes)"
    )


if __name__ == "__main__":
    main()

