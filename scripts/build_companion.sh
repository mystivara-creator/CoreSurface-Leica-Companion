#!/bin/sh
# CoreSurface Leica Companion - Clean-Room BYO-APK Companion Pack Builder (POSIX sh)
# Packages a user-supplied stock Xiaomi flagship Leica MiuiCamera.apk + optional 3D LUTs
# and native libraries into a guarded, fail-closed flashable module ZIP matched to a
# specific HyperOS / Android SDK / SoC ISP profile.

set -eu

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
PROFILES_DIR="$REPO_ROOT/profiles"
TEMPLATE_DIR="$REPO_ROOT/module-template"
DIST_DIR="$REPO_ROOT/dist"

PROFILE_NAME=""
APK_PATH=""
LUT_DIR=""
LIBS_DIR=""
VERSION="v1.0.0"
VERSION_CODE="100"
SMOKE_TEST="0"

usage() {
  cat >&2 <<EOF
Usage: $0 --profile <profile_id> (--apk <MiuiCamera.apk> | --smoke-test) [options]

Options:
  --profile <id>       Target profile in profiles/ (e.g., hos3-sdk36-snapdragon)
  --apk <path>         Legitimately extracted flagship Leica MiuiCamera.apk
  --lut-dir <dir>      Optional directory of Leica 3D LUT assets (.bin/.png/.cube)
  --libs-dir <dir>     Optional directory of arm64 native .so libraries
  --version <vX.Y.Z>   Companion package version (default: v1.0.0)
  --version-code <N>   Numeric versionCode (default: 100)
  --smoke-test         Build a placeholder smoke-test ZIP (for CI verification only)
  --list-profiles      List all supported HyperOS/SDK/ISP profiles
EOF
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --profile)      PROFILE_NAME=${2:-}; shift 2 ;;
    --apk)          APK_PATH=${2:-}; shift 2 ;;
    --lut-dir)      LUT_DIR=${2:-}; shift 2 ;;
    --libs-dir)     LIBS_DIR=${2:-}; shift 2 ;;
    --version)      VERSION=${2:-}; shift 2 ;;
    --version-code) VERSION_CODE=${2:-}; shift 2 ;;
    --smoke-test)   SMOKE_TEST="1"; shift ;;
    --list-profiles)
      for _pf in "$PROFILES_DIR"/*.prop; do
        [ -r "$_pf" ] || continue
        _pid=$(awk -F '=' '$1 == "PROFILE_ID" { print $2; exit }' "$_pf")
        _plbl=$(awk -F '=' '$1 == "PROFILE_LABEL" { print $2; exit }' "$_pf")
        printf '%-26s %s\n' "$_pid" "$_plbl"
      done
      exit 0
      ;;
    -h|--help) usage ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage ;;
  esac
done

[ -n "$PROFILE_NAME" ] || usage
PROFILE_FILE="$PROFILES_DIR/${PROFILE_NAME}.prop"
if [ ! -r "$PROFILE_FILE" ]; then
  printf 'ERROR: Profile not found: %s\n' "$PROFILE_FILE" >&2
  exit 1
fi

if [ "$SMOKE_TEST" != "1" ]; then
  if [ -z "$APK_PATH" ] || [ ! -r "$APK_PATH" ]; then
    printf 'ERROR: Valid --apk <path/to/MiuiCamera.apk> is required (or use --smoke-test for CI).\n' >&2
    exit 1
  fi
  _magic=$(dd if="$APK_PATH" bs=2 count=1 2>/dev/null | tr -d '\0' || true)
  if [ "$_magic" != "PK" ]; then
    printf 'ERROR: File does not appear to be a valid APK/ZIP archive: %s\n' "$APK_PATH" >&2
    exit 1
  fi
fi

PROFILE_ID=$(awk -F '=' '$1 == "PROFILE_ID" { print $2; exit }' "$PROFILE_FILE" | tr -d '\r')
PROFILE_LABEL=$(awk -F '=' '$1 == "PROFILE_LABEL" { print $2; exit }' "$PROFILE_FILE" | tr -d '\r')
TARGET_CAM_DEST=$(awk -F '=' '$1 == "TARGET_CAM_DEST" { print $2; exit }' "$PROFILE_FILE" | tr -d '\r')
TARGET_LUT_DEST=$(awk -F '=' '$1 == "TARGET_LUT_DEST" { print $2; exit }' "$PROFILE_FILE" | tr -d '\r')

STAGE_DIR=$(mktemp -d)
trap 'rm -rf "$STAGE_DIR"' EXIT INT TERM

cp -R "$TEMPLATE_DIR/META-INF" "$STAGE_DIR/"
cp "$TEMPLATE_DIR/customize.sh" "$TEMPLATE_DIR/post-fs-data.sh" "$TEMPLATE_DIR/service.sh" "$TEMPLATE_DIR/uninstall.sh" "$STAGE_DIR/"
cp "$PROFILE_FILE" "$STAGE_DIR/profile.prop"
cp "$REPO_ROOT/LICENSE" "$STAGE_DIR/"

sed \
  -e "s|@PROFILE_ID@|${PROFILE_ID}|g" \
  -e "s|@PROFILE_LABEL@|${PROFILE_LABEL}|g" \
  -e "s|@VERSION@|${VERSION}|g" \
  -e "s|@VERSION_CODE@|${VERSION_CODE}|g" \
  "$TEMPLATE_DIR/module.prop.in" > "$STAGE_DIR/module.prop"

mkdir -p "$STAGE_DIR/$TARGET_CAM_DEST"
if [ "$SMOKE_TEST" = "1" ]; then
  printf 'SMOKE_TEST_PLACEHOLDER_NOT_FOR_FLASH\n' > "$STAGE_DIR/$TARGET_CAM_DEST/MiuiCamera.apk"
else
  cp "$APK_PATH" "$STAGE_DIR/$TARGET_CAM_DEST/MiuiCamera.apk"
fi

if [ -n "$LIBS_DIR" ] && [ -d "$LIBS_DIR" ]; then
  mkdir -p "$STAGE_DIR/$TARGET_CAM_DEST/lib/arm64"
  cp "$LIBS_DIR"/*.so "$STAGE_DIR/$TARGET_CAM_DEST/lib/arm64/" 2>/dev/null || true
fi

if [ -n "$LUT_DIR" ] && [ -d "$LUT_DIR" ]; then
  mkdir -p "$STAGE_DIR/$TARGET_LUT_DEST"
  cp -R "$LUT_DIR"/* "$STAGE_DIR/$TARGET_LUT_DEST/" 2>/dev/null || true
fi

chmod 0755 \
  "$STAGE_DIR/META-INF/com/google/android/update-binary" \
  "$STAGE_DIR/customize.sh" \
  "$STAGE_DIR/post-fs-data.sh" \
  "$STAGE_DIR/service.sh" \
  "$STAGE_DIR/uninstall.sh"

mkdir -p "$DIST_DIR"
_suffix=""
[ "$SMOKE_TEST" = "1" ] && _suffix="-smoke"
ZIP_NAME="CoreSurface-Leica-Companion-${PROFILE_ID}-${VERSION}${_suffix}.zip"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
SHA_PATH="${ZIP_PATH}.sha256"
rm -f "$ZIP_PATH" "$SHA_PATH"

(
  cd "$STAGE_DIR"
  zip -r -9 -q "$ZIP_PATH" .
)
(
  cd "$DIST_DIR"
  sha256sum "$ZIP_NAME" > "$SHA_PATH"
)

printf 'Built companion package: %s\n' "$ZIP_PATH"
cat "$SHA_PATH"
