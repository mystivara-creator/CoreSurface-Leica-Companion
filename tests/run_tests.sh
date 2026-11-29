#!/bin/sh
# CoreSurface Leica Companion - Host Unit Test Suite (Pure POSIX sh)
# Verifies fail-closed Pre-Flight Compatibility Gates, Dynamic Lens Guard,
# CoreSurface Bridge kill-switch integration, and clean-room ZIP builder.

set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP_BASE=$(mktemp -d)
trap 'rm -rf "$TMP_BASE"' EXIT INT TERM

PASS_COUNT=0
FAIL_COUNT=0

pass() {
  printf '  [PASS] %s\n' "$1"
  PASS_COUNT=$((PASS_COUNT + 1))
}

fail() {
  printf '  [FAIL] %s\n' "$1" >&2
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

assert_eq() {
  if [ "$1" = "$2" ]; then
    pass "$3"
  else
    fail "$3 (expected='$2', actual='$1')"
  fi
}

assert_file_contains() {
  if [ -r "$1" ] && grep -F -q -- "$2" "$1"; then
    pass "$3"
  else
    fail "$3 (missing '$2' in $1)"
  fi
}

assert_file_not_contains() {
  if [ ! -r "$1" ] || ! grep -F -q -- "$2" "$1"; then
    pass "$3"
  else
    fail "$3 (unexpected '$2' in $1)"
  fi
}

setup_sb() {
  SB="$TMP_BASE/$1"
  SB_BIN="$SB/bin"
  SB_MOD="$SB/mod"
  SB_CS="$SB/cs_state"
  SB_CLC="$SB/clc_state"
  SB_PROPS_LOG="$SB/resetprop.calls"
  mkdir -p "$SB_BIN" "$SB_MOD" "$SB_CS" "$SB_CLC"
  : > "$SB_PROPS_LOG"

  cp "$REPO_ROOT/module-template/customize.sh" \
     "$REPO_ROOT/module-template/post-fs-data.sh" \
     "$REPO_ROOT/module-template/service.sh" \
     "$REPO_ROOT/module-template/uninstall.sh" "$SB_MOD/"
  cp "$REPO_ROOT/profiles/$2.prop" "$SB_MOD/profile.prop"

  cat > "$SB_BIN/resetprop" <<EOF
#!/bin/sh
if [ "\${1:-}" != "-n" ]; then
  printf 'NON_PERSIST_VIOLATION:%s\n' "\$*" >> "$SB_PROPS_LOG"
  exit 99
fi
printf '%s=%s\n' "\$2" "\$3" >> "$SB_PROPS_LOG"
exit 0
EOF
  chmod +x "$SB_BIN/resetprop"
}

write_mock_getprop() {
  _hos=$1; _sdk=$2; _plat=$3; _hw=$4
  cat > "$SB_BIN/getprop" <<EOF
#!/bin/sh
case "\${1:-}" in
  ro.mi.os.version.name) printf '%s\n' "$_hos" ;;
  ro.build.version.sdk)  printf '%s\n' "$_sdk" ;;
  ro.board.platform)     printf '%s\n' "$_plat" ;;
  ro.hardware)           printf '%s\n' "$_hw" ;;
  sys.boot_completed)    printf '1\n' ;;
esac
EOF
  chmod +x "$SB_BIN/getprop"
}

printf '=== Test 1: Pre-Flight Compatibility Gate (Matching HOS3 SDK36 Snapdragon FULL) ===\n'
setup_sb "t1_match" "hos3-sdk36-snapdragon"
write_mock_getprop "OS3.0" "36" "garnet" "qcom"
cat > "$SB_CS/camera_caps.prop" <<'EOF'
CAM_HAL_LEVEL=FULL
CAM_LEICA_SOURCE=none
CAM_LENS_COUNT=3
CAM_ISP=snapdragon
EOF
if PATH="$SB_BIN:$PATH" MODPATH="$SB_MOD" CORESURFACE_STATE_DIR="$SB_CS" CLC_SKIP_CACHE_CLEAN=1 sh "$SB_MOD/customize.sh" > "$SB/install.log" 2>&1; then
  pass "Matching HOS3 SDK36 Snapdragon FULL device passes Pre-Flight Gate"
