#!/usr/bin/env python3
"""
CoreSurface Leica Companion — Surgical Smali Self-Patcher (Jalur A)
Clean-room, fail-closed smali patcher for a user's OWN stock HyperOS MiuiCamera.apk.

Rules:
  - Patches ONLY exact zero-argument boolean feature-gate methods (`()Z`) verified on
    HyperOS 2/3/4 MiuiCamera (e.g., isSupportCvType, supportCvType, isLeicaFilter,
    isSupportCvLens, isSupportCvLensModeSession, isSupportVideoMasterFilter).
  - NEVER touches abstract, native, interface, or parameterized methods.
  - Supports --mode core (Leica Authentic/Vibrant + LUTs + Watermark) and
    --mode full (+ Leica Master-Lens & Video Master Filter).
  - Fails closed (non-zero exit) if zero target methods are matched.
"""

import argparse
import json
import os
import re
import sys

CORE_METHODS = {
    "isSupportCvType",
    "supportCvType",
    "isLeicaFilter",
    "isSupportLeicaWatermark",
    "isSupportCvWatermark",
}

FULL_EXTRA_METHODS = {
    "isSupportCvLens",
    "isSupportCvLensModeSession",
    "isSupportVideoMasterFilter",
}

METHOD_START_RE = re.compile(
    r"^(\s*\.method\s+)(?P<mods>[^(\n]+?)\s+(?P<name>[A-Za-z0-9_$]+)\(\)Z\s*$"
)
METHOD_END_RE = re.compile(r"^\s*\.end\s+method\s*$")
CLASS_HEADER_RE = re.compile(r"^\s*\.class\s+(?P<mods>.+?)\s+(?P<cls>L[^;]+;)\s*$")


def patch_smali_text(text: str, targets: set):
    lines = text.splitlines(keepends=True)
    is_interface = False
    class_name = "unknown"

    for line in lines[:20]:
        m = CLASS_HEADER_RE.match(line)
        if m:
            class_name = m.group("cls")
            mods = m.group("mods").split()
            if "interface" in mods:
                is_interface = True
            break

    if is_interface:
        return text, []

    out = []
    patched = []
    i = 0
    n = len(lines)

    while i < n:
        line = lines[i]
        m = METHOD_START_RE.match(line)
        if m and m.group("name") in targets:
            mods = set(m.group("mods").split())
            if "abstract" in mods or "native" in mods:
                out.append(line)
                i += 1
                continue

            # Find matching .end method
            end_idx = None
            j = i + 1
            while j < n:
                if METHOD_END_RE.match(lines[j]):
                    end_idx = j
                    break
                j += 1

            if end_idx is None:
                out.append(line)
                i += 1
                continue

            # Emit clean minimal boolean true implementation
            out.append(line)
            out.append("    .locals 1\n")
            out.append("\n")
            out.append("    const/4 v0, 0x1\n")
            out.append("\n")
            out.append("    return v0\n")
            out.append(lines[end_idx])

            patched.append({
                "class": class_name,
                "method": m.group("name") + "()Z",
            })
            i = end_idx + 1
            continue

        out.append(line)
        i += 1

    return "".join(out), patched


def iter_smali_files(root_dir: str):
    for dirpath, dirnames, filenames in os.walk(root_dir):
        # Only walk smali* directories when pointing at an apktool root
        if os.path.abspath(dirpath) == os.path.abspath(root_dir):
            smali_dirs = [d for d in dirnames if d == "smali" or d.startswith("smali_")]
            if smali_dirs:
                dirnames[:] = sorted(smali_dirs)
        for fn in sorted(filenames):
            if fn.endswith(".smali"):
                yield os.path.join(dirpath, fn)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Surgical clean-room Leica smali self-patcher for stock HyperOS MiuiCamera."
    )
    parser.add_argument("smali_root", help="Decoded apktool directory or smali root directory")
    parser.add_argument(
        "--mode",
        choices=["core", "full"],
        default="full",
        help="core = Leica Authentic/Vibrant + LUTs/Watermark | full = core + Master-Lens + Video Master Filter",
    )
    parser.add_argument("--dry-run", action="store_true", help="Inspect matches without modifying files")
    parser.add_argument("--manifest", default="", help="Optional JSON output path for audit manifest")
    args = parser.parse_args()

    if not os.path.isdir(args.smali_root):
        print(f"ERROR: Directory not found: {args.smali_root}", file=sys.stderr)
        return 1

    targets = set(CORE_METHODS)
    if args.mode == "full":
        targets |= FULL_EXTRA_METHODS

    all_patched = []
    files_scanned = 0
    files_modified = 0

    for path in iter_smali_files(args.smali_root):
        files_scanned += 1
        with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
            orig = fh.read()

        # Fast pre-filter before running line parser
        if not any(t in orig for t in targets):
            continue

        updated, matched = patch_smali_text(orig, targets)
        if matched:
            rel = os.path.relpath(path, args.smali_root)
            for item in matched:
                item["file"] = rel
                all_patched.append(item)
            if not args.dry_run and updated != orig:
                with open(path, "w", encoding="utf-8", errors="surrogateescape") as fh:
                    fh.write(updated)
                files_modified += 1

    summary = {
        "mode": args.mode,
        "dry_run": args.dry_run,
        "files_scanned": files_scanned,
        "files_modified": files_modified,
        "patched_count": len(all_patched),
        "patched": all_patched,
    }

    if args.manifest:
        os.makedirs(os.path.dirname(os.path.abspath(args.manifest)), exist_ok=True)
        with open(args.manifest, "w", encoding="utf-8") as mf:
            json.dump(summary, mf, indent=2)

    print(
        f"Smali Self-Patcher ({args.mode}{', dry-run' if args.dry_run else ''}): "
        f"scanned={files_scanned}, patched={len(all_patched)} method(s) in {len({p['file'] for p in all_patched})} file(s)."
    )
    for item in all_patched:
        print(f"  + {item['class']}->{item['method']} ({item['file']})")

    if len(all_patched) == 0:
        print(
            "ERROR: Zero verified Leica/CvType target methods found. Aborting fail-closed.",
            file=sys.stderr,
        )
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
