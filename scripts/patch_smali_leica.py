#!/usr/bin/env python3
"""
CoreSurface Leica Companion — Surgical Smali Self-Patcher v2 (Jalur A)
Clean-room, fail-closed smali patcher for a user's OWN stock HyperOS MiuiCamera.apk.

Two-Stage Automatic Resolution (works on R8 + Unicode-obfuscated HyperOS 2/3/4 APKs):
  Stage 1 — Dynamic @JacocoIgnore Anchor Discovery:
    Locates methods annotated with `@JacocoIgnore(key = "<feature>")` (e.g.,
    isSupportCvType, isSupportThemeCV, isSupportCvLens, isSupportVideoMasterFilter)
    and inspects their `iget-object ... -> invoke-virtual {vN}, <FeatureClass>-><method>()Z`
    calls to automatically resolve the exact obfuscated `com.mi.device.Common` class
    and method names for THIS specific APK build (zero hardcoded obfuscated names!).
  Stage 2 — Inheritance Graph + Surgical Patch:
    Resolves `<FeatureClass>` AND all device subclasses (e.g. Kunzite, Garnet, etc.)
    extending it, and patches ONLY the resolved zero-arg boolean `()Z` methods
    (never touching abstract, native, interface, or parameterized methods).
  Fallback:
    Also supports direct unobfuscated zero-arg boolean methods on older builds.
"""

import argparse
import json
import os
import re
import sys

CORE_JACOCO_KEYS = {
    "isSupportCvType",
    "isSupportThemeCV",
}

FULL_EXTRA_JACOCO_KEYS = {
    "isSupportCvLens",
    "isSupportCvLensModeSession",
    "isSupportVideoMasterFilter",
    "isCinemasterSupported",
}

DIRECT_CORE_METHODS = {
    "isSupportCvType",
    "supportCvType",
    "isSupportThemeCV",
    "isSupportLeicaWatermark",
    "isSupportCvWatermark",
}

DIRECT_FULL_EXTRA_METHODS = {
    "isSupportCvLens",
    "isSupportCvLensModeSession",
    "isSupportVideoMasterFilter",
}

CLASS_HEADER_RE = re.compile(r"^\s*\.class\s+(?P<mods>.+?)\s+(?P<cls>L[^;\s]+;)\s*$")
SUPER_HEADER_RE = re.compile(r"^\s*\.super\s+(?P<super>L[^;\s]+;)\s*$")
METHOD_START_ANY_RE = re.compile(
    r"^(\s*\.method\s+)(?P<mods>[^(\n]+?)\s+(?P<name>[^(\s]+)\((?P<params>[^)]*)\)(?P<ret>\S+)\s*$"
)
METHOD_END_RE = re.compile(r"^\s*\.end\s+method\s*$")
JACOCO_KEY_RE = re.compile(r'^\s*key\s*=\s*"(?P<key>[^"]+)"\s*$')
IGET_FEATURE_RE = re.compile(
    r"^\s*iget-object\s+(?P<reg>[vp]\d+),\s*[vp]\d+,\s*L[^;]+;->[^:]+:(?P<cls>L[^;\s]+;)\s*$"
)
INVOKE_BOOL_RE = re.compile(
    r"^\s*invoke-(?:virtual|interface)\s+\{(?P<reg>[vp]\d+)\},\s*(?P<cls>L[^;\s]+;)->(?P<meth>[^(\s]+)\(\)Z\s*$"
)

# Framework/Android classes that must NEVER be treated as Xiaomi device feature classes
IGNORED_CLASS_PREFIXES = (
    "Landroid/",
    "Landroidx/",
    "Ljava/",
    "Ljavax/",
    "Lkotlin/",
    "Lkotlinx/",
    "Lmiuix/",
    "Lcom/android/camera/data/",
)


def is_candidate_feature_class(cls_desc: str) -> bool:
    for pref in IGNORED_CLASS_PREFIXES:
        if cls_desc.startswith(pref):
            return False
    return True


def iter_smali_files(root_dir: str):
    for dirpath, dirnames, filenames in os.walk(root_dir):
        if os.path.abspath(dirpath) == os.path.abspath(root_dir):
            smali_dirs = [d for d in dirnames if d == "smali" or d.startswith("smali_")]
            if smali_dirs:
                dirnames[:] = sorted(smali_dirs)
        for fn in sorted(filenames):
            if fn.endswith(".smali"):
                yield os.path.join(dirpath, fn)


