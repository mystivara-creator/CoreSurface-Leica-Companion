#!/system/bin/sh
# CoreSurface Leica Companion - Fail-Closed Pre-Flight Compatibility Installer
# IMPORTANT: KernelSU-Next / Magisk sources customize.sh in its installer shell.
# NEVER enable `set -e` or `set -u` globally here.

_clc_print() {
  if command -v ui_print >/dev/null 2>&1; then
    ui_print "$1"
  else
    printf '%s\n' "$1"
  fi
}

_clc_abort() {
  _clc_print "! ABORT: $1"
  if command -v abort >/dev/null 2>&1; then
    abort "$1"
  else
    exit 1
  fi
}

_clc_getprop() {
  if command -v getprop >/dev/null 2>&1; then
    getprop "$1" 2>/dev/null || true
  fi
}

_clc_detect_isp() {
  _p=$(_clc_getprop "ro.board.platform" | tr '[:upper:]' '[:lower:]')
  _h=$(_clc_getprop "ro.hardware" | tr '[:upper:]' '[:lower:]')
  case "${_p}|${_h}" in
    *qcom*|*msm*|*sdm*|*sm[0-9]*|*kalama*|*pineapple*|*sun*|*crow*|*garnet*|*taro*|*lahaina*|*kona*|*bengal*|*holi*|*parrots*|*volcano*|*cliffs*|*kera*|*canoe*)
      printf 'snapdragon\n' ;;
    *mt[0-9]*|*mediatek*|*dimensity*|*helio*)
      printf 'mediatek\n' ;;
    *xring*|*xr[0-9]*)
      printf 'xring\n' ;;
    *)
      printf 'generic\n' ;;
  esac
}

_clc_hal_rank() {
  case "$1" in
    LEVEL_3) printf '4\n' ;;
    FULL)    printf '3\n' ;;
    LIMITED) printf '2\n' ;;
    LEGACY)  printf '1\n' ;;
    *)       printf '0\n' ;;
  esac
}

_clc_modpath=${MODPATH:-$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)}
_clc_cs_state=${CORESURFACE_STATE_DIR:-/data/adb/coresurface}
_clc_prof="$_clc_modpath/profile.prop"

if [ ! -r "$_clc_prof" ]; then
  _clc_abort "Missing profile.prop inside companion package."
fi

PROFILE_ID=""
PROFILE_LABEL=""
TARGET_HOS_MAJOR="0"
TARGET_SDK_MIN="0"
TARGET_SDK_MAX="99"
TARGET_ISP=""
TARGET_HAL_MIN="FULL"

while IFS='=' read -r _k _v || [ -n "$_k" ]; do
  _k=$(printf '%s' "$_k" | tr -d '\r')
  _v=$(printf '%s' "$_v" | tr -d '\r')
  case "$_k" in
    ''|'#'*) continue ;;
    PROFILE_ID)       PROFILE_ID="$_v" ;;
    PROFILE_LABEL)    PROFILE_LABEL="$_v" ;;
    TARGET_HOS_MAJOR) TARGET_HOS_MAJOR="$_v" ;;
    TARGET_SDK_MIN)   TARGET_SDK_MIN="$_v" ;;
    TARGET_SDK_MAX)   TARGET_SDK_MAX="$_v" ;;
    TARGET_ISP)       TARGET_ISP="$_v" ;;
    TARGET_HAL_MIN)   TARGET_HAL_MIN="$_v" ;;
  esac
done < "$_clc_prof"

_clc_print "================================================"
_clc_print "  CoreSurface Leica Companion (${PROFILE_ID})"
_clc_print "  Target: ${PROFILE_LABEL}"
_clc_print "================================================"

# 1. HyperOS Major Version Gate
_hos_ver=$(_clc_getprop "ro.mi.os.version.name")
if [ -z "$_hos_ver" ]; then
  _clc_abort "Non-HyperOS ROM detected. CoreSurface Leica Companion requires HyperOS."
fi
_hos_major=$(printf '%s\n' "$_hos_ver" | sed -n 's/^[^0-9]*\([0-9][0-9]*\).*/\1/p')
if [ -z "$_hos_major" ]; then
  _hos_major=$(_clc_getprop "ro.mi.os.version.code")
fi
if [ -n "$TARGET_HOS_MAJOR" ] && [ "$TARGET_HOS_MAJOR" != "0" ] && [ "$_hos_major" != "$TARGET_HOS_MAJOR" ]; then
  _clc_abort "HyperOS mismatch: device is HyperOS ${_hos_major:-unknown} (${_hos_ver}), but this companion targets HyperOS ${TARGET_HOS_MAJOR}."
