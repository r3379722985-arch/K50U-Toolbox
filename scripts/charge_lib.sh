#!/system/bin/sh
# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.7.3

read_num() {
  _rn=""
  [ -r "$1" ] && read -r _rn _ < "$1" 2>/dev/null
  case "$_rn" in
    ""|-|*[!0-9-]*|?*-*) echo "0" ;;
    -0*)
      _rn="${_rn#-}"
      while [ "${_rn#0}" != "$_rn" ] && [ -n "${_rn#0}" ]; do _rn="${_rn#0}"; done
      [ "$_rn" = "0" ] && echo "0" || echo "-$_rn" ;;
    0?*)
      while [ "${_rn#0}" != "$_rn" ] && [ -n "${_rn#0}" ]; do _rn="${_rn#0}"; done
      echo "$_rn" ;;
    *) echo "$_rn" ;;
  esac
}

_CR=$(printf '\r')

# v3.7.3：C 守护是 zig 交叉编译的静态 musl 二进制，Android 上不存在 /etc/localtime，
# musl 的 localtime() 会静默退化成 UTC → 「睡眠充电窗口」在本地白天（07:00–14:30 CST）
# 被误判命中，把充电电流压到 1A。这里用系统 date 的 %z 推成 POSIX TZ 串（如 UTC-8:00）
# 导出，让 C 守护与 Shell 回退都按本地时区判断时间窗。
k50u_export_tz() {
  [ -n "${TZ:-}" ] && return 0
  _z=$(date +%z 2>/dev/null)
  case "$_z" in
    [+-][0-9][0-9][0-9][0-9]) ;;
    *) unset _z; return 0 ;;
  esac
  _sg=$(printf '%s' "$_z" | cut -c1)
  _hh=$(printf '%s' "$_z" | cut -c2-3); _hh=${_hh#0}
  _mm=$(printf '%s' "$_z" | cut -c4-5); _mm=${_mm#0}
  [ -z "$_hh" ] && _hh=0
  [ -z "$_mm" ] && _mm=0
  _min=$(( _hh * 60 + _mm ))
  [ "$_sg" = "-" ] && _min=$(( 0 - _min ))
  _off=$(( 0 - _min ))          # POSIX 偏移 = UTC - 本地
  _osg="+"
  if [ "$_off" -lt 0 ]; then _osg="-"; _off=$(( 0 - _off )); fi
  _oh=$(( _off / 60 )); _om=$(( _off % 60 ))
  if [ "$_om" -eq 0 ]; then TZ="UTC${_osg}${_oh}"; else TZ="UTC${_osg}${_oh}:$(printf '%02d' "$_om")"; fi
  export TZ
  unset _z _sg _hh _mm _min _off _osg _oh _om
  return 0
}

read_str() {
  _rs=""
  [ -r "$1" ] && IFS= read -r _rs < "$1" 2>/dev/null
  case "$_rs" in *${_CR}) _rs="${_rs%${_CR}}" ;; esac
  printf '%s' "$_rs"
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
  dumpsys display </dev/null 2>/dev/null | grep -q "mScreenState=ON" && echo 1 || echo 0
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

is_sysfs_node_writable() {
  _wn="$1"
  [ -f "$_wn" ] && [ -r "$_wn" ] || return 1
  # P2-2: 使用 ls -lLd 解引用后检验拥有者写权限位，拒绝 0444 只读属性被 Root CAP_DAC_OVERRIDE 误判
  case "$(ls -lLd "$_wn" 2>/dev/null)" in
    -?w*) ;;
    *) return 1 ;;
  esac
  # 再以当前原值做无损 try-write 回读验证，确保内核确实实现了 .store 回调
  _wcur=$(read_str "$_wn")
  [ -n "$_wcur" ] || return 1
  printf '%s' "$_wcur" > "$_wn" 2>/dev/null || return 1
  [ "$(read_str "$_wn")" = "$_wcur" ]
}

