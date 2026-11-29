#!/bin/sh
# CoreSurface Leica Companion - Jalur A: Automated Stock MiuiCamera Self-Patcher (POSIX sh)
# Extracts (or reads) the user's OWN stock MiuiCamera.apk, decodes ONLY dex -> smali
# (`apktool d -r`, preserving 100% stock resources & Leica assets), applies surgical
# boolean feature-gate patches via scripts/patch_smali_leica.py, rebuilds & signs,
# and builds a guarded CoreSurface-Leica-Companion flashable ZIP.

set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
PROFILE_NAME=""
APK_PATH=""
DECODED_DIR_ARG=""
FROM_DEVICE="0"
PATCH_MODE="full"
VERSION="v1.0.0"
VERSION_CODE="100"
DRY_RUN="0"
KEEP_RD_TOAST="0"

usage() {
  cat >&2 <<EOF
Usage: $0 --profile <profile_id> (--from-device | --apk <MiuiCamera.apk> | --decoded-dir <dir>) [options]

Options:
  --profile <id>       Target profile in profiles/ (e.g., hos3-sdk36-snapdragon)
  --from-device        Pull stock /product/priv-app/MiuiCamera/MiuiCamera.apk via su
  --apk <path>         Path to stock MiuiCamera.apk pulled from your device
  --decoded-dir <dir>  Reuse an already apktool-decoded directory (skips apktool d -r)
  --mode <core|full>   core = Authentic/Vibrant + Shutter Sounds + ThemeCV | full = + Watermarks + Portrait Style + Video Master (default: full)
  --keep-rd-toast      Keep the re-signed priv-app R&D permission toast (suppressed by default)
  --version <vX.Y.Z>   Companion package version (default: v1.0.0)
  --version-code <N>   Numeric versionCode (default: 100)
  --dry-run            Decode & audit matched Leica methods without building a ZIP
EOF
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --profile)       PROFILE_NAME=${2:-}; shift 2 ;;
    --apk)           APK_PATH=${2:-}; shift 2 ;;
    --decoded-dir)   DECODED_DIR_ARG=${2:-}; shift 2 ;;
    --from-device)   FROM_DEVICE="1"; shift ;;
    --mode)          PATCH_MODE=${2:-}; shift 2 ;;
    --keep-rd-toast) KEEP_RD_TOAST="1"; shift ;;
    --version)       VERSION=${2:-}; shift 2 ;;
    --version-code)  VERSION_CODE=${2:-}; shift 2 ;;
    --dry-run)       DRY_RUN="1"; shift ;;
    -h|--help)       usage ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage ;;
  esac
done

[ -n "$PROFILE_NAME" ] || usage
case "$PATCH_MODE" in
  core|full) ;;
  *) printf 'ERROR: Invalid --mode "%s" (expected core|full)\n' "$PATCH_MODE" >&2; exit 1 ;;
esac

for _tool in python3 unzip zip apktool; do
  if ! command -v "$_tool" >/dev/null 2>&1; then
    printf 'ERROR: Required tool missing: %s\n' "$_tool" >&2
    printf 'Tip (Termux): pkg install python zip unzip openjdk-17 && install apktool\n' >&2
    exit 1
  fi
done

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT INT TERM

DECODE_DIR="$WORK_DIR/decoded"

if [ -n "$DECODED_DIR_ARG" ]; then
  if [ ! -d "$DECODED_DIR_ARG" ] || [ ! -f "$DECODED_DIR_ARG/apktool.yml" ]; then
    printf 'ERROR: --decoded-dir must be a valid apktool decoded directory (missing apktool.yml): %s\n' "$DECODED_DIR_ARG" >&2
    exit 1
  fi
  printf -- '- Reusing pre-decoded directory %s (copying into temp workspace to keep source clean)...\n' "$DECODED_DIR_ARG"
  mkdir -p "$DECODE_DIR"
  cp -a "$DECODED_DIR_ARG/." "$DECODE_DIR/"
  if [ -d "$DECODE_DIR/assets/watermarks/leica" ]; then
    printf -- '- Verified: decoded APK contains native assets/watermarks/leica/ bundle.\n'
  fi
else
  if [ "$FROM_DEVICE" = "1" ]; then
    if ! command -v su >/dev/null 2>&1; then
      printf 'ERROR: --from-device requires su (root) in Termux.\n' >&2
      exit 1
    fi
    _dev_apk=$(su -c 'pm path com.android.camera' 2>/dev/null | head -n 1 | sed 's/^package://' | tr -d '\r')
    if [ -z "$_dev_apk" ]; then
      printf 'ERROR: Unable to locate com.android.camera APK on device.\n' >&2
      exit 1
    fi
    APK_PATH="$WORK_DIR/stock_MiuiCamera.apk"
    printf -- '- Pulling stock MiuiCamera from %s...\n' "$_dev_apk"
    su -c "cat '$_dev_apk'" > "$APK_PATH"
  fi

  if [ -z "$APK_PATH" ] || [ ! -r "$APK_PATH" ]; then
    printf 'ERROR: Valid --apk <path>, --from-device, or --decoded-dir <dir> is required.\n' >&2
    exit 1
  fi

  # Honest pre-check: verify whether Leica watermark assets are present in this stock APK
  if unzip -l "$APK_PATH" 2>/dev/null | grep -q 'assets/watermarks/leica/'; then
    printf -- '- Verified: stock APK contains native assets/watermarks/leica/ bundle.\n'
  else
    printf '! Note: assets/watermarks/leica/ not detected in this APK; Leica LUT/filters may still work if vendor LUTs exist.\n'
  fi

  printf -- '- Disassembling dex -> smali (apktool d -r, preserving 100%% stock resources)...\n'
  apktool d -r -f -o "$DECODE_DIR" "$APK_PATH"
