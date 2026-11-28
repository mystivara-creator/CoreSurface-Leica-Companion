#!/system/bin/sh
# CoreSurface Leica Companion - Early Boot Dynamic Lens & Bridge Guard
# Pure POSIX sh. Strictly non-persistent `resetprop -n` only.
# Zero global `ro.product.mod_device` spoofing, zero `/vendor/etc/camera/*` writes.

CS_STATE_DIR=${CORESURFACE_STATE_DIR:-/data/adb/coresurface}
CS_CONFIG_FILE="$CS_STATE_DIR/config.prop"
CS_CAM_CAPS_FILE="$CS_STATE_DIR/camera_caps.prop"
CLC_STATE_DIR=${CLC_STATE_DIR:-/data/adb/coresurface_leica_companion}

mkdir -p "$CLC_STATE_DIR" 2>/dev/null || true

# Respect CoreSurface Leica Bridge kill-switch (e.g., if user disabled or Crash Watchdog auto-reverted)
if [ -r "$CS_CONFIG_FILE" ]; then
  _bridge_cfg=$(awk -F '=' '$1 == "FEAT_LEICA_BRIDGE" { print $2; exit }' "$CS_CONFIG_FILE" 2>/dev/null | tr -d '\r')
  if [ "$_bridge_cfg" = "0" ]; then
    printf 'GUARD_STATUS=paused_by_coresurface_bridge\n' > "$CLC_STATE_DIR/guard.state" 2>/dev/null || true
    exit 0
  fi
fi

# Find resetprop binary
_rp_bin=""
_rp_mode=""
if command -v resetprop >/dev/null 2>&1; then
  _rp_bin=$(command -v resetprop)
  _rp_mode="direct"
elif [ -x /data/adb/ksu/bin/resetprop ]; then
  _rp_bin="/data/adb/ksu/bin/resetprop"
  _rp_mode="direct"
elif [ -x /data/adb/ap/bin/resetprop ]; then
  _rp_bin="/data/adb/ap/bin/resetprop"
  _rp_mode="direct"
elif [ -x /data/adb/magisk/magisk ]; then
  _rp_bin="/data/adb/magisk/magisk"
  _rp_mode="magisk"
fi

_clc_setprop() {
  [ -n "$_rp_bin" ] || return 0
  if [ "$_rp_mode" = "magisk" ]; then
    "$_rp_bin" resetprop -n "$1" "$2" 2>/dev/null || true
  else
    "$_rp_bin" -n "$1" "$2" 2>/dev/null || true
  fi
}

# Read CoreSurface Hardware-Verified Camera Capabilities
_cam_lenses="0"
_cam_hal="UNKNOWN"
_cam_isp="generic"
_cam_leica_src="none"
if [ -r "$CS_CAM_CAPS_FILE" ]; then
  while IFS='=' read -r _k _v || [ -n "$_k" ]; do
    _k=$(printf '%s' "$_k" | tr -d '\r')
    _v=$(printf '%s' "$_v" | tr -d '\r')
    case "$_k" in
      CAM_LENS_COUNT)   _cam_lenses="$_v" ;;
      CAM_HAL_LEVEL)    _cam_hal="$_v" ;;
      CAM_ISP)          _cam_isp="$_v" ;;
      CAM_LEICA_SOURCE) _cam_leica_src="$_v" ;;
    esac
  done < "$CS_CAM_CAPS_FILE"
fi

# Never override factory Native Leica devices
if [ "$_cam_leica_src" = "native" ]; then
  printf 'GUARD_STATUS=skipped_native_leica\n' > "$CLC_STATE_DIR/guard.state" 2>/dev/null || true
  exit 0
fi

# Apply strictly scoped, non-persistent Leica Companion flags (NEVER touches ro.product.mod_device)
_clc_setprop "ro.miui.camera.leica" "1"

# Dynamic Lens Guard: prevent 4-lens Ultra Leica APKs from crashing on 2-lens / 3-lens Redmi/POCO devices
_lens_guard="full_array"
case "$_cam_lenses" in
  ''|*[!0-9]*) _cam_lenses="0" ;;
esac
if [ "$_cam_lenses" -gt 0 ] && [ "$_cam_lenses" -lt 4 ]; then
  _clc_setprop "persist.vendor.camera.aux.disable_periscope" "true"
  _lens_guard="limited_aux_${_cam_lenses}_sensors"
fi

{
  printf 'GUARD_STATUS=active\n'
  printf 'LENS_GUARD=%s\n' "$_lens_guard"
  printf 'ISP=%s\n' "$_cam_isp"
  printf 'HAL=%s\n' "$_cam_hal"
} > "$CLC_STATE_DIR/guard.state" 2>/dev/null || true

exit 0