probe_slow_charge_node() {
  _scache="/data/adb/apple_k50u_toolbox/.slow_node_cache"
  _sbid=$(read_str /proc/sys/kernel/random/boot_id)
  if [ -n "$_sbid" ] && [ -f "$_scache" ]; then
    IFS='|' read -r _cbid _cnode < "$_scache" 2>/dev/null
    if [ "$_cbid" = "$_sbid" ]; then
      if [ "$_cnode" = "NONE" ]; then echo ""; return 0; fi
      if [ -f "$_cnode" ]; then echo "$_cnode"; return 0; fi
    fi
  fi
  _found=""
  for n in /sys/class/qcom-battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current_max /sys/class/power_supply/battery/constant_charge_current /sys/class/qcom-battery/input_current_limit /sys/class/power_supply/usb/current_max; do
    if is_sysfs_node_writable "$n"; then _found="$n"; break; fi
  done
  if [ -n "$_sbid" ]; then
    mkdir -p "${_scache%/*}" 2>/dev/null
    printf '%s|%s\n' "$_sbid" "${_found:-NONE}" > "${_scache}.tmp.$$" 2>/dev/null && mv -f "${_scache}.tmp.$$" "$_scache" 2>/dev/null || rm -f "${_scache}.tmp.$$" 2>/dev/null
  fi
  [ -n "$_found" ] && record_slow_boot_max "$_found" "$(read_num "$_found")"
  echo "$_found"
}

SLOW_MAX_FILE="/data/adb/apple_k50u_toolbox/.slow_node_max"

record_slow_boot_max() {
  _rm_nd="$1"; _rm_v="$2"
  [ -n "$_rm_nd" ] && [ "${_rm_v:-0}" -gt 0 ] 2>/dev/null || return 0
  _rm_bid=$(read_str /proc/sys/kernel/random/boot_id)
  [ -n "$_rm_bid" ] || return 0
  _rm_u="uA"
  [ "$_rm_v" -le 20000 ] && _rm_u="mA"
  if [ -r "$SLOW_MAX_FILE" ]; then
    IFS='|' read -r _mb _mn _mv _mu < "$SLOW_MAX_FILE" 2>/dev/null
    case "$_mv" in ''|*[!0-9]*) _mv=0 ;; esac
    if [ "$_mb" = "$_rm_bid" ] && [ "$_mn" = "$_rm_nd" ] && [ "$_mv" -ge "$_rm_v" ]; then
      return 0
    fi
  fi
  [ -d "${SLOW_MAX_FILE%/*}" ] || mkdir -p "${SLOW_MAX_FILE%/*}" 2>/dev/null
  printf '%s|%s|%s|%s\n' "$_rm_bid" "$_rm_nd" "$_rm_v" "$_rm_u" > "${SLOW_MAX_FILE}.tmp.$$" 2>/dev/null && mv -f "${SLOW_MAX_FILE}.tmp.$$" "$SLOW_MAX_FILE" 2>/dev/null || rm -f "${SLOW_MAX_FILE}.tmp.$$" 2>/dev/null
}

read_slow_boot_max() {
  _qm_nd="$1"
  _bm_val=0; _bm_unit=""
  [ -r "$SLOW_MAX_FILE" ] || return 0
  _qm_bid=$(read_str /proc/sys/kernel/random/boot_id)
  [ -n "$_qm_bid" ] || return 0
  IFS='|' read -r _mb _mn _mv _mu < "$SLOW_MAX_FILE" 2>/dev/null
  case "$_mv" in ''|*[!0-9]*) _mv=0 ;; esac
  if [ "$_mb" = "$_qm_bid" ] && [ "$_mn" = "$_qm_nd" ] && [ "$_mv" -gt 0 ]; then
    _bm_val="$_mv"; _bm_unit="$_mu"
  fi
}