else
  fail "Matching HOS3 SDK36 Snapdragon FULL device should pass Pre-Flight Gate"
fi
assert_file_contains "$SB/install.log" "Pre-Flight PASS: HyperOS 3 | SDK 36 | ISP=snapdragon | HAL=FULL" "Installer prints exact Pre-Flight summary"

printf '=== Test 2: Fail-Closed Abort on Wrong SoC ISP (MediaTek on Snapdragon Pack) ===\n'
setup_sb "t2_wrong_isp" "hos3-sdk36-snapdragon"
write_mock_getprop "OS3.0" "36" "mt6878" "mt6878"
if PATH="$SB_BIN:$PATH" MODPATH="$SB_MOD" CORESURFACE_STATE_DIR="$SB_CS" CLC_SKIP_CACHE_CLEAN=1 sh "$SB_MOD/customize.sh" > "$SB/install.log" 2>&1; then
  fail "MediaTek device MUST NOT install Snapdragon Leica Companion"
else
  pass "MediaTek device cleanly aborted on Snapdragon companion pack"
fi
assert_file_contains "$SB/install.log" "SoC ISP mismatch" "Abort reports clear SoC ISP mismatch reason"

printf '=== Test 3: Fail-Closed Abort on Wrong Android SDK & HyperOS Major ===\n'
setup_sb "t3_wrong_sdk" "hos3-sdk36-snapdragon"
write_mock_getprop "OS3.0" "35" "garnet" "qcom"
if PATH="$SB_BIN:$PATH" MODPATH="$SB_MOD" CORESURFACE_STATE_DIR="$SB_CS" CLC_SKIP_CACHE_CLEAN=1 sh "$SB_MOD/customize.sh" > "$SB/install.log" 2>&1; then
  fail "SDK 35 device MUST NOT install SDK 36 companion"
else
  pass "SDK 35 device cleanly aborted on SDK 36 companion"
fi
assert_file_contains "$SB/install.log" "Android SDK mismatch" "Abort reports clear Android SDK mismatch"

printf '=== Test 4: Fail-Closed Abort on LIMITED HAL & Native Leica Passthrough ===\n'
setup_sb "t4a_limited_hal" "hos3-sdk36-snapdragon"
write_mock_getprop "OS3.0" "36" "garnet" "qcom"
printf 'CAM_HAL_LEVEL=LIMITED\nCAM_LEICA_SOURCE=none\n' > "$SB_CS/camera_caps.prop"
if PATH="$SB_BIN:$PATH" MODPATH="$SB_MOD" CORESURFACE_STATE_DIR="$SB_CS" CLC_SKIP_CACHE_CLEAN=1 sh "$SB_MOD/customize.sh" > "$SB/install.log" 2>&1; then
  fail "LIMITED HAL device MUST abort companion install"
else
  pass "LIMITED HAL device safely rejected by Pre-Flight Gate"
fi
assert_file_contains "$SB/install.log" "below required 'FULL'" "Abort explains HAL level requirement honestly"

setup_sb "t4b_native_leica" "hos3-sdk36-snapdragon"
write_mock_getprop "OS3.0" "36" "sun" "qcom"
printf 'CAM_HAL_LEVEL=LEVEL_3\nCAM_LEICA_SOURCE=native\n' > "$SB_CS/camera_caps.prop"
if PATH="$SB_BIN:$PATH" MODPATH="$SB_MOD" CORESURFACE_STATE_DIR="$SB_CS" CLC_SKIP_CACHE_CLEAN=1 sh "$SB_MOD/customize.sh" > "$SB/install.log" 2>&1; then
  fail "Native Leica flagship MUST abort companion install to preserve factory Leica"
else
  pass "Native Leica flagship safely preserved (never overwritten)"
fi
assert_file_contains "$SB/install.log" "Factory Native Leica" "Abort explains Native Leica passthrough protection"