fi

# 2. Android SDK Gate
_sdk=$(_clc_getprop "ro.build.version.sdk")
case "$_sdk" in
  ''|*[!0-9]*) _clc_abort "Unable to read valid Android SDK version." ;;
esac
if [ "$_sdk" -lt "$TARGET_SDK_MIN" ] || [ "$_sdk" -gt "$TARGET_SDK_MAX" ]; then
  _clc_abort "Android SDK mismatch: device is SDK ${_sdk}, but this companion requires SDK ${TARGET_SDK_MIN}-${TARGET_SDK_MAX}."
fi

# 3. SoC ISP Gate (never flash Snapdragon MiuiCamera on MediaTek or vice versa)
_isp=$(_clc_detect_isp)
if [ -n "$TARGET_ISP" ] && [ "$_isp" != "$TARGET_ISP" ]; then
  _clc_abort "SoC ISP mismatch: device uses '${_isp}', but this companion targets '${TARGET_ISP}'. Refusing install to prevent camera crashes."
fi

# 4. CoreSurface Camera Capability Profile Gate (Native Leica & HAL Level check)
_cam_caps="$_clc_cs_state/camera_caps.prop"
_cam_hal="UNKNOWN"
_cam_leica="none"
_cam_lenses="0"
if [ -r "$_cam_caps" ]; then
  while IFS='=' read -r _ck _cv || [ -n "$_ck" ]; do
    _ck=$(printf '%s' "$_ck" | tr -d '\r')
    _cv=$(printf '%s' "$_cv" | tr -d '\r')
    case "$_ck" in
      CAM_HAL_LEVEL)    _cam_hal="$_cv" ;;
      CAM_LEICA_SOURCE) _cam_leica="$_cv" ;;
      CAM_LENS_COUNT)   _cam_lenses="$_cv" ;;
    esac
  done < "$_cam_caps"
else
  _clc_print "! Note: CoreSurface v1.4.0+ state not found at ${_clc_cs_state}. Install CoreSurface v1.4.0+ for 0 KB Crash Watchdog protection."
fi

if [ "$_cam_leica" = "native" ] && [ ! -d "/data/adb/modules/coresurface_leica_companion" ]; then
  _clc_abort "Factory Native Leica camera detected on this device. Companion Pack is unnecessary and blocked to preserve stock Leica."
fi

if [ "$_cam_hal" != "UNKNOWN" ] && [ -n "$TARGET_HAL_MIN" ]; then
  _dev_rank=$(_clc_hal_rank "$_cam_hal")
  _req_rank=$(_clc_hal_rank "$TARGET_HAL_MIN")
  if [ "$_dev_rank" -lt "$_req_rank" ]; then
    _clc_abort "Camera2 HAL level '${_cam_hal}' is below required '${TARGET_HAL_MIN}'. Use CoreSurface Camera Pro Engine safely instead."
  fi
fi

_clc_print "- Pre-Flight PASS: HyperOS ${_hos_major} | SDK ${_sdk} | ISP=${_isp} | HAL=${_cam_hal} | Sensors=${_cam_lenses}"

# 5. Clear stale MiuiCamera package/ART caches cleanly (skip in host sandbox tests)
if [ "${CLC_SKIP_CACHE_CLEAN:-0}" != "1" ]; then
  rm -rf \
    /data/system/package_cache/*/MiuiCamera* \
    /data/dalvik-cache/arm64/*MiuiCamera* \
    /data/dalvik-cache/arm/*MiuiCamera* \
    2>/dev/null || true
fi

# 6. Permissions & SELinux labels
chmod 0755 "$_clc_modpath/post-fs-data.sh" "$_clc_modpath/service.sh" "$_clc_modpath/uninstall.sh" 2>/dev/null || true
if [ -d "$_clc_modpath/system" ]; then
  find "$_clc_modpath/system" -type d -exec chmod 0755 {} + 2>/dev/null || true
  find "$_clc_modpath/system" -type f -exec chmod 0644 {} + 2>/dev/null || true
  if command -v chcon >/dev/null 2>&1; then
    chcon -R u:object_r:system_file:s0 "$_clc_modpath/system" 2>/dev/null || true
  fi
fi

_clc_print "- Installed CoreSurface Leica Companion cleanly. Protected by CoreSurface 0 KB Crash Watchdog."
_clc_print "- Reboot once to activate."