apply_slow_charge_ma() {
  ma="$1"
  orig="/data/adb/apple_k50u_toolbox/.orig_charge_limit"
  if [ "$ma" -gt 0 ] 2>/dev/null; then
    node=$(probe_slow_charge_node); [ -n "$node" ] || return 1
    cur=$(read_num "$node")
    record_slow_boot_max "$node" "$cur"
    read_slow_boot_max "$node"
    _saved_u=""
    _ref_v="$cur"
    [ "$_bm_val" -gt "$_ref_v" ] 2>/dev/null && _ref_v="$_bm_val"
    if [ -f "$orig" ]; then
      IFS='|' read -r _on _ov _ou < "$orig" 2>/dev/null
      case "$_ov" in ''|*[!0-9]*) _ov=0 ;; esac
      [ "$_ov" -gt "$_ref_v" ] 2>/dev/null && _ref_v="$_ov"
      _saved_u="$_ou"
    fi
    # P2-3 + P44c: 优先使用已存单位或开机最高观测基线单位，再按节点原值量级判定 uA/mA
    if [ "$_saved_u" = "mA" ]; then
      unit="mA"
    elif [ "$_saved_u" = "uA" ]; then
      unit="uA"
    elif [ "$_bm_unit" = "mA" ] || [ "$_bm_unit" = "uA" ]; then
      unit="$_bm_unit"
    elif [ "$_ref_v" -gt 100000 ]; then
      unit="uA"
    elif [ "$_ref_v" -gt 0 ] && [ "$_ref_v" -le 20000 ]; then
      unit="mA"
    else
      unit="uA"
    fi
    [ "$unit" = "uA" ] && target=$((ma * 1000)) || target="$ma"
    _created_orig=0
    if [ ! -f "$orig" ]; then
      # P42a/P43a: 若系统原厂(如 mi_thermald)当前已限得比目标更严，绝不反向抬高，也不误存临时低压值为出厂基线
      if [ "$cur" -gt 0 ] && [ "$target" -ge "$cur" ]; then
        return 2
      fi
      # P44c: 存还原基线时取 max(cur, boot_max)，防止原厂临时降流污染关闭限流后的满速还原值
      _save_base="$cur"
      [ "$_bm_val" -gt "$_save_base" ] 2>/dev/null && _save_base="$_bm_val"
      mkdir -p "${orig%/*}" 2>/dev/null
      printf '%s|%s|%s\n' "$node" "$_save_base" "$unit" > "$orig" 2>/dev/null && _created_orig=1
    else
      if [ "${_ov:-0}" -gt 0 ] && [ "$target" -gt "$_ov" ]; then
        target="$_ov"
      fi
    fi
    if write_node_idempotent "$node" "$target"; then
      return 0
    else
      [ "$_created_orig" = "1" ] && rm -f "$orig" 2>/dev/null
      return 1
    fi
  elif [ -f "$orig" ]; then
    _rfail=0
    while IFS='|' read -r nd vl _ou; do
      if [ -f "$nd" ] && [ -n "$vl" ]; then
        write_node_idempotent "$nd" "$vl" || _rfail=1
      fi
    done < "$orig"
    [ "$_rfail" -eq 0 ] && rm -f "$orig" 2>/dev/null
    return "$_rfail"
  else
    return 0
  fi
}

is_module_active() {
  [ -d "/data/adb/modules/$1" ] && [ ! -f "/data/adb/modules/$1/disable" ] && [ ! -f "/data/adb/modules/$1/remove" ]
}

CONF_LOCK_DIR="/data/adb/apple_k50u_toolbox/.conf.lock"

acquire_conf_lock() {
  _ci=0
  [ -d "${CONF_LOCK_DIR%/*}" ] || mkdir -p "${CONF_LOCK_DIR%/*}" 2>/dev/null
  while ! mkdir "$CONF_LOCK_DIR" 2>/dev/null; do
    _ci=$((_ci + 1))
    if [ "$_ci" -ge 5 ]; then
      _lp=""
      [ -r "$CONF_LOCK_DIR/pid" ] && read -r _lp _ < "$CONF_LOCK_DIR/pid" 2>/dev/null
      case "$_lp" in ''|*[!0-9]*) _lp="" ;; esac
      if [ -z "$_lp" ] || ! kill -0 "$_lp" 2>/dev/null; then
        rm -rf "$CONF_LOCK_DIR" 2>/dev/null
        continue
      fi
    fi
    [ "$_ci" -ge 20 ] && return 1
    sleep 0.1 2>/dev/null || { [ "$_ci" -ge 3 ] && return 1; sleep 1; }
  done
  printf '%s\n' "$$" > "$CONF_LOCK_DIR/pid" 2>/dev/null
  return 0
}

release_conf_lock() {
  _lp=""
  [ -r "$CONF_LOCK_DIR/pid" ] && read -r _lp _ < "$CONF_LOCK_DIR/pid" 2>/dev/null
  if [ -z "$_lp" ] || [ "$_lp" = "$$" ]; then
    rm -rf "$CONF_LOCK_DIR" 2>/dev/null
  fi
}

atomic_set_conf_key() {
  cfile="$1"; key="$2"; val="$3"
  [ -f "$cfile" ] || return 1
  _got_lk=0; acquire_conf_lock && _got_lk=1
  tmp="${cfile}.tmp.$$"
  if grep -q "^${key}=" "$cfile" 2>/dev/null; then
    sed "s|^${key}=.*|${key}=${val}|" "$cfile" > "$tmp" 2>/dev/null
  else
    cat "$cfile" > "$tmp" 2>/dev/null; echo "${key}=${val}" >> "$tmp"
  fi
  [ -s "$tmp" ] && mv -f "$tmp" "$cfile" || rm -f "$tmp"
  [ "$_got_lk" = "1" ] && release_conf_lock
}

