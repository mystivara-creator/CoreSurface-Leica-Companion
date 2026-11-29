#!/usr/bin/env python3
"""
CoreSurface Leica Companion — Surgical Smali Self-Patcher v3 (Track A)
Clean-room, fail-closed smali patcher for a user's OWN stock HyperOS MiuiCamera.apk.

Multi-Stage Automatic Resolution (works on R8 + Unicode-obfuscated HyperOS 2/3/4 APKs
with ZERO hardcoded obfuscated class or method names):
  Stage 0 — Dynamic resources.arsc R&D Permission Toast Suppressor:
    Parses resources.arsc in pure Python to find the exact resId for the re-signed
    priv-app R&D toast ("权限受限，请联系研发") and replaces ONLY its void Toast
    invoke-static call with `nop` (preserving registers, labels, and control flow).
  Stage 1 — Dynamic Feature Gate Discovery:
    a) @JacocoIgnore Direct & 1-Hop Wrapper Resolver:
       Resolves both direct `Common-><m>()Z` and 1-hop `DataItemFeature-><w>()Z -> Common-><m>()Z`
       gates (isSupportCvType, isSupportThemeCV / !isSupportThemeCV, isSupportVideoMasterFilter,
       isPortraitStyleSlideNeeded, isSupportCvLens, isCinemasterSupported).
    b) Semantic DataItemFeature String-Anchor Resolver:
       Identifies the DataItemFeature class dynamically (the class holding a field of type
       `Common`), then resolves:
       - "NoMadrid" master Leica gate (unlocks Leica Shutter Sounds, Leica Filters & Guide)
       - "LCC" Leica Co-Engineered / Custom Watermark gate (full mode)
    c) Semantic Watermark Caller-Anchor Resolver (full mode):
       - ExternalWatermarkProcess -> 1-hop Common boolean (Leica external watermark & fonts)
       - AIWaterModuleEntry->support()Z -> 1-hop Common boolean (AI Watermark mode)
       - WmReminderPreference -> direct Common boolean gates (Watermark V2 settings)
    d) Direct Unobfuscated Fallback:
       Preserves full compatibility with older unobfuscated MiuiCamera builds.
  Stage 2 — Inheritance Graph + Surgical Patch:
    Resolves `Common` AND all transitive device subclasses, patching ONLY zero-arg
    boolean `()Z` methods (never touching abstract, native, interface, or parameterized methods).
"""

import argparse
import json
import os
import re
import struct
import sys

CORE_JACOCO_KEYS = {
    "isSupportCvType",
    "isSupportThemeCV",
    "!isSupportThemeCV",
}

FULL_EXTRA_JACOCO_KEYS = {
    "isSupportCvLens",
    "isSupportCvLensModeSession",
    "isSupportVideoMasterFilter",
    "isPortraitStyleSlideNeeded",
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
    "isPortraitStyleSlideNeeded",
}

RD_TOAST_STRINGS = (
    "\u6743\u9650\u53d7\u9650\uff0c\u8bf7\u8054\u7cfb\u7814\u53d1",  # 权限受限，请联系研发
    "Permission restricted, please contact R&D",
)

