#!/system/bin/sh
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
  while IFS='|' read -r nd vl; do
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
if [ ! -d "/data/adb/modules/Frosty" ] || [ -f "/data/adb/modules/Frosty/disable" ]; then
  dumpsys deviceidle whitelist +com.google.android.gms </dev/null >/dev/null 2>&1
  settings delete global device_idle_constants </dev/null >/dev/null 2>&1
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
