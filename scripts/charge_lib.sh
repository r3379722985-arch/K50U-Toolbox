#!/system/bin/sh
# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.4.6

read_num() {
  if [ -r "$1" ]; then
    val=$(cat "$1" 2>/dev/null | tr -dc '0-9-')
    [ -n "$val" ] && echo "$val" || echo "0"
  else
    echo "0"
  fi
}

read_str() {
  [ -r "$1" ] && cat "$1" 2>/dev/null | tr -d '\r\n'
}

is_screen_on() {
  found=0
  for bl in /sys/class/backlight/*/brightness /sys/class/leds/lcd-backlight/brightness; do
    if [ -r "$bl" ]; then
      found=1
      [ "$(read_num "$bl")" -gt 0 ] && { echo 1; return 0; }
    fi
  done
  [ "$found" = "1" ] && { echo 0; return 0; }
  dumpsys display 2>/dev/null | grep -q "mScreenState=ON" && echo 1 || echo 0
}

is_cable_attached() {
  for p in /sys/class/power_supply/usb/present /sys/class/power_supply/wireless/present /sys/class/power_supply/dc/present; do
    [ "$(read_num "$p")" = "1" ] && { echo 1; return 0; }
  done
  for tm in /sys/class/qcom-battery/typec_mode /sys/class/power_supply/usb/typec_mode; do
    if [ -r "$tm" ]; then
      case "$(read_str "$tm")" in
        ""|"Nothing"|"0"|"Nothing attached"|"none"|"NONE") ;;
        *) echo 1; return 0 ;;
      esac
    fi
  done
  for uv in /sys/class/power_supply/usb/voltage_now /sys/class/power_supply/usb/voltage_avg; do
    if [ -r "$uv" ]; then
      v=$(read_num "$uv")
      if [ "$v" -gt 2500000 ]; then
        echo 1; return 0
      fi
    fi
  done
  for rt in /sys/class/qcom-battery/real_type /sys/class/qcom-battery/usb_real_type /sys/class/power_supply/usb/real_type; do
    if [ -r "$rt" ]; then
      case "$(read_str "$rt")" in
        ""|"Unknown"|"0"|"None"|"none") ;;
        *) echo 1; return 0 ;;
      esac
    fi
  done
  for p in /sys/class/power_supply/usb/online /sys/class/power_supply/ac/online /sys/class/power_supply/wireless/online; do
    [ "$(read_num "$p")" = "1" ] && { echo 1; return 0; }
  done
  echo 0
}

list_charge_backends() {
  out=""
  [ -f "/sys/class/qcom-battery/bypass_charging_enable" ] && out="${out} bypass"
  [ -f "/sys/class/qcom-battery/night_charging" ] && out="${out} night_charging"
  [ -f "/sys/class/qcom-battery/input_suspend" ] && out="${out} input_suspend"
  [ -f "/sys/class/power_supply/battery/input_suspend" ] && [ ! -f "/sys/class/qcom-battery/input_suspend" ] && out="${out} bat_suspend"
  [ -f "/sys/class/power_supply/battery/charging_enabled" ] && out="${out} charging_enabled"
  [ -f "/sys/class/power_supply/battery/battery_charging_enabled" ] && out="${out} bat_chg_enabled"
  printf '%s' "$out" | sed 's/^ //'
}

resolve_charge_backend() {
  pref="$1"; purpose="$2"
  case "$pref" in
    bypass) [ -f "/sys/class/qcom-battery/bypass_charging_enable" ] && { echo "bypass"; return; } ;;
    night_charging) [ -f "/sys/class/qcom-battery/night_charging" ] && { echo "night_charging"; return; } ;;
    input_suspend) [ -f "/sys/class/qcom-battery/input_suspend" ] && { echo "input_suspend"; return; } ;;
    bat_suspend) [ -f "/sys/class/power_supply/battery/input_suspend" ] && { echo "bat_suspend"; return; } ;;
    charging_enabled) [ -f "/sys/class/power_supply/battery/charging_enabled" ] && { echo "charging_enabled"; return; } ;;
    bat_chg_enabled) [ -f "/sys/class/power_supply/battery/battery_charging_enabled" ] && { echo "bat_chg_enabled"; return; } ;;
  esac
  if [ "$purpose" = "bypass" ]; then
    [ -f "/sys/class/qcom-battery/bypass_charging_enable" ] && { echo "bypass"; return; }
    [ -f "/sys/class/qcom-battery/input_suspend" ] && { echo "input_suspend"; return; }
    [ -f "/sys/class/qcom-battery/night_charging" ] && { echo "night_charging"; return; }
  fi
  [ -f "/sys/class/qcom-battery/input_suspend" ] && { echo "input_suspend"; return; }
  [ -f "/sys/class/power_supply/battery/input_suspend" ] && { echo "bat_suspend"; return; }
  [ -f "/sys/class/qcom-battery/night_charging" ] && { echo "night_charging"; return; }
  [ -f "/sys/class/power_supply/battery/charging_enabled" ] && { echo "charging_enabled"; return; }
  [ -f "/sys/class/power_supply/battery/battery_charging_enabled" ] && { echo "bat_chg_enabled"; return; }
  echo "none"
}

write_node_idempotent() {
  node="$1"; val="$2"
  [ -f "$node" ] || return 1
  [ "$(read_str "$node")" = "$val" ] && return 0
  [ -w "$node" ] || chmod 0644 "$node" 2>/dev/null
  printf '%s' "$val" > "$node" 2>/dev/null || echo "$val" > "$node" 2>/dev/null
  [ "$(read_str "$node")" = "$val" ] && return 0 || return 1
}

NIGHT_CHG_OWNED="/data/adb/apple_k50u_toolbox/.night_chg_owned"

resume_all_charging() {
  for n in /sys/class/qcom-battery/bypass_charging_enable /sys/class/qcom-battery/input_suspend /sys/class/power_supply/battery/input_suspend; do
    [ -f "$n" ] && write_node_idempotent "$n" "0"
  done
  if [ -f "$NIGHT_CHG_OWNED" ]; then
    [ -f "/sys/class/qcom-battery/night_charging" ] && write_node_idempotent "/sys/class/qcom-battery/night_charging" "0"
    rm -f "$NIGHT_CHG_OWNED" 2>/dev/null
  fi
  for n in /sys/class/power_supply/battery/charging_enabled /sys/class/power_supply/battery/battery_charging_enabled; do
    [ -f "$n" ] && write_node_idempotent "$n" "1"
  done
  return 0
}

pause_charging_with() {
  case "$1" in
    bypass)
      [ -f "/sys/class/qcom-battery/input_suspend" ] && write_node_idempotent "/sys/class/qcom-battery/input_suspend" "0"
      if [ -f "$NIGHT_CHG_OWNED" ]; then
        [ -f "/sys/class/qcom-battery/night_charging" ] && write_node_idempotent "/sys/class/qcom-battery/night_charging" "0"
        rm -f "$NIGHT_CHG_OWNED" 2>/dev/null
      fi
      write_node_idempotent "/sys/class/qcom-battery/bypass_charging_enable" "1" ;;
    night_charging)
      [ -f "/sys/class/qcom-battery/input_suspend" ] && write_node_idempotent "/sys/class/qcom-battery/input_suspend" "0"
      if write_node_idempotent "/sys/class/qcom-battery/night_charging" "1"; then
        mkdir -p "${NIGHT_CHG_OWNED%/*}" 2>/dev/null
        : > "$NIGHT_CHG_OWNED" 2>/dev/null
        return 0
      fi
      return 1 ;;
    input_suspend)
      if [ -f "$NIGHT_CHG_OWNED" ]; then
        [ -f "/sys/class/qcom-battery/night_charging" ] && write_node_idempotent "/sys/class/qcom-battery/night_charging" "0"
        rm -f "$NIGHT_CHG_OWNED" 2>/dev/null
      fi
      write_node_idempotent "/sys/class/qcom-battery/input_suspend" "1" ;;
    bat_suspend) write_node_idempotent "/sys/class/power_supply/battery/input_suspend" "1" ;;
    charging_enabled) write_node_idempotent "/sys/class/power_supply/battery/charging_enabled" "0" ;;
    bat_chg_enabled) write_node_idempotent "/sys/class/power_supply/battery/battery_charging_enabled" "0" ;;
    *) return 1 ;;
  esac
}

is_charge_paused_hw() {
  for n in /sys/class/qcom-battery/bypass_charging_enable /sys/class/qcom-battery/night_charging /sys/class/qcom-battery/input_suspend /sys/class/power_supply/battery/input_suspend; do
    [ -r "$n" ] && [ "$(read_str "$n")" = "1" ] && { echo 1; return; }
  done
  for n in /sys/class/power_supply/battery/charging_enabled /sys/class/power_supply/battery/battery_charging_enabled; do
    [ -r "$n" ] && [ "$(read_str "$n")" = "0" ] && { echo 1; return; }
  done
  echo 0
}

is_charge_paused_owned() {
  for n in /sys/class/qcom-battery/bypass_charging_enable /sys/class/qcom-battery/input_suspend /sys/class/power_supply/battery/input_suspend; do
    [ -r "$n" ] && [ "$(read_str "$n")" = "1" ] && { echo 1; return; }
  done
  if [ -f "$NIGHT_CHG_OWNED" ] && [ -r "/sys/class/qcom-battery/night_charging" ] && [ "$(read_str "/sys/class/qcom-battery/night_charging")" = "1" ]; then
    echo 1; return
  fi
  for n in /sys/class/power_supply/battery/charging_enabled /sys/class/power_supply/battery/battery_charging_enabled; do
    [ -r "$n" ] && [ "$(read_str "$n")" = "0" ] && { echo 1; return; }
  done
  echo 0
}

probe_slow_charge_node() {
  for n in /sys/class/qcom-battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current /sys/class/qcom-battery/input_current_limit /sys/class/power_supply/usb/current_max; do
    [ -f "$n" ] && [ -w "$n" ] && { echo "$n"; return 0; }
  done
  echo ""
}

apply_slow_charge_ma() {
  ma="$1"; node=$(probe_slow_charge_node); [ -n "$node" ] || return 1
  orig="/data/adb/apple_k50u_toolbox/.orig_charge_limit"
  if [ "$ma" -gt 0 ] 2>/dev/null; then
    cur=$(read_num "$node")
    [ ! -f "$orig" ] && [ "$cur" -gt 0 ] && echo "${node}|${cur}" > "$orig"
    [ "$cur" -gt 100000 ] && target=$((ma * 1000)) || target="$ma"
    write_node_idempotent "$node" "$target"
  elif [ -f "$orig" ]; then
    while IFS='|' read -r nd vl; do [ -f "$nd" ] && [ -n "$vl" ] && write_node_idempotent "$nd" "$vl"; done < "$orig"
    rm -f "$orig"
  fi
}

is_module_active() {
  [ -d "/data/adb/modules/$1" ] && [ ! -f "/data/adb/modules/$1/disable" ] && [ ! -f "/data/adb/modules/$1/remove" ]
}

atomic_set_conf_key() {
  cfile="$1"; key="$2"; val="$3"
  [ -f "$cfile" ] || return 1
  tmp="${cfile}.tmp.$$"
  if grep -q "^${key}=" "$cfile" 2>/dev/null; then
    sed "s|^${key}=.*|${key}=${val}|" "$cfile" > "$tmp" 2>/dev/null
  else
    cat "$cfile" > "$tmp" 2>/dev/null; echo "${key}=${val}" >> "$tmp"
  fi
  [ -s "$tmp" ] && mv -f "$tmp" "$cfile" || rm -f "$tmp"
}

CHARGE_TEST_LOCK="/data/adb/apple_k50u_toolbox/.charge_test.lock"

is_charge_test_locked() {
  [ -f "$CHARGE_TEST_LOCK" ] || return 1
  _lpid=$(cat "$CHARGE_TEST_LOCK" 2>/dev/null | tr -dc '0-9')
  if [ -n "$_lpid" ] && kill -0 "$_lpid" 2>/dev/null; then
    return 0
  fi
  rm -f "$CHARGE_TEST_LOCK" 2>/dev/null
  return 1
}
