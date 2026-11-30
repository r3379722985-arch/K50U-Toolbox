#!/system/bin/sh
# P3-1: 先终止运行中的控充守护进程，防止删完配置目录后继续空转写节点
_dp=""
[ -f "/data/adb/apple_k50u_toolbox/daemon.pid" ] && _dp=$(cat "/data/adb/apple_k50u_toolbox/daemon.pid" 2>/dev/null | tr -dc '0-9')
if [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null && tr '\0' ' ' < "/proc/$_dp/cmdline" 2>/dev/null | grep -qE "apple_k50u_toolbox/service\.sh|k50u_chgd"; then
  kill "$_dp" 2>/dev/null
  sleep 1
  kill -0 "$_dp" 2>/dev/null && kill -9 "$_dp" 2>/dev/null
fi
for _pdir in /proc/[0-9]*; do
  _pid="${_pdir##*/}"
  [ "$_pid" = "$$" ] && continue
  if tr '\0' ' ' < "$_pdir/cmdline" 2>/dev/null | grep -qE "apple_k50u_toolbox/service\.sh|k50u_chgd"; then
    kill "$_pid" 2>/dev/null
    sleep 1
    kill -0 "$_pid" 2>/dev/null && kill -9 "$_pid" 2>/dev/null
  fi
done
for n in /sys/class/qcom-battery/bypass_charging_enable /sys/class/qcom-battery/input_suspend /sys/class/power_supply/battery/input_suspend; do
  [ -f "$n" ] && { chmod 644 "$n" 2>/dev/null; echo 0 > "$n" 2>/dev/null; }
done
if [ -f "/data/adb/apple_k50u_toolbox/.night_chg_owned" ] && [ -f "/sys/class/qcom-battery/night_charging" ]; then
  chmod 644 /sys/class/qcom-battery/night_charging 2>/dev/null
  echo 0 > /sys/class/qcom-battery/night_charging 2>/dev/null
fi
for n in   /sys/class/power_supply/battery/charging_enabled   /sys/class/power_supply/battery/battery_charging_enabled; do
  [ -f "$n" ] && { chmod 644 "$n" 2>/dev/null; echo 1 > "$n" 2>/dev/null; }
done
ORIG_MA="/data/adb/apple_k50u_toolbox/.orig_charge_limit"
if [ -f "$ORIG_MA" ]; then
  while IFS='|' read -r nd vl _ou; do
    [ -f "$nd" ] && [ -n "$vl" ] && echo "$vl" > "$nd" 2>/dev/null
  done < "$ORIG_MA"
fi
LIST="/data/adb/apple_k50u_toolbox/disabled_pkgs.list"
if [ -f "$LIST" ]; then
  while IFS= read -r pkg || [ -n "$pkg" ]; do
    pkg=$(printf '%s' "$pkg" | tr -d '\r')
    [ -n "$pkg" ] && pm enable "$pkg" </dev/null >/dev/null 2>&1
  done < "$LIST"
fi
GMS_DOZE=0; DOZE_MODE=keep
[ -f "/data/adb/apple_k50u_toolbox/config.conf" ] && . "/data/adb/apple_k50u_toolbox/config.conf"
if [ ! -d "/data/adb/modules/Frosty" ] || [ -f "/data/adb/modules/Frosty/disable" ]; then
  [ "$GMS_DOZE" = "1" ] && dumpsys deviceidle whitelist +com.google.android.gms </dev/null >/dev/null 2>&1
  [ "$DOZE_MODE" != "keep" ] && settings delete global device_idle_constants </dev/null >/dev/null 2>&1
fi
VIB_BK="/data/adb/apple_k50u_toolbox/vibrate_backup.conf"
if [ -f "$VIB_BK" ]; then
  while IFS='=' read -r _vk _vv || [ -n "$_vk" ]; do
    _vk=$(printf '%s' "$_vk" | tr -cd 'a-zA-Z0-9_')
    [ -z "$_vk" ] && continue
    _vv=$(printf '%s' "$_vv" | tr -d '\r\n')
    if [ -z "$_vv" ] || [ "$_vv" = "null" ]; then
      settings delete system "$_vk" </dev/null 2>/dev/null
    else
      settings put system "$_vk" "$_vv" </dev/null 2>/dev/null
    fi
  done < "$VIB_BK"
fi
rm -rf /data/adb/apple_k50u_toolbox
