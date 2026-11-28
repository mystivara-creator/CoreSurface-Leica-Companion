#!/system/bin/sh
# CoreSurface Leica Companion - Clean Uninstall Script
# Clears MiuiCamera ART/oat/package cache so Stock Camera restores cleanly on next boot.

rm -rf \
  /data/system/package_cache/*/MiuiCamera* \
  /data/dalvik-cache/arm64/*MiuiCamera* \
  /data/dalvik-cache/arm/*MiuiCamera* \
  /data/adb/coresurface_leica_companion \
  2>/dev/null || true

exit 0