printf '=== Test 5: Dynamic Lens Guard & CoreSurface Kill-Switch (post-fs-data.sh) ===\n'
setup_sb "t5a_lens_guard" "hos3-sdk36-snapdragon"
printf 'FEAT_LEICA_BRIDGE=1\n' > "$SB_CS/config.prop"
printf 'CAM_HAL_LEVEL=FULL\nCAM_LEICA_SOURCE=companion\nCAM_LENS_COUNT=2\nCAM_ISP=snapdragon\n' > "$SB_CS/camera_caps.prop"
PATH="$SB_BIN:$PATH" CORESURFACE_STATE_DIR="$SB_CS" CLC_STATE_DIR="$SB_CLC" sh "$SB_MOD/post-fs-data.sh"
assert_file_contains "$SB_PROPS_LOG" "ro.miui.camera.leica=1" "Companion sets non-persistent ro.miui.camera.leica=1"
assert_file_contains "$SB_PROPS_LOG" "persist.vendor.camera.aux.disable_periscope=true" "Dynamic Lens Guard disables periscope on 2-lens device"
assert_file_not_contains "$SB_PROPS_LOG" "ro.product.mod_device=" "Companion NEVER spoofs global ro.product.mod_device"
assert_file_not_contains "$SB_PROPS_LOG" "NON_PERSIST_VIOLATION" "Every prop strictly uses resetprop -n"
assert_file_contains "$SB_CLC/guard.state" "LENS_GUARD=limited_aux_2_sensors" "Guard state records 2-sensor Dynamic Lens Guard"

setup_sb "t5b_kill_switch" "hos3-sdk36-snapdragon"
printf 'FEAT_LEICA_BRIDGE=0\n' > "$SB_CS/config.prop"
printf 'CAM_HAL_LEVEL=FULL\nCAM_LEICA_SOURCE=companion\nCAM_LENS_COUNT=3\n' > "$SB_CS/camera_caps.prop"
PATH="$SB_BIN:$PATH" CORESURFACE_STATE_DIR="$SB_CS" CLC_STATE_DIR="$SB_CLC" sh "$SB_MOD/post-fs-data.sh"
assert_eq "$(wc -l < "$SB_PROPS_LOG" | tr -d ' ')" "0" "CoreSurface FEAT_LEICA_BRIDGE=0 pauses companion with 0 props applied"
assert_file_contains "$SB_CLC/guard.state" "GUARD_STATUS=paused_by_coresurface_bridge" "Guard state records CoreSurface bridge pause"

printf '=== Test 6: Clean-Room Companion Builder (Smoke Build & Flash-Readiness) ===\n'
sh "$REPO_ROOT/scripts/build_companion.sh" --profile hos3-sdk36-snapdragon --smoke-test --version v1.0.0 >/dev/null
_zip="$REPO_ROOT/dist/CoreSurface-Leica-Companion-hos3-sdk36-snapdragon-v1.0.0-smoke.zip"
_list=$(unzip -Z1 "$_zip")
printf '%s\n' "$_list" > "$TMP_BASE/zip_list.txt"
assert_file_contains "$TMP_BASE/zip_list.txt" "module.prop" "Built companion ZIP contains module.prop"
assert_file_contains "$TMP_BASE/zip_list.txt" "profile.prop" "Built companion ZIP contains profile.prop"
assert_file_contains "$TMP_BASE/zip_list.txt" "customize.sh" "Built companion ZIP contains fail-closed customize.sh"
assert_file_contains "$TMP_BASE/zip_list.txt" "post-fs-data.sh" "Built companion ZIP contains Dynamic Lens Guard post-fs-data.sh"
assert_file_contains "$TMP_BASE/zip_list.txt" "system/product/priv-app/MiuiCamera/MiuiCamera.apk" "Built companion ZIP stages MiuiCamera.apk at target path"
rm -f "$_zip" "${_zip}.sha256"

printf '=== Test 7: Surgical Smali Self-Patcher (Core/Full Modes, Dry-Run & Safety Guards) ===\n'
SM_ROOT="$TMP_BASE/smali_test"
mkdir -p "$SM_ROOT/smali/com/mi/config" "$SM_ROOT/smali_classes2/com/android/camera"
cat > "$SM_ROOT/smali/com/mi/config/DataItemFeature.smali" <<'EOF'
.class public Lcom/mi/config/DataItemFeature;
.super Ljava/lang/Object;