CHARGE_TEST_LOCK="/data/adb/apple_k50u_toolbox/.charge_test.lock"

is_charge_test_locked() {
  [ -f "$CHARGE_TEST_LOCK" ] || return 1
  _lpid=$(read_num "$CHARGE_TEST_LOCK")
  if [ "$_lpid" -gt 0 ] && kill -0 "$_lpid" 2>/dev/null && tr '\0' ' ' < "/proc/$_lpid/cmdline" 2>/dev/null | grep -q "toolbox.sh"; then
    return 0
  fi
  rm -f "$CHARGE_TEST_LOCK" 2>/dev/null
  return 1
}

is_in_sleep_window() {
  _sw="${1:-off}"
  case "$_sw" in
    2300_0630) _sh=23; _sm=0; _eh=6; _em=30 ;;
    2230_0700) _sh=22; _sm=30; _eh=7; _em=0 ;;
    0000_0600) _sh=0; _sm=0; _eh=6; _em=0 ;;
    *) echo 0; return 0 ;;
  esac
  _now=$(date +%H%M 2>/dev/null | tr -dc '0-9')
  case "$_now" in [0-9][0-9][0-9][0-9]) ;; *) echo 0; return 0 ;; esac
  _hh="${_now%??}"; _mm="${_now#??}"
  while [ "${_hh#0}" != "$_hh" ] && [ -n "${_hh#0}" ]; do _hh="${_hh#0}"; done
  while [ "${_mm#0}" != "$_mm" ] && [ -n "${_mm#0}" ]; do _mm="${_mm#0}"; done
  _cur_min=$(( (${_hh:-0} * 60) + ${_mm:-0} ))
  _s_min=$(( _sh * 60 + _sm ))
  _e_min=$(( _eh * 60 + _em ))
  if [ "$_s_min" -le "$_e_min" ]; then
    [ "$_cur_min" -ge "$_s_min" ] && [ "$_cur_min" -lt "$_e_min" ] && { echo 1; return 0; }
  else
    if [ "$_cur_min" -ge "$_s_min" ] || [ "$_cur_min" -lt "$_e_min" ]; then
      echo 1; return 0
    fi
  fi
  echo 0
}

SLEEP_SLOW_OWNED="/data/adb/apple_k50u_toolbox/.sleep_slow_owned"
STEP_THERM_FILE="/data/adb/apple_k50u_toolbox/.step_therm_level"

read_step_therm_level() {
  _sl=""
  [ -r "$STEP_THERM_FILE" ] && read -r _sl _ < "$STEP_THERM_FILE" 2>/dev/null
  case "$_sl" in
    1000|1500|2500) echo "$_sl" ;;
    *) echo 0 ;;
  esac
}

write_step_therm_level() {
  _sv="$1"
  case "$_sv" in
    1000|1500|2500)
      [ "$(read_step_therm_level)" = "$_sv" ] && return 0
      [ -d "${STEP_THERM_FILE%/*}" ] || mkdir -p "${STEP_THERM_FILE%/*}" 2>/dev/null
      printf '%s\n' "$_sv" > "${STEP_THERM_FILE}.tmp.$$" 2>/dev/null && mv -f "${STEP_THERM_FILE}.tmp.$$" "$STEP_THERM_FILE" 2>/dev/null || rm -f "${STEP_THERM_FILE}.tmp.$$" 2>/dev/null ;;
    *)
      [ -e "$STEP_THERM_FILE" ] && rm -f "$STEP_THERM_FILE" 2>/dev/null
      return 0 ;;
  esac
}

resolve_step_thermal_ma() {
  _t="$1"; _prev_l="${2:-0}"
  case "$_t" in ''|*[!0-9-]*) echo 0; return 0 ;; esac
  if [ "$_t" -ge 400 ]; then
    echo 1000
  elif [ "$_t" -ge 390 ]; then
    [ "$_prev_l" = "1000" ] && echo 1000 || echo 1500
  elif [ "$_t" -ge 380 ]; then
    echo 1500
  elif [ "$_t" -ge 370 ]; then
    case "$_prev_l" in 1000|1500) echo 1500 ;; *) echo 2500 ;; esac
  elif [ "$_t" -ge 360 ]; then
    echo 2500
  elif [ "$_t" -ge 350 ]; then
    case "$_prev_l" in 1000|1500|2500) echo 2500 ;; *) echo 0 ;; esac
  else
    echo 0
  fi
}