def parse_class_meta(text: str):
    cls_name = ""
    super_name = ""
    is_interface = False
    for line in text.splitlines()[:25]:
        m = CLASS_HEADER_RE.match(line)
        if m:
            cls_name = m.group("cls")
            if "interface" in m.group("mods").split():
                is_interface = True
            continue
        ms = SUPER_HEADER_RE.match(line)
        if ms:
            super_name = ms.group("super")
            if cls_name:
                break
    return cls_name, super_name, is_interface


def discover_jacoco_targets(text: str, jacoco_keys: set):
    """Find (feature_class, method_name, jacoco_key) pairs inside @JacocoIgnore-annotated methods."""
    found = []
    lines = text.splitlines()
    n = len(lines)
    i = 0
    while i < n:
        if lines[i].lstrip().startswith(".method "):
            end_idx = i + 1
            matched_key = None
            in_jacoco = False
            while end_idx < n and not METHOD_END_RE.match(lines[end_idx]):
                s = lines[end_idx]
                if "JacocoIgnore;" in s:
                    in_jacoco = True
                elif in_jacoco:
                    if ".end annotation" in s:
                        in_jacoco = False
                    else:
                        km = JACOCO_KEY_RE.match(s)
                        if km and km.group("key") in jacoco_keys:
                            matched_key = km.group("key")
                end_idx += 1

            if matched_key:
                # Track register -> class from iget-object and look for invoke-virtual {reg}, cls->meth()Z
                reg_cls = {}
                for body_line in lines[i + 1 : end_idx]:
                    ig = IGET_FEATURE_RE.match(body_line)
                    if ig:
                        reg_cls[ig.group("reg")] = ig.group("cls")
                        continue
                    inv = INVOKE_BOOL_RE.match(body_line)
                    if inv:
                        tcls = inv.group("cls")
                        tmeth = inv.group("meth")
                        treg = inv.group("reg")
                        if is_candidate_feature_class(tcls) and (
                            reg_cls.get(treg) == tcls or "/" not in tcls
                        ):
                            found.append((tcls, tmeth, matched_key))
                            break
            i = end_idx + 1
        else:
            i += 1
    return found


def patch_smali_methods(text: str, target_methods: set):
    lines = text.splitlines(keepends=True)
    cls_name, _, is_interface = parse_class_meta(text)
    if is_interface:
        return text, []

    out = []
    patched = []
    i = 0
    n = len(lines)

    while i < n:
        line = lines[i]
        m = METHOD_START_ANY_RE.match(line)
        if m and m.group("params") == "" and m.group("ret") == "Z" and m.group("name") in target_methods:
            mods = set(m.group("mods").split())
            if "abstract" in mods or "native" in mods:
                out.append(line)
                i += 1
                continue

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

            out.append(line)
            out.append("    .locals 1\n")
            out.append("\n")
            out.append("    const/4 v0, 0x1\n")
            out.append("\n")
            out.append("    return v0\n")
            out.append(lines[end_idx])

            patched.append({
                "class": cls_name or "unknown",
                "method": m.group("name") + "()Z",
            })
            i = end_idx + 1
            continue

        out.append(line)
        i += 1

    return "".join(out), patched