.method public isSupportCvType()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method

.method public supportCvType()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method

.method public isSupportThemeCV()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method

.method public isSupportCvLens()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method

.method public isSupportCvType(I)Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method

.method public abstract isSupportLeicaWatermark()Z
.end method
EOF
cat > "$SM_ROOT/smali_classes2/com/android/camera/IFeature.smali" <<'EOF'
.class public interface abstract Lcom/android/camera/IFeature;
.super Ljava/lang/Object;

.method public isSupportCvType()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
EOF

# 7a: Dry-run reports 4 matches in full mode without modifying files
python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$SM_ROOT" --mode full --dry-run --manifest "$TMP_BASE/dry.json" >/dev/null
assert_file_contains "$TMP_BASE/dry.json" '"patched_count": 4' "Dry-run detects all 4 safe zero-arg Leica methods (skips interface, abstract & parameterized)"
assert_file_contains "$SM_ROOT/smali/com/mi/config/DataItemFeature.smali" "const/4 v0, 0x0" "Dry-run leaves smali untouched"

# 7b: Core mode patches only core 3 methods (leaves isSupportCvLens untouched)
cp "$SM_ROOT/smali/com/mi/config/DataItemFeature.smali" "$TMP_BASE/DataItemFeature.bak"
python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$SM_ROOT" --mode core --manifest "$TMP_BASE/core.json" >/dev/null
assert_file_contains "$TMP_BASE/core.json" '"patched_count": 3' "Core mode patches 3 core Leica methods (excludes CvLens)"

# 7c: Full mode patches all 4 methods while preserving interface, abstract, and (I)Z untouched
cp "$TMP_BASE/DataItemFeature.bak" "$SM_ROOT/smali/com/mi/config/DataItemFeature.smali"
python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$SM_ROOT" --mode full --manifest "$TMP_BASE/full.json" >/dev/null
assert_file_contains "$TMP_BASE/full.json" '"patched_count": 4' "Full mode patches all 4 zero-arg Leica methods"
assert_file_contains "$SM_ROOT/smali/com/mi/config/DataItemFeature.smali" "const/4 v0, 0x1" "Patched methods return const/4 v0, 0x1"
assert_file_contains "$SM_ROOT/smali/com/mi/config/DataItemFeature.smali" ".method public abstract isSupportLeicaWatermark()Z" "Abstract methods remain strictly untouched"
assert_file_contains "$SM_ROOT/smali_classes2/com/android/camera/IFeature.smali" "const/4 v0, 0x0" "Interface smali files remain strictly untouched"

# 7d: Fail-closed exit 1 when zero target methods exist
EMPTY_SM="$TMP_BASE/empty_smali"
mkdir -p "$EMPTY_SM/smali"
printf '.class public LFoo;\n.super Ljava/lang/Object;\n' > "$EMPTY_SM/smali/Foo.smali"
if python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$EMPTY_SM" --mode full >/dev/null 2>&1; then
  fail "Smali patcher MUST fail-closed (exit 1) when 0 target methods match"
else
  pass "Smali patcher fails closed (exit 1) when 0 target methods match"
fi

printf '=== Test 8: Dynamic @JacocoIgnore Resolver on R8/Unicode-Obfuscated HyperOS 3 MiuiCamera ===\n'
OBF_ROOT="$TMP_BASE/obf_smali"
mkdir -p "$OBF_ROOT/smali/com/android/camera/data/data" "$OBF_ROOT/smali/dev"
cat > "$OBF_ROOT/smali/com/android/camera/data/data/h.smali" <<'EOF'
.class public Lcom/android/camera/data/data/h;
.super Ljava/lang/Object;

.method public static o()I
    .locals 2
    .annotation build Lcom/android/camera/jacoco/JacocoIgnore;
        ignore = false
        key = "isSupportCvType"
        type = 0x0
    .end annotation

    sget-object v0, LG7/b$b;->a:LG7/b;
    iget-object v0, v0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {v0}, Ldev/ObfCommon;->Q3()Z
    move-result v0
    return v0
.end method

