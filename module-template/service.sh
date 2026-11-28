#!/system/bin/sh
# CoreSurface Leica Companion - Late Boot Sync with CoreSurface 0 KB Crash Watchdog

_t=0
_max=${CLC_BOOT_TIMEOUT:-120}
_poll=${CLC_POLL_INTERVAL:-2}
while [ "$(getprop sys.boot_completed 2>/dev/null || true)" != "1" ]; do
  [ "$_t" -ge "$_max" ] && break
  sleep "$_poll"
  _t=$((_t + _poll))
done

_cs_ctl=${CORESURFACE_WEBUI_CTL:-/data/adb/modules/coresurface/lib/webui_ctl.sh}
if [ -r "$_cs_ctl" ]; then
  sh "$_cs_ctl" camera-health >/dev/null 2>&1 || true
fi

exit 0
