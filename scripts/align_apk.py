#!/usr/bin/env python3
"""
CoreSurface Leica Companion — Pure-Python Android 16 (16 KB / 4 KB) APK Aligner.

Ensures every native library (`lib/**/*.so`) is stored UNCOMPRESSED (ZIP_STORED)
and 16384-byte (16 KB) page-aligned (automatically satisfies both 4 KB and 16 KB
Android 15/16 kernels for `extractNativeLibs="false"` `dlopen("...apk!/lib/...")`),
and `resources.arsc` is stored UNCOMPRESSED and 4-byte aligned.

Zero external tools required (works out-of-the-box in Termux with Python 3).
"""

import os
import sys
import zipfile

SO_ALIGN = 16384  # 16 KB page alignment (valid for both 4 KB and 16 KB Android kernels)
ARSC_ALIGN = 4    # 4-byte alignment required by Android 11+ AssetManager


def _required_alignment(filename: str) -> int:
    if filename.endswith(".so"):
        return SO_ALIGN
    if filename == "resources.arsc":
        return ARSC_ALIGN
    return 0


def align_apk(src_apk: str, dst_apk: str) -> dict:
    so_count = 0
    arsc_aligned = False
    total_entries = 0

    with zipfile.ZipFile(src_apk, "r") as zin, zipfile.ZipFile(dst_apk, "w") as zout:
        for item in zin.infolist():
            total_entries += 1
            data = zin.read(item.filename)
            align = _required_alignment(item.filename)

            out_info = zipfile.ZipInfo(filename=item.filename, date_time=item.date_time)
            out_info.external_attr = item.external_attr
            out_info.create_system = item.create_system

            if align > 0:
                out_info.compress_type = zipfile.ZIP_STORED
                fn_len = len(out_info.filename.encode("utf-8"))
                # Local file header is 30 bytes + filename length + extra length
                cur_pos = zout.fp.tell()
                base_offset = cur_pos + 30 + fn_len
                pad = (align - (base_offset % align)) % align
                out_info.extra = b"\x00" * pad
                zout.writestr(out_info, data, compress_type=zipfile.ZIP_STORED)
                if item.filename.endswith(".so"):
                    so_count += 1
                elif item.filename == "resources.arsc":
                    arsc_aligned = True
            else:
                out_info.compress_type = item.compress_type
                zout.writestr(out_info, data, compress_type=item.compress_type)

    return {
        "total_entries": total_entries,
        "so_aligned": so_count,
        "arsc_aligned": arsc_aligned,
    }


def main() -> int:
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <input.apk> <output_aligned.apk>", file=sys.stderr)
        return 1

    src_apk, dst_apk = sys.argv[1], sys.argv[2]
    if not os.path.isfile(src_apk):
        print(f"ERROR: Input APK not found: {src_apk}", file=sys.stderr)
        return 1

    stats = align_apk(src_apk, dst_apk)
    print(
        f"APK Aligner (16KB page-aligned): entries={stats['total_entries']}, "
        f"so_uncompressed_aligned={stats['so_aligned']}, arsc_aligned={stats['arsc_aligned']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