.method public static t()Z
    .locals 2
    .annotation build Lcom/android/camera/jacoco/JacocoIgnore;
        ignore = false
        key = "isSupportThemeCV"
        type = 0x0
    .end annotation

    sget-object v0, LG7/b$b;->a:LG7/b;
    iget-object v0, v0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {v0}, Ldev/ObfCommon;->Z9()Z
    move-result v0
    return v0
.end method
EOF
cat > "$OBF_ROOT/smali/dev/ObfCommon.smali" <<'EOF'
.class public Ldev/ObfCommon;
.super Ljava/lang/Object;

.method public Q3()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method

.method public Z9()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
EOF
cat > "$OBF_ROOT/smali/dev/ObfKunzite.smali" <<'EOF'
.class public Ldev/ObfKunzite;
.super Ldev/ObfCommon;

.method public Q3()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
EOF

python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$OBF_ROOT" --mode core --manifest "$TMP_BASE/obf.json" >/dev/null
assert_file_contains "$TMP_BASE/obf.json" '"key": "isSupportCvType"' "Dynamic resolver discovers isSupportCvType @JacocoIgnore gate"
assert_file_contains "$TMP_BASE/obf.json" '"key": "isSupportThemeCV"' "Dynamic resolver discovers isSupportThemeCV @JacocoIgnore gate"
assert_file_contains "$TMP_BASE/obf.json" '"patched_count": 3' "Patches base ObfCommon (Q3, Z9) AND subclass ObfKunzite (Q3) = 3 methods"
assert_file_contains "$OBF_ROOT/smali/dev/ObfKunzite.smali" "const/4 v0, 0x1" "Device subclass ObfKunzite->Q3()Z patched to return true"
assert_file_contains "$OBF_ROOT/smali/dev/ObfCommon.smali" "const/4 v0, 0x1" "Base class ObfCommon->Q3()Z and Z9()Z patched to return true"

printf '=== Test 9: Pure-Python Android 16 (16 KB) APK Aligner (extractNativeLibs=false) ===\n'
python3 - "$TMP_BASE/unaligned.apk" "$TMP_BASE/aligned.apk" "$REPO_ROOT/scripts/align_apk.py" <<'PYEOF'
import struct, subprocess, sys, zipfile
src, dst, script = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(src, "w", compression=zipfile.ZIP_DEFLATED) as z:
    z.writestr("AndroidManifest.xml", b"manifest-bytes-123")
    z.writestr("resources.arsc", b"ARSC" + b"\x00" * 120)
    z.writestr("lib/arm64-v8a/libmievent.so", b"\x7fELF" + b"\x01" * 2048)
    z.writestr("classes.dex", b"dex\n039\x00" + b"\x02" * 512)

subprocess.run([sys.executable, script, src, dst], check=True)

with zipfile.ZipFile(dst, "r") as z, open(dst, "rb") as raw:
    for name, expected_align in [("lib/arm64-v8a/libmievent.so", 16384), ("resources.arsc", 4)]:
        info = z.getinfo(name)
        assert info.compress_type == zipfile.ZIP_STORED, f"{name} must be ZIP_STORED"
        raw.seek(info.header_offset)
        hdr = raw.read(30)
        fn_len, ex_len = struct.unpack("<HH", hdr[26:30])
        data_offset = info.header_offset + 30 + fn_len + ex_len
        assert data_offset % expected_align == 0, f"{name} offset {data_offset} not {expected_align}-aligned"
PYEOF
pass "APK aligner stores lib/arm64-v8a/libmievent.so uncompressed & 16384-byte aligned and resources.arsc 4-byte aligned"

printf '=== Test 10: Patcher v3 (Dynamic resources.arsc R&D Toast Suppressor + Full Semantic Leica Suite) ===\n'
V3_ROOT="$TMP_BASE/v3_smali"
mkdir -p \
  "$V3_ROOT/smali/com/android/camera" \
  "$V3_ROOT/smali/com/android/camera/data/data" \
  "$V3_ROOT/smali_classes2/D5" \
  "$V3_ROOT/smali_classes2/com/android/camera/features/mode/aiwatermark" \
  "$V3_ROOT/smali_classes2/com/android/camera/fragment/watermark/wmSettingV2/preference" \
  "$V3_ROOT/smali_classes4/G7" \
  "$V3_ROOT/smali_classes4/dev"