DAEMON_PID_FILE="/data/adb/apple_k50u_toolbox/daemon.pid"

get_daemon_mode() {
  _dp=""
  [ -f "$DAEMON_PID_FILE" ] && _dp=$(cat "$DAEMON_PID_FILE" 2>/dev/null | tr -dc '0-9')
  if [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null; then
    _cmd=$(tr '\0' ' ' < "/proc/$_dp/cmdline" 2>/dev/null)
    case "$_cmd" in
      *k50u_chgd*) echo "native_c"; return 0 ;;
      *apple_k50u_toolbox/service.sh*) echo "shell_fallback"; return 0 ;;
    esac
  fi
  echo "offline"
  return 1
}

is_native_daemon_alive() {
  [ "$(get_daemon_mode)" = "native_c" ]
}

notify_native_daemon() {
  _dp=""
  [ -f "$DAEMON_PID_FILE" ] && _dp=$(cat "$DAEMON_PID_FILE" 2>/dev/null | tr -dc '0-9')
  if [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null && tr '\0' ' ' < "/proc/$_dp/cmdline" 2>/dev/null | grep -q "k50u_chgd"; then
    kill -USR1 "$_dp" 2>/dev/null || true
  fi
}

resolve_step_thermal_ma_target() {
  _t="$1"; _prev_l="${2:-0}"; _tgt="${3:-38}"
  case "$_t" in ''|*[!0-9-]*) echo 0; return 0 ;; esac
  case "$_tgt" in 36|37|38|39) ;; *) _tgt=38 ;; esac
  _hi=$(( (_tgt + 2) * 10 ))
  _mid=$(( _tgt * 10 ))
  _lo=$(( (_tgt - 2) * 10 ))
  if [ "$_t" -ge "$_hi" ]; then
    echo 1000
  elif [ "$_t" -ge $((_hi - 10)) ]; then
    [ "$_prev_l" = "1000" ] && echo 1000 || echo 1500
  elif [ "$_t" -ge "$_mid" ]; then
    echo 1500
  elif [ "$_t" -ge $((_mid - 10)) ]; then
    case "$_prev_l" in 1000|1500) echo 1500 ;; *) echo 2500 ;; esac
  elif [ "$_t" -ge "$_lo" ]; then
    echo 2500
  elif [ "$_t" -ge $((_lo - 10)) ]; then
    case "$_prev_l" in 1000|1500|2500) echo 2500 ;; *) echo 0 ;; esac
  else
    echo 0
  fi
}

ACTIVE_SLOW_FILE="/data/adb/apple_k50u_toolbox/.active_slow_ma"

read_active_slow_ma() {
  _as=""
  [ -r "$ACTIVE_SLOW_FILE" ] && read -r _as _ < "$ACTIVE_SLOW_FILE" 2>/dev/null
  case "$_as" in ''|*[!0-9]*) echo 0 ;; *) echo "$_as" ;; esac
}

write_active_slow_ma() {
  _av="${1:-0}"
  case "$_av" in
    ''|0|*[!0-9]*)
      [ -e "$ACTIVE_SLOW_FILE" ] && rm -f "$ACTIVE_SLOW_FILE" 2>/dev/null
      return 0 ;;
    *)
      [ "$(read_active_slow_ma)" = "$_av" ] && return 0
      [ -d "${ACTIVE_SLOW_FILE%/*}" ] || mkdir -p "${ACTIVE_SLOW_FILE%/*}" 2>/dev/null
      printf '%s\n' "$_av" > "${ACTIVE_SLOW_FILE}.tmp.$$" 2>/dev/null && mv -f "${ACTIVE_SLOW_FILE}.tmp.$$" "$ACTIVE_SLOW_FILE" 2>/dev/null || rm -f "${ACTIVE_SLOW_FILE}.tmp.$$" 2>/dev/null ;;
  esac
}