def resolve_subclasses(base_classes: set, super_map: dict) -> set:
    """Return base_classes plus all transitive subclasses from super_map (cls -> super)."""
    resolved = set(base_classes)
    changed = True
    while changed:
        changed = False
        for cls_name, sup_name in super_map.items():
            if sup_name in resolved and cls_name not in resolved:
                resolved.add(cls_name)
                changed = True
    return resolved


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Surgical clean-room Leica smali self-patcher v2 (Dynamic @JacocoIgnore Resolver)."
    )
    parser.add_argument("smali_root", help="Decoded apktool directory or smali root directory")
    parser.add_argument(
        "--mode",
        choices=["core", "full"],
        default="full",
        help="core = Leica Authentic/Vibrant + ThemeCV + Watermark | full = core + Master-Lens + Video Master Filter",
    )
    parser.add_argument("--dry-run", action="store_true", help="Inspect matches without modifying files")
    parser.add_argument("--manifest", default="", help="Optional JSON output path for audit manifest")
    args = parser.parse_args()

    if not os.path.isdir(args.smali_root):
        print(f"ERROR: Directory not found: {args.smali_root}", file=sys.stderr)
        return 1

    jacoco_keys = set(CORE_JACOCO_KEYS)
    direct_methods = set(DIRECT_CORE_METHODS)
    if args.mode == "full":
        jacoco_keys |= FULL_EXTRA_JACOCO_KEYS
        direct_methods |= DIRECT_FULL_EXTRA_METHODS

    # Pass 1: Index class hierarchy + discover @JacocoIgnore feature targets + direct fallback files
    class_to_path = {}
    super_map = {}
    discovered_map = {}  # base_cls -> set(method_names)
    discovered_keys = []
    direct_candidate_paths = []
    files_scanned = 0

    for path in iter_smali_files(args.smali_root):
        files_scanned += 1
        with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
            text = fh.read()

        cls_name, super_name, is_iface = parse_class_meta(text)
        if cls_name:
            class_to_path[cls_name] = path
            if super_name:
                super_map[cls_name] = super_name

        if "JacocoIgnore;" in text and any(k in text for k in jacoco_keys):
            for tcls, tmeth, tkey in discover_jacoco_targets(text, jacoco_keys):
                discovered_map.setdefault(tcls, set()).add(tmeth)
                discovered_keys.append({"key": tkey, "class": tcls, "method": tmeth + "()Z"})

        if not is_iface and any(dm in text for dm in direct_methods):
            direct_candidate_paths.append(path)

    # Pass 2: Scope strictly to Common base class(es) with device subclasses (avoids accidental UI helper patches)
    subclass_families = {
        base_cls: resolve_subclasses({base_cls}, super_map)
        for base_cls in discovered_map
    }
    has_device_hierarchy = any(len(fam) > 1 for fam in subclass_families.values())
    if has_device_hierarchy:
        allowed_bases = {cls for cls, fam in subclass_families.items() if len(fam) > 1}
        discovered_map = {k: v for k, v in discovered_map.items() if k in allowed_bases}
        discovered_keys = [dk for dk in discovered_keys if dk["class"] in allowed_bases]

    path_to_methods = {}
    for base_cls, meths in discovered_map.items():
        for cls_name in subclass_families[base_cls]:
            p = class_to_path.get(cls_name)
            if p:
                path_to_methods.setdefault(p, set()).update(meths)

    # Include direct unobfuscated method matches (for older/unobfuscated ROMs)
    for p in direct_candidate_paths:
        path_to_methods.setdefault(p, set()).update(direct_methods)

    # Pass 3: Apply surgical patches
    all_patched = []
    files_modified = 0

    for path in sorted(path_to_methods.keys()):
        target_meths = path_to_methods[path]
        with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
            orig = fh.read()
        updated, matched = patch_smali_methods(orig, target_meths)
        if matched:
            rel = os.path.relpath(path, args.smali_root)
            for item in matched:
                item["file"] = rel
                all_patched.append(item)
            if not args.dry_run and updated != orig:
                with open(path, "w", encoding="utf-8", errors="surrogateescape") as fh:
                    fh.write(updated)
                files_modified += 1

    # Deduplicate discovered_keys for clean reporting
    seen_dk = set()
    unique_dk = []
    for item in discovered_keys:
        sig = (item["key"], item["class"], item["method"])
        if sig not in seen_dk:
            seen_dk.add(sig)
            unique_dk.append(item)

    summary = {
        "mode": args.mode,
        "dry_run": args.dry_run,
        "files_scanned": files_scanned,
        "files_modified": files_modified,
        "jacoco_resolved": unique_dk,
        "patched_count": len(all_patched),
        "patched": all_patched,
    }

    if args.manifest:
        os.makedirs(os.path.dirname(os.path.abspath(args.manifest)), exist_ok=True)
        with open(args.manifest, "w", encoding="utf-8") as mf:
            json.dump(summary, mf, indent=2, ensure_ascii=False)

    print(
        f"Smali Self-Patcher v2 ({args.mode}{', dry-run' if args.dry_run else ''}): "
        f"scanned={files_scanned}, jacoco_gates={len(unique_dk)}, "
        f"patched={len(all_patched)} method(s) in {len({p['file'] for p in all_patched})} file(s)."
    )
    for dk in unique_dk:
        print(f"  [Jacoco] {dk['key']} -> {dk['class']}->{dk['method']}")
    for item in all_patched[:30]:
        print(f"  + {item['class']}->{item['method']} ({item['file']})")
    if len(all_patched) > 30:
        print(f"  ... and {len(all_patched) - 30} more device subclass override(s).")

    if len(all_patched) == 0:
        print(
            "ERROR: Zero verified Leica/CvType target methods found. Aborting fail-closed.",
            file=sys.stderr,
        )
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