# Build a real binary resources.arsc containing "权限受限，请联系研发" at 0x7f140af8
python3 - "$V3_ROOT/resources.arsc" <<'PYEOF'
import struct, sys

def make_utf8_entry(text: str) -> bytes:
    b = text.encode("utf-8")
    return bytes([len(text), len(b)]) + b + b"\x00"

strings = ["placeholder", "\u6743\u9650\u53d7\u9650\uff0c\u8bf7\u8054\u7cfb\u7814\u53d1"]
raw_pool = bytearray()
offsets = []
for s in strings:
    offsets.append(len(raw_pool))
    raw_pool.extend(make_utf8_entry(s))
while len(raw_pool) % 4 != 0:
    raw_pool.append(0)

# RES_STRING_POOL_TYPE (0x0001)
sp_hdr_sz = 28
sp_strings_start = sp_hdr_sz + len(strings) * 4
sp_sz = sp_strings_start + len(raw_pool)
sp_chunk = (
    struct.pack("<HHI", 0x0001, sp_hdr_sz, sp_sz)
    + struct.pack("<IIIII", len(strings), 0, 1 << 8, sp_strings_start, 0)
    + struct.pack(f"<{len(offsets)}I", *offsets)
    + bytes(raw_pool)
)

# RES_TABLE_TYPE_TYPE (0x0201) with FLAG_SPARSE (0x1) placing entry 0x0af8 -> string idx 1
# Package 0x7f, Type 0x14, Entry 0x0af8 => 0x7f140af8
type_hdr_sz = 84  # standard ResTable_type header size
entries_start = type_hdr_sz + 4  # 1 sparse entry (uint16 idx, uint16 off/4)
entry_bytes = struct.pack("<HHII", 8, 0, 0, 0)  # ResTable_entry (8B) + placeholder
# Actually ResTable_entry (8B: size=8, flags=0, key=0) + Res_value (8B: size=8, res0=0, dataType=3, data=1)
entry_bytes = struct.pack("<HHI", 8, 0, 0) + struct.pack("<HBBI", 8, 0, 3, 1)
type_sz = entries_start + len(entry_bytes)
type_chunk = (
    struct.pack("<HHI", 0x0201, type_hdr_sz, type_sz)
    + struct.pack("<BBHII", 0x14, 0x01, 0, 1, entries_start)
    + b"\x00" * (type_hdr_sz - 20)
    + struct.pack("<HH", 0x0AF8, 0)
    + entry_bytes
)

# RES_TABLE_PACKAGE_TYPE (0x0200)
pkg_hdr_sz = 288
pkg_sz = pkg_hdr_sz + len(type_chunk)
pkg_chunk = (
    struct.pack("<HHI", 0x0200, pkg_hdr_sz, pkg_sz)
    + struct.pack("<I", 0x7F)
    + b"\x00" * (pkg_hdr_sz - 12)
    + type_chunk
)

# RES_TABLE_TYPE (0x0002)
tbl_hdr_sz = 12
tbl_sz = tbl_hdr_sz + len(sp_chunk) + len(pkg_chunk)
arsc = struct.pack("<HHII", 0x0002, tbl_hdr_sz, tbl_sz, 1) + sp_chunk + pkg_chunk
with open(sys.argv[1], "wb") as fh:
    fh.write(arsc)
PYEOF

cat > "$V3_ROOT/smali/com/android/camera/ActivityBase\$c.smali" <<'EOF'
.class public final Lcom/android/camera/ActivityBase$c;
.super Landroid/os/Handler;

.method public final handleMessage(Landroid/os/Message;)V
    .locals 2
    :pswitch_1
    const p1, 0x7f140af8

    invoke-static {p0, p1, v0}, LA/g4;->c(Landroid/content/Context;IZ)V

    goto/16 :goto_1
    :goto_1
    return-void
.end method
EOF

cat > "$V3_ROOT/smali/com/android/camera/data/data/h.smali" <<'EOF'
.class public Lcom/android/camera/data/data/h;
.super Ljava/lang/Object;