CLASS_HEADER_RE = re.compile(r"^\s*\.class\s+(?P<mods>.+?)\s+(?P<cls>L[^;\s]+;)\s*$")
SUPER_HEADER_RE = re.compile(r"^\s*\.super\s+(?P<super>L[^;\s]+;)\s*$")
FIELD_DEF_RE = re.compile(r"^\s*\.field\s+[^:\n]+:(?P<type>L[^;\s]+;)\s*$")
METHOD_START_ANY_RE = re.compile(
    r"^(\s*\.method\s+)(?P<mods>[^(\n]+?)\s+(?P<name>[^(\s]+)\((?P<params>[^)]*)\)(?P<ret>\S+)\s*$"
)
METHOD_END_RE = re.compile(r"^\s*\.end\s+method\s*$")
JACOCO_KEY_RE = re.compile(r'^\s*key\s*=\s*"(?P<key>[^"]+)"\s*$')
IGET_FEATURE_RE = re.compile(
    r"^\s*iget-object\s+(?P<reg>[vp]\d+),\s*[vp]\d+,\s*L[^;]+;->[^:]+:(?P<cls>L[^;\s]+;)\s*$"
)
SGET_FEATURE_RE = re.compile(
    r"^\s*sget-object\s+(?P<reg>[vp]\d+),\s*L[^;]+;->[^:]+:(?P<cls>L[^;\s]+;)\s*$"
)
INVOKE_BOOL_RE = re.compile(
    r"^\s*invoke-(?:virtual|interface|static)\s+\{(?P<regs>[^}]*)\},\s*(?P<cls>L[^;\s]+;)->(?P<meth>[^(\s]+)\(\)Z\s*$"
)
CONST_HEX_RE = re.compile(
    r"^\s*const(?:/high16)?\s+(?P<reg>[vp]\d+),\s*(?P<val>0x[0-9a-fA-F]+)\s*$"
)
TOAST_INVOKE_RE = re.compile(
    r"^(?P<indent>\s*)invoke-static\s+\{(?P<regs>[^}]*)\},\s*(?P<cls>L[^;\s]+;)->(?P<meth>[^(\s]+)\(Landroid/content/Context;I(?:Z)?\)V\s*$"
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


def find_arsc_res_ids(arsc_path: str, needles) -> list:
    """Pure-Python resources.arsc parser resolving string needles -> 0x7f...... resIds."""
    if not os.path.isfile(arsc_path):
        return []
    with open(arsc_path, "rb") as fh:
        arsc = fh.read()
    if len(arsc) < 12:
        return []
    rtype, hdr_sz, _ = struct.unpack_from("<HHI", arsc, 0)
    if rtype != 0x0002:
        return []

    pos = hdr_sz
    strings = []
    res_ids = set()
    arsc_len = len(arsc)

    while pos + 8 <= arsc_len:
        ctype, chdr_sz, csz = struct.unpack_from("<HHI", arsc, pos)
        if csz < 8 or pos + csz > arsc_len:
            break
        if ctype == 0x0001 and not strings and pos + 28 <= arsc_len:
            sc, _, flags, s_start, _ = struct.unpack_from("<IIIII", arsc, pos + 8)
            utf8 = bool(flags & (1 << 8))
            if pos + chdr_sz + sc * 4 <= pos + csz:
                offs = struct.unpack_from(f"<{sc}I", arsc, pos + chdr_sz)
                base = pos + s_start
                for off in offs:
                    p = base + off
                    if p >= pos + csz:
                        strings.append("")
                        continue
                    if utf8:
                        b = arsc[p]
                        p += 2 if (b & 0x80) else 1
                        if p >= pos + csz:
                            strings.append("")
                            continue
                        b = arsc[p]
                        if b & 0x80 and p + 1 < pos + csz:
                            blen = ((b & 0x7F) << 8) | arsc[p + 1]
                            p += 2
                        else:
                            blen = b
                            p += 1
                        strings.append(arsc[p : p + blen].decode("utf-8", "replace"))
                    else:
                        if p + 2 > pos + csz:
                            strings.append("")
                            continue
                        ulen = struct.unpack_from("<H", arsc, p)[0]
                        p += 2
                        if ulen & 0x8000 and p + 2 <= pos + csz:
                            ulen = ((ulen & 0x7FFF) << 16) | struct.unpack_from("<H", arsc, p)[0]
                            p += 2
                        strings.append(arsc[p : p + ulen * 2].decode("utf-16le", "replace"))
        elif ctype == 0x0200 and strings:
            pkg_id = struct.unpack_from("<I", arsc, pos + 8)[0]
            target_idxs = {
                idx for idx, s in enumerate(strings) if any(nd in s for nd in needles)
            }
            if target_idxs:
                p2 = pos + chdr_sz
                end2 = pos + csz
                while p2 + 8 <= end2:
                    st, shs, ssz = struct.unpack_from("<HHI", arsc, p2)
                    if ssz < 8 or p2 + ssz > end2:
                        break
                    if st == 0x0201 and p2 + 20 <= end2:
                        type_id = arsc[p2 + 8]
                        tflags = arsc[p2 + 9]
                        ec, es = struct.unpack_from("<II", arsc, p2 + 12)
                        ebase = p2 + es
                        pairs = []
                        if tflags & 1:  # FLAG_SPARSE
                            if p2 + shs + ec * 4 <= p2 + ssz:
                                for idx, off16 in struct.iter_unpack(
                                    "<HH", arsc[p2 + shs : p2 + shs + ec * 4]
                                ):
                                    if off16 != 0xFFFF:
                                        pairs.append((idx, off16 * 4))
                        elif tflags & 2:  # FLAG_OFFSET16
                            if p2 + shs + ec * 2 <= p2 + ssz:
                                for idx, off16 in enumerate(
                                    struct.unpack_from(f"<{ec}H", arsc, p2 + shs)
                                ):
                                    if off16 != 0xFFFF:
                                        pairs.append((idx, off16 * 4))
                        else:
                            if p2 + shs + ec * 4 <= p2 + ssz:
                                for idx, off32 in enumerate(
                                    struct.unpack_from(f"<{ec}I", arsc, p2 + shs)
                                ):
                                    if off32 != 0xFFFFFFFF:
                                        pairs.append((idx, off32))
                        for eid, eo in pairs:
                            ep = ebase + eo
                            if ep + 12 > p2 + ssz:
                                continue
                            esz, eflags = struct.unpack_from("<HH", arsc, ep)
                            if not (eflags & 1) and ep + esz + 8 <= p2 + ssz:
                                vtype = arsc[ep + esz + 3]
                                vdata = struct.unpack_from("<I", arsc, ep + esz + 4)[0]
                                if vtype == 3 and vdata in target_idxs:
                                    res_ids.add(f"0x{(pkg_id << 24) | (type_id << 16) | eid:08x}")
                    p2 += ssz
        pos += csz

    return sorted(res_ids)


def suppress_rd_toast(text: str, res_ids_lower: set):
    """Replace void Context/resId toast invoke-static calls for res_ids with `nop`."""
    if not res_ids_lower:
        return text, []
    cls_name, _, is_iface = parse_class_meta(text)
    if is_iface:
        return text, []

    lines = text.splitlines(keepends=True)
    out = list(lines)
    suppressed = []
    n = len(lines)
    cur_method = "unknown"

    i = 0
    while i < n:
        mm = METHOD_START_ANY_RE.match(lines[i])
        if mm:
            cur_method = f"{mm.group('name')}({mm.group('params')}){mm.group('ret')}"
            i += 1
            continue
        cm = CONST_HEX_RE.match(lines[i])
        if cm and cm.group("val").lower() in res_ids_lower:
            reg = cm.group("reg")
            res_id = cm.group("val").lower()
            steps = 0
            j = i + 1
            while j < n and steps < 8:
                s = lines[j].strip()
                if not s:
                    j += 1
                    continue
                if (
                    s.startswith(".end method")
                    or s.startswith(":")
                    or s.startswith("return")
                    or s.startswith("goto")
                ):
                    break
                steps += 1
                tm = TOAST_INVOKE_RE.match(lines[j])
                if tm:
                    arg_regs = [r.strip() for r in tm.group("regs").split(",") if r.strip()]
                    if reg in arg_regs:
                        out[j] = f"{tm.group('indent')}nop\n"
                        suppressed.append(
                            {
                                "res_id": res_id,
                                "class": cls_name or "unknown",
                                "method": cur_method,
                                "suppressed_call": f"{tm.group('cls')}->{tm.group('meth')}",
                            }
                        )
                        break
                j += 1
        i += 1

    return "".join(out), suppressed


def parse_methods(text: str):
    """Yield (name, params, ret, mods_set, body_lines) for each method in a smali file."""
    lines = text.splitlines()
    n = len(lines)
    i = 0
    while i < n:
        m = METHOD_START_ANY_RE.match(lines[i])
        if m:
            j = i + 1
            while j < n and not METHOD_END_RE.match(lines[j]):
                j += 1
            yield (
                m.group("name"),
                m.group("params"),
                m.group("ret"),
                set(m.group("mods").split()),
                lines[i + 1 : j],
            )
            i = j + 1
        else:
            i += 1


def discover_jacoco_targets(text: str, jacoco_keys: set):
    """Find (target_class, method_name, jacoco_key) pairs inside @JacocoIgnore-annotated methods."""
    found = []
    for _, _, _, _, body in parse_methods(text):
        matched_key = None
        in_jacoco = False
        for s in body:
            if "JacocoIgnore;" in s:
                in_jacoco = True
            elif in_jacoco:
                if ".end annotation" in s:
                    in_jacoco = False
                else:
                    km = JACOCO_KEY_RE.match(s)
                    if km and km.group("key") in jacoco_keys:
                        matched_key = km.group("key")
                        break

        if not matched_key:
            continue

        reg_cls = {}
        seen_in_method = set()
        for body_line in body:
            ig = IGET_FEATURE_RE.match(body_line)
            if ig:
                reg_cls[ig.group("reg")] = ig.group("cls")
                continue
            sg = SGET_FEATURE_RE.match(body_line)
            if sg:
                reg_cls[sg.group("reg")] = sg.group("cls")
                continue
            inv = INVOKE_BOOL_RE.match(body_line)
            if inv:
                tcls = inv.group("cls")
                tmeth = inv.group("meth")
                regs = [r.strip() for r in inv.group("regs").split(",") if r.strip()]
                if not is_candidate_feature_class(tcls):
                    continue
                is_static_zero = len(regs) == 0 and "invoke-static" in body_line
                is_bound_reg = len(regs) == 1 and (
                    reg_cls.get(regs[0]) == tcls or "/" not in tcls
                )
                if is_static_zero or is_bound_reg:
                    sig = (tcls, tmeth, matched_key)
                    if sig not in seen_in_method:
                        seen_in_method.add(sig)
                        found.append(sig)
    return found


def extract_single_common_bool_call(body_lines, common_bases: set):
    """If a wrapper method invokes exactly one unique Common->()Z method, return (cls, meth)."""
    calls = set()
    for line in body_lines:
        inv = INVOKE_BOOL_RE.match(line)
        if inv and inv.group("cls") in common_bases:
            calls.add((inv.group("cls"), inv.group("meth")))
    if len(calls) == 1:
        return next(iter(calls))
    return None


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
        if (
            m
            and m.group("params") == ""
            and m.group("ret") == "Z"
            and m.group("name") in target_methods
        ):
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

            patched.append(
                {
                    "class": cls_name or "unknown",
                    "method": m.group("name") + "()Z",
                }
            )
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
        description="Surgical clean-room Leica smali self-patcher v3 (Dynamic Resolver + R&D Toast Suppressor)."
    )
    parser.add_argument("smali_root", help="Decoded apktool directory or smali root directory")
    parser.add_argument(
        "--mode",
        choices=["core", "full"],
        default="full",
        help="core = Leica Authentic/Vibrant + Shutter Sounds + ThemeCV | full = + Leica Watermark + AI Watermark + Portrait Style + Video Master Filter",
    )
    parser.add_argument(
        "--keep-rd-toast",
        action="store_true",
        help="Do not suppress the re-signed priv-app R&D permission toast from resources.arsc",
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

    # Stage 0: Resolve R&D permission toast resource ID(s) from resources.arsc
    rd_toast_res_ids = []
    if not args.keep_rd_toast:
        arsc_path = os.path.join(args.smali_root, "resources.arsc")
        rd_toast_res_ids = find_arsc_res_ids(arsc_path, RD_TOAST_STRINGS)
    rd_toast_res_set = {rid.lower() for rid in rd_toast_res_ids}

    # Pass 1: Index class hierarchy, field references, @JacocoIgnore targets, semantic anchors & toast files
    class_to_path = {}
    super_map = {}
    field_holders = {}  # field_type_cls -> set(holder_cls)
    jacoco_raw = []  # (tcls, tmeth, tkey)
    direct_candidate_paths = []
    ext_wm_paths = []
    ai_wm_entry_paths = []
    wm_reminder_paths = []
    toast_candidate_paths = []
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
            if not is_iface and ".field " in text:
                for line in text.splitlines():
                    fm = FIELD_DEF_RE.match(line)
                    if fm:
                        ftype = fm.group("type")
                        if is_candidate_feature_class(ftype):
                            field_holders.setdefault(ftype, set()).add(cls_name)

        if "JacocoIgnore;" in text and any(k in text for k in jacoco_keys):
            jacoco_raw.extend(discover_jacoco_targets(text, jacoco_keys))

        if not is_iface and any(dm in text for dm in direct_methods):
            direct_candidate_paths.append(path)

        if args.mode == "full" and not is_iface:
            if "ExternalWatermarkProcess" in text:
                ext_wm_paths.append(path)
            if cls_name.endswith("/AIWaterModuleEntry;"):
                ai_wm_entry_paths.append(path)
            if cls_name.endswith("/WmReminderPreference;"):
                wm_reminder_paths.append(path)

        if rd_toast_res_set and not is_iface:
            low = text.lower()
            if any(rid in low for rid in rd_toast_res_set):
                toast_candidate_paths.append(path)

    # Pass 2: Identify Common base class(es) (classes with device subclasses) and DataItemFeature holder(s)
    candidate_classes = {tcls for tcls, _, _ in jacoco_raw}
    subclass_families = {
        cls: resolve_subclasses({cls}, super_map) for cls in candidate_classes
    }
    common_bases = {cls for cls, fam in subclass_families.items() if len(fam) > 1}

    # Discover DataItemFeature wrapper class(es) holding a field of type Common
    data_item_feature_classes = set()
    for base_cls in common_bases:
        for holder in field_holders.get(base_cls, ()):
            if holder not in subclass_families.get(base_cls, set()):
                data_item_feature_classes.add(holder)

    # Parse DataItemFeature methods once for 1-hop unwrapping & semantic string anchors
    dif_methods = {}  # dif_cls -> {meth_name: (params, ret, mods, body_lines)}
    for dif_cls in data_item_feature_classes:
        dif_path = class_to_path.get(dif_cls)
        if not dif_path:
            continue
        with open(dif_path, "r", encoding="utf-8", errors="surrogateescape") as fh:
            dif_text = fh.read()
        dif_methods[dif_cls] = {}
        for mname, mparams, mret, mmods, mbody in parse_methods(dif_text):
            if mparams == "" and mret == "Z":
                dif_methods[dif_cls][mname] = (mmods, mbody)

    discovered_common = {}  # base_cls -> set(method_names)
    discovered_wrappers = {}  # dif_cls -> set(method_names)
    discovered_keys = []

    # Stage 1A: Resolve @JacocoIgnore targets (direct Common OR 1-hop DataItemFeature -> Common)
    has_device_hierarchy = bool(common_bases)
    for tcls, tmeth, tkey in jacoco_raw:
        if has_device_hierarchy:
            if tcls in common_bases:
                discovered_common.setdefault(tcls, set()).add(tmeth)
                discovered_keys.append({"key": tkey, "class": tcls, "method": tmeth + "()Z"})
            elif tcls in dif_methods and tmeth in dif_methods[tcls]:
                _, wbody = dif_methods[tcls][tmeth]
                unwrapped = extract_single_common_bool_call(wbody, common_bases)
                if unwrapped:
                    c_cls, c_meth = unwrapped
                    discovered_common.setdefault(c_cls, set()).add(c_meth)
                    discovered_keys.append(
                        {
                            "key": f"{tkey} (via {tcls}->{tmeth}()Z)",
                            "class": c_cls,
                            "method": c_meth + "()Z",
                        }
                    )
        else:
            discovered_common.setdefault(tcls, set()).add(tmeth)
            discovered_keys.append({"key": tkey, "class": tcls, "method": tmeth + "()Z"})

    # Stage 1B: Semantic string anchors inside DataItemFeature ("NoMadrid" master Leica & "LCC")
    for dif_cls, mmap in dif_methods.items():
        for wname, (_, wbody) in mmap.items():
            joined = "\n".join(wbody)
            if '"NoMadrid"' in joined:
                discovered_wrappers.setdefault(dif_cls, set()).add(wname)
                discovered_keys.append(
                    {
                        "key": "isSupportLeicaMaster(NoMadrid)",
                        "class": dif_cls,
                        "method": wname + "()Z",
                    }
                )
                unwrapped = extract_single_common_bool_call(wbody, common_bases)
                if unwrapped:
                    c_cls, c_meth = unwrapped
                    discovered_common.setdefault(c_cls, set()).add(c_meth)
                    discovered_keys.append(
                        {
                            "key": "isSupportLeicaMaster(NoMadrid->Common)",
                            "class": c_cls,
                            "method": c_meth + "()Z",
                        }
                    )
            if args.mode == "full" and '"LCC"' in joined and "Ljava/lang/String;->equals" in joined:
                discovered_wrappers.setdefault(dif_cls, set()).add(wname)
                discovered_keys.append(
                    {
                        "key": "isSupportLeicaCoEngineered(LCC)",
                        "class": dif_cls,
                        "method": wname + "()Z",
                    }
                )

    # Stage 1C: Semantic Watermark caller anchors (full mode)
    if args.mode == "full" and common_bases:
        # ExternalWatermarkProcess -> DataItemFeature->()Z -> Common->()Z
        for path in ext_wm_paths:
            with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
                txt = fh.read()
            for _, _, _, _, body in parse_methods(txt):
                if not any("ExternalWatermarkProcess" in ln for ln in body):
                    continue
                for ln in body:
                    inv = INVOKE_BOOL_RE.match(ln)
                    if inv and inv.group("cls") in dif_methods:
                        wname = inv.group("meth")
                        if wname in dif_methods[inv.group("cls")]:
                            unwrapped = extract_single_common_bool_call(
                                dif_methods[inv.group("cls")][wname][1], common_bases
                            )
                            if unwrapped:
                                c_cls, c_meth = unwrapped
                                discovered_common.setdefault(c_cls, set()).add(c_meth)
                                discovered_keys.append(
                                    {
                                        "key": "isSupportExternalLeicaWatermark",
                                        "class": c_cls,
                                        "method": c_meth + "()Z",
                                    }
                                )

        # AIWaterModuleEntry->support()Z -> DataItemFeature->()Z -> Common->()Z
        for path in ai_wm_entry_paths:
            with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
                txt = fh.read()
            for mname, mparams, mret, _, body in parse_methods(txt):
                if mname != "support" or mparams != "" or mret != "Z":
                    continue
                for ln in body:
                    inv = INVOKE_BOOL_RE.match(ln)
                    if inv and inv.group("cls") in dif_methods:
                        wname = inv.group("meth")
                        if wname in dif_methods[inv.group("cls")]:
                            unwrapped = extract_single_common_bool_call(
                                dif_methods[inv.group("cls")][wname][1], common_bases
                            )
                            if unwrapped:
                                c_cls, c_meth = unwrapped
                                discovered_common.setdefault(c_cls, set()).add(c_meth)
                                discovered_keys.append(
                                    {
                                        "key": "isSupportAIWatermark",
                                        "class": c_cls,
                                        "method": c_meth + "()Z",
                                    }
                                )

        # WmReminderPreference -> direct Common->()Z watermark V2 gates
        for path in wm_reminder_paths:
            with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
                txt = fh.read()
            for ln in txt.splitlines():
                inv = INVOKE_BOOL_RE.match(ln)
                if inv and inv.group("cls") in common_bases:
                    c_cls = inv.group("cls")
                    c_meth = inv.group("meth")
                    discovered_common.setdefault(c_cls, set()).add(c_meth)
                    discovered_keys.append(
                        {
                            "key": "isSupportWmSettingV2",
                            "class": c_cls,
                            "method": c_meth + "()Z",
                        }
                    )

    # Assemble file -> target methods map
    path_to_methods = {}
    for base_cls, meths in discovered_common.items():
        family = subclass_families.get(base_cls, {base_cls})
        for cls_name in family:
            p = class_to_path.get(cls_name)
            if p:
                path_to_methods.setdefault(p, set()).update(meths)

    for dif_cls, meths in discovered_wrappers.items():
        p = class_to_path.get(dif_cls)
        if p:
            path_to_methods.setdefault(p, set()).update(meths)

    # Direct unobfuscated fallback (older/unobfuscated ROMs)
    for p in direct_candidate_paths:
        path_to_methods.setdefault(p, set()).update(direct_methods)

    # Pass 3: Apply surgical boolean patches + R&D toast suppression
    all_patched = []
    all_toasts = []
    modified_paths = set()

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
                modified_paths.add(path)

    for path in sorted(set(toast_candidate_paths)):
        with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
            orig = fh.read()
        updated, suppressed = suppress_rd_toast(orig, rd_toast_res_set)
        if suppressed:
            rel = os.path.relpath(path, args.smali_root)
            for item in suppressed:
                item["file"] = rel
                all_toasts.append(item)
            if not args.dry_run and updated != orig:
                with open(path, "w", encoding="utf-8", errors="surrogateescape") as fh:
                    fh.write(updated)
                modified_paths.add(path)

    # Deduplicate discovered_keys for clean reporting
    seen_dk = set()
    unique_dk = []
    for item in discovered_keys:
        sig = (item["key"], item["class"], item["method"])
        if sig not in seen_dk:
            seen_dk.add(sig)
            unique_dk.append(item)

    summary = {
        "patcher_version": 3,
        "mode": args.mode,
        "dry_run": args.dry_run,
        "files_scanned": files_scanned,
        "files_modified": len(modified_paths),
        "rd_toast_res_ids": rd_toast_res_ids,
        "toasts_suppressed_count": len(all_toasts),
        "toasts_suppressed": all_toasts,
        "jacoco_resolved": unique_dk,
        "patched_count": len(all_patched),
        "patched": all_patched,
    }

    if args.manifest:
        os.makedirs(os.path.dirname(os.path.abspath(args.manifest)), exist_ok=True)
        with open(args.manifest, "w", encoding="utf-8") as mf:
            json.dump(summary, mf, indent=2, ensure_ascii=False)

    print(
        f"Smali Self-Patcher v3 ({args.mode}{', dry-run' if args.dry_run else ''}): "
        f"scanned={files_scanned}, gates={len(unique_dk)}, "
        f"patched={len(all_patched)} method(s) in {len({p['file'] for p in all_patched})} file(s), "
        f"rd_toasts_suppressed={len(all_toasts)}."
    )
    for dk in unique_dk:
        print(f"  [Gate] {dk['key']} -> {dk['class']}->{dk['method']}")
    for t in all_toasts:
        print(
            f"  [Toast] Suppressed {t['res_id']} ({t['suppressed_call']}) in {t['class']}->{t['method']} ({t['file']})"
        )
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