apply_smart_slow_charge() {
  _manual_ma="${1:-0}"
  _step_en="${2:-0}"
  _win="${3:-off}"
  _cap="${4:-0}"
  _temp="${5:-0}"
  _ov="${6:-0}"
  _tgt_c="${7:-0}"

  if [ "$_ov" = "1" ]; then
    if [ -f "/data/adb/apple_k50u_toolbox/.orig_charge_limit" ]; then
      apply_slow_charge_ma 0 >/dev/null 2>&1 || return 1
    fi
    write_step_therm_level 0
    write_active_slow_ma 0
    [ -f "$SLEEP_SLOW_OWNED" ] && rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    return 0
  fi

  # P42b: 插线低电 ≤ 15% 应急保电红线——自动豁免手动慢充与睡眠慢充（仅电池 ≥ 40℃ 时保留阶梯安全限流）
  _low_exempt=0
  if [ "$_cap" -gt 0 ] && [ "$_cap" -le 15 ] 2>/dev/null; then
    _low_exempt=1
  fi

  _desired_ma=0
  _need_sleep_own=0

  # 1. 手动固定慢充（低电 ≤ 15% 自动豁免）
  if [ "$_low_exempt" = "0" ] && [ "$_manual_ma" -gt 0 ] 2>/dev/null; then
    _desired_ma="$_manual_ma"
  fi

  # 2. P42c: 定时睡眠慢充全程两段式（<80% 1.5A 微温慢充 / ≥80% 1.0A 涓流护芯，起床自动放行；≤15% 豁免）
  if [ "$_low_exempt" = "0" ] && [ "$_win" != "off" ] && [ "$(is_in_sleep_window "$_win")" = "1" ]; then
    [ "$_cap" -ge 80 ] 2>/dev/null && _slp_ma=1000 || _slp_ma=1500
    if [ "$_desired_ma" -eq 0 ] || [ "$_slp_ma" -lt "$_desired_ma" ]; then
      _desired_ma="$_slp_ma"
      [ "$_manual_ma" -le 0 ] 2>/dev/null && _need_sleep_own=1
    fi
  elif [ -f "$SLEEP_SLOW_OWNED" ]; then
    rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
  fi

  # 3. 温控限流（Shell 回退路径按 THERMAL_TARGET_TEMP 动态偏移阶梯，兼容旧 STEP_THERMAL_LIMIT=1 -> 38℃）
  _eff_tgt=0
  if [ "${_tgt_c:-0}" -gt 0 ] 2>/dev/null; then
    _eff_tgt="$_tgt_c"
  elif [ "$_step_en" = "1" ]; then
    _eff_tgt=38
  fi
  if [ "$_eff_tgt" -gt 0 ]; then
    if [ "$_low_exempt" = "1" ] && [ "$_temp" -lt 400 ] 2>/dev/null; then
      write_step_therm_level 0
    else
      _prev_step=$(read_step_therm_level)
      _step_ma=$(resolve_step_thermal_ma_target "$_temp" "$_prev_step" "$_eff_tgt")
      write_step_therm_level "$_step_ma"
      if [ "$_step_ma" -gt 0 ]; then
        if [ "$_desired_ma" -eq 0 ] || [ "$_step_ma" -lt "$_desired_ma" ]; then
          _desired_ma="$_step_ma"
        fi
      fi
    fi
  else
    write_step_therm_level 0
  fi

  if [ "$_desired_ma" -gt 0 ]; then
    apply_slow_charge_ma "$_desired_ma" >/dev/null 2>&1
    _as_rc=$?
    if [ "$_as_rc" -eq 0 ]; then
      if [ "$_need_sleep_own" = "1" ]; then
        if [ ! -f "$SLEEP_SLOW_OWNED" ]; then
          [ -d "${SLEEP_SLOW_OWNED%/*}" ] || mkdir -p "${SLEEP_SLOW_OWNED%/*}" 2>/dev/null
          : > "$SLEEP_SLOW_OWNED" 2>/dev/null
        fi
      elif [ -f "$SLEEP_SLOW_OWNED" ]; then
        rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
      fi
      write_active_slow_ma "$_desired_ma"
      return 0
    elif [ "$_as_rc" -eq 2 ]; then
      [ -f "$SLEEP_SLOW_OWNED" ] && rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
      write_active_slow_ma 0
      return 2
    else
      return 1
    fi
  else
    if [ -f "/data/adb/apple_k50u_toolbox/.orig_charge_limit" ]; then
      apply_slow_charge_ma 0 >/dev/null 2>&1 || return 1
    fi
    [ -f "$SLEEP_SLOW_OWNED" ] && rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    write_active_slow_ma 0
  fi
  return 0
}