fi

MANIFEST_JSON="$WORK_DIR/patch_manifest.json"
if [ "$DRY_RUN" = "1" ]; then
  if [ "$KEEP_RD_TOAST" = "1" ]; then
    python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$DECODE_DIR" --mode "$PATCH_MODE" --keep-rd-toast --dry-run --manifest "$MANIFEST_JSON"
  else
    python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$DECODE_DIR" --mode "$PATCH_MODE" --dry-run --manifest "$MANIFEST_JSON"
  fi
  printf -- '- Dry-run completed cleanly (0 files modified, no ZIP built).\n'
  exit 0
fi

if [ "$KEEP_RD_TOAST" = "1" ]; then
  python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$DECODE_DIR" --mode "$PATCH_MODE" --keep-rd-toast --manifest "$MANIFEST_JSON"
else
  python3 "$REPO_ROOT/scripts/patch_smali_leica.py" "$DECODE_DIR" --mode "$PATCH_MODE" --manifest "$MANIFEST_JSON"
fi

REBUILT_APK="$WORK_DIR/MiuiCamera_rebuilt.apk"
printf -- '- Rebuilding self-patched MiuiCamera.apk...\n'
apktool b -o "$REBUILT_APK" "$DECODE_DIR"

FINAL_APK="$REBUILT_APK"
ALIGNED_APK="$WORK_DIR/MiuiCamera_aligned.apk"

# Sign & 16 KB page-align the rebuilt APK (critical for Android 16 extractNativeLibs="false" .so dlopen)
# - apksigner (v2/v3): align FIRST, then apksigner
# - jarsigner (v1):    jarsigner FIRST, then align (jarsigner rewrites ZIP offsets)
if command -v apksigner >/dev/null 2>&1 && command -v keytool >/dev/null 2>&1; then
  printf -- '- Aligning .so (16 KB, uncompressed) & resources.arsc (4 B, uncompressed)...\n'
  python3 "$REPO_ROOT/scripts/align_apk.py" "$FINAL_APK" "$ALIGNED_APK"
  FINAL_APK="$ALIGNED_APK"

  KS_PATH="$WORK_DIR/debug.keystore"
  keytool -genkeypair -v -keystore "$KS_PATH" -storepass android -keypass android \
    -alias coresurface -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=CoreSurface,O=Mystivara,C=ID" >/dev/null 2>&1
  SIGNED_APK="$WORK_DIR/MiuiCamera_signed.apk"
  apksigner sign --ks "$KS_PATH" --ks-pass pass:android --key-pass pass:android \
    --out "$SIGNED_APK" "$FINAL_APK"
  FINAL_APK="$SIGNED_APK"
elif command -v jarsigner >/dev/null 2>&1 && command -v keytool >/dev/null 2>&1; then
  KS_PATH="$WORK_DIR/debug.keystore"
  keytool -genkeypair -v -keystore "$KS_PATH" -storepass android -keypass android \
    -alias coresurface -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=CoreSurface,O=Mystivara,C=ID" >/dev/null 2>&1
  jarsigner -keystore "$KS_PATH" -storepass android -keypass android "$FINAL_APK" coresurface >/dev/null 2>&1
  printf -- '- Aligning .so (16 KB, uncompressed) & resources.arsc (4 B, uncompressed)...\n'
  python3 "$REPO_ROOT/scripts/align_apk.py" "$FINAL_APK" "$ALIGNED_APK"
  FINAL_APK="$ALIGNED_APK"
else
  printf '! Warning: neither apksigner nor jarsigner found; APK left unsigned (requires CorePatch / signature bypass).\n'
  printf -- '- Aligning .so (16 KB, uncompressed) & resources.arsc (4 B, uncompressed)...\n'
  python3 "$REPO_ROOT/scripts/align_apk.py" "$FINAL_APK" "$ALIGNED_APK"
  FINAL_APK="$ALIGNED_APK"
fi

printf -- '- Packaging guarded CoreSurface Leica Companion ZIP...\n'
sh "$REPO_ROOT/scripts/build_companion.sh" \
  --profile "$PROFILE_NAME" \
  --apk "$FINAL_APK" \
  --version "$VERSION" \
  --version-code "$VERSION_CODE"

printf '\n=== Honest Android 16 / HyperOS 3 Note ===\n'
printf 'Because classes*.dex was self-patched, Android PackageManager requires signature\n'
printf 'verification bypass (e.g., CorePatch / patched services.jar) to load this priv-app.\n'
printf 'CoreSurface v1.4.1 0 KB Crash Watchdog will auto-revert automatically if crashes >= 2x.\n'