.method public static o()Z
    .locals 1
    .annotation build Lcom/android/camera/jacoco/JacocoIgnore;
        ignore = false
        key = "isSupportCvType"
        type = 0x0
    .end annotation
    sget-object v0, LG7/b$b;->a:LG7/b;
    iget-object v0, v0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {v0}, Ldev/ObfCommon;->Q3()Z
    move-result v0
    return v0
.end method

.method public static themeCheck()Z
    .locals 1
    .annotation build Lcom/android/camera/jacoco/JacocoIgnore;
        ignore = false
        key = "!isSupportThemeCV"
        type = 0x0
    .end annotation
    sget-object v0, LG7/b$b;->a:LG7/b;
    invoke-virtual {v0}, LG7/b;->D0()Z
    move-result v0
    return v0
.end method

.method public static portraitSlide()Z
    .locals 1
    .annotation build Lcom/android/camera/jacoco/JacocoIgnore;
        ignore = false
        key = "isPortraitStyleSlideNeeded"
        type = 0x0
    .end annotation
    sget-object v0, LG7/b$b;->a:LG7/b;
    iget-object v0, v0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {v0}, Ldev/ObfCommon;->a3()Z
    move-result v0
    return v0
.end method
EOF

cat > "$V3_ROOT/smali_classes4/G7/b.smali" <<'EOF'
.class public final LG7/b;
.super Ljava/lang/Object;
.field public final e:Ldev/ObfCommon;

.method public final D0()Z
    .locals 1
    iget-object v0, p0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {v0}, Ldev/ObfCommon;->V4()Z
    move-result v0
    return v0
.end method

.method public final s1()Z
    .locals 1
    iget-object p0, p0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {p0}, Ldev/ObfCommon;->v2()Z
    move-result p0
    if-eqz p0, :cond_0
    const-string v0, "NoMadrid"
    invoke-virtual {v0, v0}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result p0
    if-nez p0, :cond_0
    const/4 p0, 0x1
    return p0
    :cond_0
    const/4 p0, 0x0
    return p0
.end method

.method public static H()Z
    .locals 2
    sget-object v0, Lt6/b;->s:Ljava/lang/String;
    const-string v1, "LCC"
    invoke-virtual {v0, v1}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result v0
    return v0
.end method

.method public final u1()Z
    .locals 0
    iget-object p0, p0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {p0}, Ldev/ObfCommon;->K7()Z
    move-result p0
    return p0
.end method

.method public final j1()Z
    .locals 0
    iget-object p0, p0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {p0}, Ldev/ObfCommon;->X6()Z
    move-result p0
    return p0
.end method
EOF

cat > "$V3_ROOT/smali_classes4/dev/ObfCommon.smali" <<'EOF'
.class public Ldev/ObfCommon;
.super Ljava/lang/Object;

.method public Q3()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public V4()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public v2()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public a3()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public K7()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public X6()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public h6()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public n()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
EOF

cat > "$V3_ROOT/smali_classes4/dev/ObfKunzite.smali" <<'EOF'
.class public Ldev/ObfKunzite;
.super Ldev/ObfCommon;

.method public Q3()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
.method public X6()Z
    .locals 1
    const/4 v0, 0x0
    return v0
.end method
EOF

cat > "$V3_ROOT/smali_classes2/D5/c.smali" <<'EOF'
.class public final LD5/c;
.super Ljava/lang/Object;
.method public static c()V
    .locals 2
    const-string v0, "ExternalWatermarkProcess"
    sget-object v1, LG7/b$b;->a:LG7/b;
    invoke-virtual {v1}, LG7/b;->u1()Z
    return-void
.end method
EOF

cat > "$V3_ROOT/smali_classes2/com/android/camera/features/mode/aiwatermark/AIWaterModuleEntry.smali" <<'EOF'
.class public Lcom/android/camera/features/mode/aiwatermark/AIWaterModuleEntry;
.super Ljava/lang/Object;
.method public support()Z
    .locals 1
    sget-object v0, LG7/b$b;->a:LG7/b;
    invoke-virtual {v0}, LG7/b;->j1()Z
    move-result v0
    return v0
.end method
EOF

cat > "$V3_ROOT/smali_classes2/com/android/camera/fragment/watermark/wmSettingV2/preference/WmReminderPreference.smali" <<'EOF'
.class public Lcom/android/camera/fragment/watermark/wmSettingV2/preference/WmReminderPreference;
.super Ljava/lang/Object;
.method public check()Z
    .locals 1
    sget-object v0, LG7/b$b;->a:LG7/b;
    iget-object v0, v0, LG7/b;->e:Ldev/ObfCommon;
    invoke-virtual {v0}, Ldev/ObfCommon;->h6()Z
    invoke-virtual {v0}, Ldev/ObfCommon;->n()Z
    move-result v0
    return v0
.end method
EOF

# 10a: Dry-run with --keep-rd-toast leaves toast count 0
python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$V3_ROOT" --mode core --keep-rd-toast --dry-run --manifest "$TMP_BASE/v3_keep.json" >/dev/null
assert_file_contains "$TMP_BASE/v3_keep.json" '"toasts_suppressed_count": 0' "--keep-rd-toast preserves R&D toast untouched"
assert_file_contains "$TMP_BASE/v3_keep.json" '"key": "isSupportLeicaMaster(NoMadrid)"' "Core mode discovers NoMadrid master Leica gate"
assert_file_not_contains "$TMP_BASE/v3_keep.json" '"method": "H()Z"' "Regression guard: LCC theme gate H()Z is NEVER patched in core mode"

# 10b: Full mode patches all 10 safe methods + suppresses 0x7f140af8 R&D toast cleanly while skipping unsafe LCC & ExternalWatermarkProcess
python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$V3_ROOT" --mode full --manifest "$TMP_BASE/v3_full.json" >/dev/null
assert_file_contains "$TMP_BASE/v3_full.json" '"0x7f140af8"' "Pure-Python resources.arsc parser resolves 0x7f140af8 R&D toast ID"
assert_file_contains "$TMP_BASE/v3_full.json" '"toasts_suppressed_count": 1' "Full mode suppresses R&D permission toast call"
assert_file_contains "$V3_ROOT/smali/com/android/camera/ActivityBase\$c.smali" "    nop" "Toast invoke-static replaced cleanly with nop"
assert_file_not_contains "$V3_ROOT/smali/com/android/camera/ActivityBase\$c.smali" "LA/g4;->c" "Original R&D toast call removed from ActivityBase\$c"
assert_file_contains "$TMP_BASE/v3_full.json" '"key": "!isSupportThemeCV (via LG7/b;->D0()Z)"' "1-hop wrapper unwrapping resolves !isSupportThemeCV -> V4()Z"
assert_file_contains "$TMP_BASE/v3_full.json" '"key": "isSupportLeicaMaster(NoMadrid->Common)"' "NoMadrid anchor resolves Common->v2()Z"
assert_file_not_contains "$TMP_BASE/v3_full.json" '"method": "H()Z"' "Regression guard: LCC gate H()Z is NEVER patched (prevents ComponentThemeCompat NPE)"
assert_file_not_contains "$TMP_BASE/v3_full.json" '"method": "K7()Z"' "Regression guard: ExternalWatermarkProcess K7()Z is NEVER patched (prevents corrupted JPEG save)"
assert_file_contains "$V3_ROOT/smali_classes4/G7/b.smali" 'const-string v1, "LCC"' "LG7/b;->H()Z body remains strictly untouched"
assert_file_contains "$TMP_BASE/v3_full.json" '"key": "isSupportAIWatermark"' "AIWaterModuleEntry anchor resolves Common->X6()Z"
assert_file_contains "$TMP_BASE/v3_full.json" '"key": "isSupportWmSettingV2"' "WmReminderPreference anchor resolves Common->h6()Z & n()Z"
assert_file_contains "$TMP_BASE/v3_full.json" '"key": "isPortraitStyleSlideNeeded"' "Dynamic @JacocoIgnore resolves isPortraitStyleSlideNeeded -> a3()Z"
assert_file_contains "$TMP_BASE/v3_full.json" '"patched_count": 10' "Full mode patches 7 safe Common + 2 Kunzite subclass + 1 NoMadrid wrapper = 10"

printf '\nResults: %s passed, %s failed\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
