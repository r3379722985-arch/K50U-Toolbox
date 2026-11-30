#!/system/bin/sh
CONF_DIR="/data/adb/apple_k50u_toolbox"
CONF_FILE="$CONF_DIR/config.conf"

if [ "$1" = "fast_status" ]; then
  _rnum() {
    _v=""
    [ -r "$1" ] && read -r _v _ < "$1" 2>/dev/null
    case "$_v" in
      ""|-|*[!0-9-]*|?*-*) _v=0 ;;
      -0*)
        _v="${_v#-}"
        while [ "${_v#0}" != "$_v" ] && [ -n "${_v#0}" ]; do _v="${_v#0}"; done
        [ "$_v" = "0" ] || _v="-$_v" ;;
      0?*)
        while [ "${_v#0}" != "$_v" ] && [ -n "${_v#0}" ]; do _v="${_v#0}"; done ;;
    esac
  }
  _rstr() {
    _v=""
    [ -r "$1" ] && IFS= read -r _v < "$1" 2>/dev/null
  }
  _jstr() {
    case "$_v" in
      *[\"\\]*) _v=$(printf '%s' "$_v" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\r\n') ;;
    esac
  }

  _rnum /sys/class/power_supply/battery/capacity; _bl="$_v"
  _rnum /sys/class/power_supply/battery/temp; _bt="$_v"
  _rnum /sys/class/power_supply/battery/current_now; _bc="$_v"
  _rnum /sys/class/power_supply/battery/voltage_now; _bv="$_v"
  _rstr /sys/class/power_supply/battery/status; [ -z "$_v" ] && _v="Unknown"; _jstr; _bs="$_v"
  _rstr /sys/class/qcom-battery/real_type
  [ -z "$_v" ] && _rstr /sys/class/power_supply/usb/real_type
  _jstr; _rt="$_v"

  _ca=0
  for _p in /sys/class/power_supply/usb/present /sys/class/power_supply/wireless/present /sys/class/power_supply/dc/present; do
    _rnum "$_p"; [ "$_v" = "1" ] && { _ca=1; break; }
  done
  if [ "$_ca" = "0" ]; then
    for _p in /sys/class/qcom-battery/typec_mode /sys/class/power_supply/usb/typec_mode; do
      [ -r "$_p" ] || continue
      _rstr "$_p"
      case "$_v" in ""|"Nothing"|"0"|"Nothing attached"|"none"|"NONE") ;; *) _ca=1; break ;; esac
    done
  fi
  if [ "$_ca" = "0" ]; then
    for _p in /sys/class/power_supply/usb/voltage_now /sys/class/power_supply/usb/voltage_avg; do
      [ -r "$_p" ] || continue
      _rnum "$_p"; [ "$_v" -gt 2500000 ] && { _ca=1; break; }
    done
  fi
  if [ "$_ca" = "0" ]; then
    for _p in /sys/class/qcom-battery/real_type /sys/class/qcom-battery/usb_real_type /sys/class/power_supply/usb/real_type; do
      [ -r "$_p" ] || continue
      _rstr "$_p"
      case "$_v" in ""|"Unknown"|"0"|"None"|"none") ;; *) _ca=1; break ;; esac
    done
  fi
  if [ "$_ca" = "0" ]; then
    for _p in /sys/class/power_supply/usb/online /sys/class/power_supply/ac/online /sys/class/power_supply/wireless/online; do
      _rnum "$_p"; [ "$_v" = "1" ] && { _ca=1; break; }
    done
  fi

  _cp=0
  for _p in /sys/class/qcom-battery/bypass_charging_enable /sys/class/qcom-battery/night_charging /sys/class/qcom-battery/input_suspend /sys/class/power_supply/battery/input_suspend; do
    [ -r "$_p" ] || continue
    _rstr "$_p"; [ "$_v" = "1" ] && { _cp=1; break; }
  done
  if [ "$_cp" = "0" ]; then
    for _p in /sys/class/power_supply/battery/charging_enabled /sys/class/power_supply/battery/battery_charging_enabled; do
      [ -r "$_p" ] || continue
      _rstr "$_p"; [ "$_v" = "0" ] && { _cp=1; break; }
    done
  fi

  _mt=0; _ma=0
  if [ -r /proc/meminfo ]; then
    while read -r _mk _mv _; do
      case "$_mk" in
        MemTotal:) _mt=$((_mv / 1024)) ;;
        MemAvailable:) _ma=$((_mv / 1024)) ;;
      esac
      [ "$_mt" -gt 0 ] && [ "$_ma" -gt 0 ] && break
    done < /proc/meminfo
  fi

  _ov=0
  if [ -r "$CONF_FILE" ]; then
    while IFS='=' read -r _ck _cv || [ -n "$_ck" ]; do
      if [ "$_ck" = "OVERRIDE_FULL" ]; then
        [ "$_cv" = "1" ] && _ov=1 || _ov=0
        break
      fi
    done < "$CONF_FILE"
  fi

  _asm=0; _pst="idle"; _pma=0
  if [ "$_ca" = "1" ]; then
    _rnum "$CONF_DIR/.active_slow_ma"; _asm="$_v"
    if [ -r "$CONF_DIR/.daemon_state" ]; then
      IFS='|' read -r _pst _pma _pc _py < "$CONF_DIR/.daemon_state" 2>/dev/null
      case "$_pma" in ''|*[!0-9]*) _pma=0 ;; esac
      case "$_pst" in ''|*[!a-zA-Z0-9_-]*) _pst="idle" ;; esac
    fi
  fi

  printf '{"bat_level":%s,"bat_temp":%s,"bat_curr":%s,"bat_volt":%s,"bat_status":"%s","real_type":"%s","cable_attached":%s,"charge_paused_hw":%s,"mem_total":%s,"mem_avail":%s,"override_full":%s,"active_slow_ma":%s,"pi_state":"%s","pi_ma":%s}\n' \
    "$_bl" "$_bt" "$_bc" "$_bv" "$_bs" "$_rt" "$_ca" "$_cp" "$_mt" "$_ma" "$_ov" "$_asm" "$_pst" "$_pma"
  exit 0
fi

MODDIR="${0%/*}/.."
. "$MODDIR/scripts/charge_lib.sh"
CUSTOM_SOUNDS="$CONF_DIR/custom_sounds"
CUSTOM_EMOJI_FILE="$CONF_DIR/custom_emoji/NotoColorEmoji.ttf"
CUSTOM_HOSTS_FILE="$CONF_DIR/custom_hosts"
DISABLED_PKGS_FILE="$CONF_DIR/disabled_pkgs.list"
BOOTFIX_TASKS="$CONF_DIR/bootfix_tasks.conf"
BOOTFIX_LOG="$CONF_DIR/bootfix.log"
PERSIST_GXML="$CONF_DIR/google.xml"
GAME_PKGS_FILE="$CONF_DIR/game_pkgs.list"
ART_PKGS_FILE="$CONF_DIR/art_pkgs.list"
BACKUP_CONF_FILE="$CONF_DIR/config.backup.conf"
VIB_BACKUP_FILE="$CONF_DIR/vibrate_backup.conf"
VIB_KEYS="vibrate_on haptic_feedback_enabled haptic_feedback_intensity haptic_feedback_infinite_intensity vibrate_when_ringing vibrate_in_silent vibrate_in_normal ring_vibration_intensity notification_vibration_intensity alarm_vibration_intensity media_vibration_intensity hardware_haptic_feedback_intensity keyboard_vibration_enabled"
mkdir -p "$CUSTOM_SOUNDS" "$CONF_DIR/custom_emoji"

init_conf() {
  if [ ! -f "$CONF_FILE" ]; then
    cat << 'EOF' > "$CONF_FILE"
BOOTANIM_ENABLE=1
CHARGE_LIMIT=0
CHARGE_BACKEND=auto
THERMAL_GUARD=0
THERMAL_BYPASS_TEMP=0
GAME_BYPASS=0
BYPASS_FORCE=0
BYPASS_NOTIFY=0
SLOW_CHARGE_MA=0
OVERRIDE_FULL=0
ACTION_MODE=lock
LOW_BAT_GUARD=0
BOOTFIX_ENABLE=1
REFRESH_MODE=keep
ANIM_SCALE=keep
HAPTIC_MODE=keep
IOS_SOUND=1
CUSTOM_EMOJI=0
HYPER_BLUR=0
TCP_CC=keep
TCP_TUNE=0
IO_SCHED=keep
WIFI_NOSLEEP=0
DNS_MODE=keep
DOZE_MODE=keep
LOGD_SILENCE=0
WQ_POWER_EFF=0
TELEMETRY_KILL=0
GMS_DOZE=0
ADBLOCK_HOSTS=0
STEP_THERMAL_LIMIT=0
THERMAL_TARGET_TEMP=0
SLEEP_CHARGE_WIN=off
EOF
  fi
  _has_tt_key=0
  grep -q '^THERMAL_TARGET_TEMP=' "$CONF_FILE" 2>/dev/null && _has_tt_key=1
  . "$CONF_FILE"
  : "${BOOTANIM_ENABLE:=1}" "${CHARGE_LIMIT:=0}" "${CHARGE_BACKEND:=auto}" "${THERMAL_GUARD:=0}"
  : "${THERMAL_BYPASS_TEMP:=0}" "${GAME_BYPASS:=0}" "${BYPASS_FORCE:=0}" "${BYPASS_NOTIFY:=0}"
  : "${SLOW_CHARGE_MA:=0}" "${OVERRIDE_FULL:=0}" "${ACTION_MODE:=lock}" "${LOW_BAT_GUARD:=0}"
  : "${BOOTFIX_ENABLE:=1}" "${REFRESH_MODE:=keep}" "${ANIM_SCALE:=keep}" "${HAPTIC_MODE:=keep}"
  : "${IOS_SOUND:=1}" "${CUSTOM_EMOJI:=0}" "${HYPER_BLUR:=0}" "${TCP_CC:=keep}" "${TCP_TUNE:=0}"
  : "${IO_SCHED:=keep}" "${WIFI_NOSLEEP:=0}" "${DNS_MODE:=keep}" "${DOZE_MODE:=keep}"
  : "${LOGD_SILENCE:=0}" "${WQ_POWER_EFF:=0}" "${TELEMETRY_KILL:=0}" "${GMS_DOZE:=0}" "${ADBLOCK_HOSTS:=0}" "${STEP_THERMAL_LIMIT:=0}" "${THERMAL_TARGET_TEMP:=0}" "${SLEEP_CHARGE_WIN:=off}"
  if [ "$_has_tt_key" = "0" ] && [ "$STEP_THERMAL_LIMIT" = "1" ]; then
    THERMAL_TARGET_TEMP=38
  fi
}

save_conf() {
  _got_slk=0; acquire_conf_lock && _got_slk=1
  tmp="${CONF_FILE}.tmp.$$"
  cat << EOF > "$tmp"
BOOTANIM_ENABLE=$BOOTANIM_ENABLE
CHARGE_LIMIT=$CHARGE_LIMIT
CHARGE_BACKEND=$CHARGE_BACKEND
THERMAL_GUARD=$THERMAL_GUARD
THERMAL_BYPASS_TEMP=$THERMAL_BYPASS_TEMP
GAME_BYPASS=$GAME_BYPASS
BYPASS_FORCE=$BYPASS_FORCE
BYPASS_NOTIFY=$BYPASS_NOTIFY
SLOW_CHARGE_MA=$SLOW_CHARGE_MA
OVERRIDE_FULL=$OVERRIDE_FULL
ACTION_MODE=$ACTION_MODE
LOW_BAT_GUARD=$LOW_BAT_GUARD
BOOTFIX_ENABLE=$BOOTFIX_ENABLE
REFRESH_MODE=$REFRESH_MODE
ANIM_SCALE=$ANIM_SCALE
HAPTIC_MODE=$HAPTIC_MODE
IOS_SOUND=$IOS_SOUND
CUSTOM_EMOJI=$CUSTOM_EMOJI
HYPER_BLUR=$HYPER_BLUR
TCP_CC=$TCP_CC
TCP_TUNE=$TCP_TUNE
IO_SCHED=$IO_SCHED
WIFI_NOSLEEP=$WIFI_NOSLEEP
DNS_MODE=$DNS_MODE
DOZE_MODE=$DOZE_MODE
LOGD_SILENCE=$LOGD_SILENCE
WQ_POWER_EFF=$WQ_POWER_EFF
TELEMETRY_KILL=$TELEMETRY_KILL
GMS_DOZE=$GMS_DOZE
ADBLOCK_HOSTS=$ADBLOCK_HOSTS
STEP_THERMAL_LIMIT=$STEP_THERMAL_LIMIT
THERMAL_TARGET_TEMP=$THERMAL_TARGET_TEMP
SLEEP_CHARGE_WIN=$SLEEP_CHARGE_WIN
EOF
  [ -s "$tmp" ] && mv -f "$tmp" "$CONF_FILE" || rm -f "$tmp"
  [ "$_got_slk" = "1" ] && release_conf_lock
}

resolve_download_dir() {
  for d in "/storage/emulated/0/Download" "/data/media/0/Download" "/data/local/tmp"; do
    if [ -d "$d" ] || mkdir -p "$d" 2>/dev/null; then
      if touch "$d/.k50u_wtest.$$" 2>/dev/null; then
        rm -f "$d/.k50u_wtest.$$" 2>/dev/null; echo "$d"; return 0
      fi
    fi
  done
  echo "/data/local/tmp"
}

apply_charge_policy_now() {
  if is_native_daemon_alive; then
    notify_native_daemon
    return 0
  fi
  if [ "$(is_cable_attached)" = "0" ]; then
    rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null
    apply_slow_charge_ma 0 >/dev/null 2>&1
    resume_all_charging
    return 0
  fi
  cap=$(read_num /sys/class/power_supply/battery/capacity)
  temp=$(read_num /sys/class/power_supply/battery/temp)
  apply_smart_slow_charge "$SLOW_CHARGE_MA" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$cap" "$temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"
  if [ "$cap" -gt 0 ] && [ "$cap" -le 15 ]; then
    if [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 430 ]; then
      pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "limit")"; return $?
    fi
    resume_all_charging; return 0
  fi
  [ "$BYPASS_FORCE" = "1" ] && { pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")"; return $?; }
  [ "$OVERRIDE_FULL" = "1" ] && { resume_all_charging; return 0; }
  if [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null || [ "$THERMAL_GUARD" = "1" ] || [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null; then
    need_pause=0; purpose="limit"
    if [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -ge $((THERMAL_BYPASS_TEMP * 10)) ]; then
      need_pause=1; purpose="bypass"
    elif [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 420 ]; then
      need_pause=1
    elif [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -ge "$CHARGE_LIMIT" ]; then
      need_pause=1
    fi
    [ "$need_pause" = "1" ] && { pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "$purpose")"; return $?; }
  fi
  resume_all_charging; return 0
}

cmd_run_bootfix() {
  [ -f "$BOOTFIX_TASKS" ] || { echo "未找到开机自愈任务文件 ($BOOTFIX_TASKS)"; return 0; }
  ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
  echo "[$ts] ===== v3.7.3 BootFix 开始 =====" >> "$BOOTFIX_LOG"
  tot=0; ok=0; err=0
  while IFS= read -r raw || [ -n "$raw" ]; do
    trimmed=$(printf '%s' "$raw" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    case "$trimmed" in ""|\#*) continue ;; esac
    cmd_part=$(printf '%s' "$trimmed" | sed 's/[[:space:]]*->.*$//; s/[[:space:]]\+#.*$//; s/[[:space:]]*$//')
    [ -z "$cmd_part" ] && continue
    tot=$((tot + 1))
    case "$cmd_part" in
      swapoff*zram*)
        if ! grep -q '^/dev/' /proc/swaps 2>/dev/null; then
          ok=$((ok + 1)); echo "[$ts] OK  $cmd_part (already off)" >> "$BOOTFIX_LOG"; continue
        fi ;;
    esac
    if sh -c "$cmd_part" </dev/null >/dev/null 2>&1; then
      ok=$((ok + 1)); echo "[$ts] OK  $trimmed" >> "$BOOTFIX_LOG"
    else
      err=$((err + 1)); echo "[$ts] ERR $trimmed" >> "$BOOTFIX_LOG"
    fi
  done < "$BOOTFIX_TASKS"
  echo "[$ts] ===== 结束：共 ${tot} 条，成功 ${ok}，失败 ${err} =====" >> "$BOOTFIX_LOG"
  tail -n 300 "$BOOTFIX_LOG" > "${BOOTFIX_LOG}.tmp" 2>/dev/null && mv -f "${BOOTFIX_LOG}.tmp" "$BOOTFIX_LOG"
  echo "✅ BootFix 自愈完成：共 ${tot} 条，成功 ${ok}，失败 ${err}"
}

cmd_view_bootfix() {
  echo "=== 开机自愈任务 ($BOOTFIX_TASKS) ==="
  [ -f "$BOOTFIX_TASKS" ] && cat "$BOOTFIX_TASKS" || echo "（暂无任务，装包检测到 zz_bootfix 会自动迁入）"
  echo ""
  echo "=== 静态 GMS Doze 剥离 (zz_doze_unwl) ==="
  [ -f "$MODDIR/system/product/etc/sysconfig/google.xml" ] && echo "✅ 已挂载 /product/etc/sysconfig/google.xml ($(ls -Z /product/etc/sysconfig/google.xml 2>/dev/null | awk '{print $1}'))" || echo "ℹ️ 未挂载 google.xml"
  echo ""
  echo "=== 最近 15 行日志 ($BOOTFIX_LOG) ==="
  [ -f "$BOOTFIX_LOG" ] && tail -n 15 "$BOOTFIX_LOG" || echo "（暂无日志）"
}

apply_telemetry_kill() {
  if [ "$1" = "1" ]; then
    settings put global wifi_scan_always_enabled 0 2>/dev/null
    settings put global ble_scan_always_enabled 0 2>/dev/null
    settings put global send_action_app_error 0 2>/dev/null
    settings put secure send_action_app_error 0 2>/dev/null
    setprop debug.atrace.tags.enableflags 0 2>/dev/null
    for pkg in com.miui.analytics com.miui.systemAdSolution com.miui.msa.global com.miui.hybrid com.miui.hybrid.accessory com.xiaomi.ab; do
      if pm path "$pkg" >/dev/null 2>&1 && ! pm list packages -d 2>/dev/null | grep -qx "package:${pkg}"; then
        pm disable-user --user 0 "$pkg" >/dev/null 2>&1 && { grep -qx "$pkg" "$DISABLED_PKGS_FILE" 2>/dev/null || echo "$pkg" >> "$DISABLED_PKGS_FILE"; }
      fi
    done
  else
    settings put global send_action_app_error 1 2>/dev/null
    settings put secure send_action_app_error 1 2>/dev/null
    if [ -f "$DISABLED_PKGS_FILE" ]; then
      fail_tmp="${DISABLED_PKGS_FILE}.fail.$$"
      : > "$fail_tmp"
      while IFS= read -r pkg || [ -n "$pkg" ]; do
        pkg=$(printf '%s' "$pkg" | tr -d '\r')
        [ -z "$pkg" ] && continue
        pm enable "$pkg" </dev/null >/dev/null 2>&1 || echo "$pkg" >> "$fail_tmp"
      done < "$DISABLED_PKGS_FILE"
      if [ -s "$fail_tmp" ]; then
        mv -f "$fail_tmp" "$DISABLED_PKGS_FILE"
      else
        rm -f "$fail_tmp" "$DISABLED_PKGS_FILE"
      fi
    fi
  fi
}

apply_gms_doze() {
  if [ "$1" = "1" ]; then
    if [ -n "$MODDIR" ] && [ "$MODDIR" != "/" ] && [ -f "$PERSIST_GXML" ]; then
      mkdir -p "$MODDIR/system/product/etc/sysconfig"
      cp -f "$PERSIST_GXML" "$MODDIR/system/product/etc/sysconfig/google.xml" 2>/dev/null
      chmod 0644 "$MODDIR/system/product/etc/sysconfig/google.xml" 2>/dev/null
      chcon u:object_r:system_file:s0 "$MODDIR/system/product/etc/sysconfig/google.xml" 2>/dev/null
    fi
    pm path com.google.android.gms </dev/null >/dev/null 2>&1 || return 0
    dumpsys deviceidle whitelist -com.google.android.gms </dev/null >/dev/null 2>&1
    cmd appops set com.google.android.gms RUN_ANY_IN_BACKGROUND ignore </dev/null >/dev/null 2>&1 || true
  else
    if [ -n "$MODDIR" ] && [ "$MODDIR" != "/" ]; then
      rm -f "$MODDIR/system/product/etc/sysconfig/google.xml" 2>/dev/null
      rmdir "$MODDIR/system/product/etc/sysconfig" 2>/dev/null || true
    fi
    pm path com.google.android.gms </dev/null >/dev/null 2>&1 || return 0
    dumpsys deviceidle whitelist +com.google.android.gms </dev/null >/dev/null 2>&1
    cmd appops set com.google.android.gms RUN_ANY_IN_BACKGROUND allow </dev/null >/dev/null 2>&1 || true
  fi
}

detect_hosts_conflict() {
  out=""
  for md in /data/adb/modules/*; do
    [ -d "$md" ] || continue; bn="${md##*/}"
    [ "$bn" = "apple_k50u_toolbox" ] || [ -f "$md/disable" ] && continue
    if [ -f "$md/system/etc/hosts" ] || [ "$bn" = "bindhosts" ] || [ "$bn" = "YH_hosts" ]; then
      out="${out}${out:+,}${bn}"
    fi
  done
  printf '%s' "$out"
}

sync_adblock_hosts() {
  if [ "$ADBLOCK_HOSTS" = "1" ] && [ -f "$MODDIR/assets/hosts_adblock" ]; then
    mkdir -p "$MODDIR/system/etc"
    { printf '127.0.0.1 localhost\n::1 ip6-localhost\n\n'; cat "$MODDIR/assets/hosts_adblock"
      [ -f "$CUSTOM_HOSTS_FILE" ] && { printf '\n# User Custom\n'; cat "$CUSTOM_HOSTS_FILE"; }
    } > "$MODDIR/system/etc/hosts"
    chmod 0644 "$MODDIR/system/etc/hosts" 2>/dev/null
    chcon -R u:object_r:system_file:s0 "$MODDIR/system" 2>/dev/null
  else
    rm -f "$MODDIR/system/etc/hosts" 2>/dev/null; rmdir "$MODDIR/system/etc" 2>/dev/null || true
  fi
}

count_ksu_modules() {
  tot=0; ena=0
  for md in /data/adb/modules/*; do
    [ -d "$md" ] && [ -f "$md/module.prop" ] || continue
    tot=$((tot + 1)); [ ! -f "$md/disable" ] && ena=$((ena + 1))
  done
  echo "$tot $ena"
}

apply_refresh() {
  case "$1" in
    120) settings put system user_refresh_rate 120 </dev/null 2>/dev/null; settings put system min_refresh_rate 120 </dev/null 2>/dev/null; settings put system peak_refresh_rate 120 </dev/null 2>/dev/null; settings put system miui_refresh_rate 120 </dev/null 2>/dev/null ;;
    60) settings put system user_refresh_rate 60 </dev/null 2>/dev/null; settings put system min_refresh_rate 60 </dev/null 2>/dev/null; settings put system peak_refresh_rate 60 </dev/null 2>/dev/null; settings put system miui_refresh_rate 60 </dev/null 2>/dev/null ;;
    auto) settings delete system min_refresh_rate </dev/null 2>/dev/null; settings delete system peak_refresh_rate </dev/null 2>/dev/null; settings put system user_refresh_rate 120 </dev/null 2>/dev/null; settings put system miui_refresh_rate 120 </dev/null 2>/dev/null ;;
  esac
}

apply_anim() {
  [ "$1" = "keep" ] && return 0
  settings put global window_animation_scale "$1" </dev/null 2>/dev/null
  settings put global transition_animation_scale "$1" </dev/null 2>/dev/null
  settings put global animator_duration_scale "$1" </dev/null 2>/dev/null
}

backup_vibrate_if_needed() {
  [ -s "$VIB_BACKUP_FILE" ] && return 0
  _vtmp="${VIB_BACKUP_FILE}.tmp.$$"
  : > "$_vtmp" 2>/dev/null || return 1
  _vexp=0; _vcnt=0; _vbfail=0
  for _vk in $VIB_KEYS; do
    _vexp=$((_vexp + 1))
    _vraw=$(settings get system "$_vk" </dev/null 2>/dev/null) || { _vbfail=$((_vbfail + 1)); continue; }
    _vv=$(printf '%s' "$_vraw" | tr -d '\r\n')
    printf '%s=%s\n' "$_vk" "$_vv" >> "$_vtmp" 2>/dev/null || { _vbfail=$((_vbfail + 1)); continue; }
    _vcnt=$((_vcnt + 1))
  done
  _vlines=$(wc -l < "$_vtmp" 2>/dev/null | tr -dc '0-9'); : "${_vlines:=0}"
  if [ "$_vbfail" -eq 0 ] && [ "$_vcnt" -eq "$_vexp" ] && [ "$_vlines" -eq "$_vexp" ]; then
    mv -f "$_vtmp" "$VIB_BACKUP_FILE" 2>/dev/null && return 0
  fi
  rm -f "$_vtmp" 2>/dev/null
  return 1
}

restore_vibrate_values() {
  [ -s "$VIB_BACKUP_FILE" ] || return 1
  _vfail=0
  while IFS='=' read -r _vk _vv || [ -n "$_vk" ]; do
    _vk=$(printf '%s' "$_vk" | tr -cd 'a-zA-Z0-9_')
    [ -z "$_vk" ] && continue
    _vv=$(printf '%s' "$_vv" | tr -d '\r\n')
    if [ -z "$_vv" ] || [ "$_vv" = "null" ]; then
      settings delete system "$_vk" </dev/null 2>/dev/null || _vfail=$((_vfail + 1))
    else
      settings put system "$_vk" "$_vv" </dev/null 2>/dev/null || _vfail=$((_vfail + 1))
    fi
  done < "$VIB_BACKUP_FILE"
  [ "$_vfail" -eq 0 ]
}

restore_vibrate_backup() {
  restore_vibrate_values || return 1
  rm -f "$VIB_BACKUP_FILE" 2>/dev/null
  return 0
}

apply_haptic() {
  _wfail=0
  case "$1" in
    off)
      backup_vibrate_if_needed || return 1
      for _vk in $VIB_KEYS; do
        if [ "$_vk" = "haptic_feedback_infinite_intensity" ]; then
          settings put system "$_vk" 0.0 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
        else
          settings put system "$_vk" 0 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
        fi
      done
      [ "$_wfail" -eq 0 ] ;;
    keep)
      restore_vibrate_backup ;;
    soft)
      backup_vibrate_if_needed || return 1
      restore_vibrate_values || return 1
      settings put system vibrate_on 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_enabled 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_intensity 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_infinite_intensity 0.55 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      [ "$_wfail" -eq 0 ] ;;
    crisp)
      backup_vibrate_if_needed || return 1
      restore_vibrate_values || return 1
      settings put system vibrate_on 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_enabled 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_intensity 2 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_infinite_intensity 0.85 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      [ "$_wfail" -eq 0 ] ;;
    strong)
      backup_vibrate_if_needed || return 1
      restore_vibrate_values || return 1
      settings put system vibrate_on 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_enabled 1 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_intensity 3 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      settings put system haptic_feedback_infinite_intensity 1.0 </dev/null 2>/dev/null || _wfail=$((_wfail + 1))
      [ "$_wfail" -eq 0 ] ;;
    *) return 1 ;;
  esac
}

apply_tcp_cc() {
  [ "$1" = "keep" ] && return 0
  avail=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
  case " $avail " in *" $1 "*)
    echo "$1" > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null
    [ "$1" = "bbr" ] && [ -w /proc/sys/net/core/default_qdisc ] && { echo "fq" > /proc/sys/net/core/default_qdisc 2>/dev/null || echo "fq_codel" > /proc/sys/net/core/default_qdisc 2>/dev/null; } ;;
  esac
}

apply_tcp_tune() {
  if [ "$1" = "1" ]; then
    [ -w /proc/sys/net/ipv4/tcp_fastopen ] && echo 3 > /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null
    [ -w /proc/sys/net/ipv4/tcp_ecn ] && echo 1 > /proc/sys/net/ipv4/tcp_ecn 2>/dev/null
    [ -w /proc/sys/net/ipv4/tcp_low_latency ] && echo 1 > /proc/sys/net/ipv4/tcp_low_latency 2>/dev/null
    [ -w /proc/sys/net/ipv4/tcp_slow_start_after_idle ] && echo 0 > /proc/sys/net/ipv4/tcp_slow_start_after_idle 2>/dev/null
    [ -w /proc/sys/net/ipv4/tcp_tw_reuse ] && echo 1 > /proc/sys/net/ipv4/tcp_tw_reuse 2>/dev/null
  else
    [ -w /proc/sys/net/ipv4/tcp_fastopen ] && echo 1 > /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null
    [ -w /proc/sys/net/ipv4/tcp_ecn ] && echo 2 > /proc/sys/net/ipv4/tcp_ecn 2>/dev/null
    [ -w /proc/sys/net/ipv4/tcp_low_latency ] && echo 0 > /proc/sys/net/ipv4/tcp_low_latency 2>/dev/null
    [ -w /proc/sys/net/ipv4/tcp_slow_start_after_idle ] && echo 1 > /proc/sys/net/ipv4/tcp_slow_start_after_idle 2>/dev/null
  fi
}

apply_io_sched() {
  [ "$1" = "keep" ] && return 0
  for q in /sys/block/sd*/queue/scheduler; do
    [ -w "$q" ] && grep -qw "$1" "$q" 2>/dev/null && echo "$1" > "$q" 2>/dev/null
  done
}

apply_wifi_nosleep() {
  if [ "$1" = "1" ]; then
    settings put global wifi_sleep_policy 2 2>/dev/null
    settings put global wifi_suspend_optimizations_enabled 0 2>/dev/null
    command -v iw >/dev/null 2>&1 && iw dev wlan0 set power_save off >/dev/null 2>&1
  else
    settings put global wifi_suspend_optimizations_enabled 1 2>/dev/null
    command -v iw >/dev/null 2>&1 && iw dev wlan0 set power_save on >/dev/null 2>&1
  fi
}

apply_dns_mode() {
  case "$1" in
    keep) settings put global private_dns_mode opportunistic </dev/null 2>/dev/null; settings delete global private_dns_specifier </dev/null 2>/dev/null ;;
    off) settings put global private_dns_mode off </dev/null 2>/dev/null ;;
    alidns) settings put global private_dns_mode hostname </dev/null 2>/dev/null; settings put global private_dns_specifier dns.alidns.com </dev/null 2>/dev/null ;;
    dnspod) settings put global private_dns_mode hostname </dev/null 2>/dev/null; settings put global private_dns_specifier dot.pub </dev/null 2>/dev/null ;;
    google) settings put global private_dns_mode hostname </dev/null 2>/dev/null; settings put global private_dns_specifier dns.google </dev/null 2>/dev/null ;;
  esac
}

apply_doze_mode() {
  case "$1" in
    keep) settings delete global device_idle_constants </dev/null 2>/dev/null ;;
    light) settings put global device_idle_constants "inactive_to=180000,sensing_to=0,locating_to=0,motion_inactive_to=60000" </dev/null 2>/dev/null ;;
    deep) settings put global device_idle_constants "inactive_to=60000,sensing_to=0,locating_to=0,motion_inactive_to=30000,idle_after_inactive_to=0" </dev/null 2>/dev/null ;;
  esac
}

apply_logd_silence() {
  [ "$1" = "1" ] && { setprop persist.logd.logpersistd.enable false 2>/dev/null; setprop log.tag.stats_log I 2>/dev/null; } \
                 || setprop persist.logd.logpersistd.enable true 2>/dev/null
}

apply_wq_eff() {
  node="/sys/module/workqueue/parameters/power_efficient"
  [ -w "$node" ] && { [ "$1" = "1" ] && echo "Y" > "$node" 2>/dev/null || echo "N" > "$node" 2>/dev/null; }
}

sync_sound_mount() {
  mkdir -p "$MODDIR/webroot/preview"
  cp -f "$MODDIR/audio_pack"/*.ogg "$MODDIR/webroot/preview/" 2>/dev/null
  if [ "$IOS_SOUND" = "1" ]; then
    mkdir -p "$MODDIR/system/product/media/audio/ui"
    cp -f "$MODDIR/audio_pack"/*.ogg "$MODDIR/system/product/media/audio/ui/" 2>/dev/null
    if [ -f "$MODDIR/system/product/media/audio/ui/ChargingStarted.ogg" ]; then
      for a in charger_connection.ogg charge_start.ogg charger_connect.ogg; do
        cp -f "$MODDIR/system/product/media/audio/ui/ChargingStarted.ogg" "$MODDIR/system/product/media/audio/ui/$a" 2>/dev/null
      done
    fi
    for cf in "$CUSTOM_SOUNDS"/*.ogg; do
      [ -f "$cf" ] && cp -f "$cf" "$MODDIR/system/product/media/audio/ui/" 2>/dev/null
      [ -f "$cf" ] && cp -f "$cf" "$MODDIR/webroot/preview/" 2>/dev/null
    done
    chmod 0644 "$MODDIR/system/product/media/audio/ui"/*.ogg 2>/dev/null
    chcon -R u:object_r:system_file:s0 "$MODDIR/system" 2>/dev/null
  else
    [ -n "$MODDIR" ] && [ "$MODDIR" != "/" ] && [ -d "$MODDIR/system/product/media/audio/ui" ] && rm -rf "$MODDIR/system/product/media/audio/ui" 2>/dev/null
  fi
}

cmd_fix_charge_sound() {
  settings put global charging_sounds_enabled 1 2>/dev/null
  settings put secure charging_sounds_enabled 1 2>/dev/null
  settings put global power_sounds_enabled 1 2>/dev/null
  settings put system power_sounds_enabled 1 2>/dev/null
  sync_sound_mount
  echo "✅ 已开启系统充电音效开关并补全 charger_connection / charge_start / charger_connect 别名映射。"
}

count_swaps() {
  _n=$(grep -c '^/dev/' /proc/swaps 2>/dev/null || true)
  _n=$(printf '%s' "$_n" | head -n 1 | tr -dc '0-9')
  echo "${_n:-0}"
}

count_nonempty_lines() {
  [ -f "$1" ] || { echo 0; return; }
  _n=$(grep -cvE '^[[:space:]]*(#|$)' "$1" 2>/dev/null || true)
  _n=$(printf '%s' "$_n" | head -n 1 | tr -dc '0-9')
  echo "${_n:-0}"
}

eval_health_dot() {
  _hcache="$CONF_DIR/.health_cache"
  _bid=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n')
  _meta=$(ls -l /product/media/bootanimation.zip "$MODDIR/system/product/media/bootanimation.zip" /product/media/audio/ui/Lock.ogg "$MODDIR/system/product/media/audio/ui/Lock.ogg" 2>/dev/null | tr '\n' ';')
  _sig="${_bid}|${BOOTANIM_ENABLE}|${IOS_SOUND}|${_meta}"
  if [ -f "$_hcache" ]; then
    { IFS= read -r _c_sig; IFS= read -r _c_dot; IFS= read -r _c_msg; } < "$_hcache"
    if [ "$_c_sig" = "$_sig" ] && [ -n "$_c_dot" ] && [ -n "$_c_msg" ]; then
      health_dot="$_c_dot"; health_msg="$_c_msg"; return 0
    fi
  fi
  health_dot="ok"; health_msg="动画与音效全绿"
  if [ "$BOOTANIM_ENABLE" = "1" ] && [ -f "$MODDIR/system/product/media/bootanimation.zip" ]; then
    if ! ls -Z /product/media/bootanimation.zip 2>/dev/null | grep -q "system_file"; then
      health_dot="warn"; health_msg="开机动画标签异常"
    else
      bm1=$(md5sum /product/media/bootanimation.zip 2>/dev/null | awk '{print $1}')
      bm2=$(md5sum "$MODDIR/system/product/media/bootanimation.zip" 2>/dev/null | awk '{print $1}')
      if [ -n "$bm1" ] && [ -n "$bm2" ] && [ "$bm1" != "$bm2" ]; then health_dot="warn"; health_msg="开机动画待重启/异常"; fi
    fi
  fi
  if [ "$health_dot" = "ok" ] && [ "$IOS_SOUND" = "1" ] && [ -f "$MODDIR/system/product/media/audio/ui/Lock.ogg" ]; then
    if ! ls -Z /product/media/audio/ui/Lock.ogg 2>/dev/null | grep -q "system_file"; then
      health_dot="warn"; health_msg="音效标签异常"
    else
      sm1=$(md5sum /product/media/audio/ui/Lock.ogg 2>/dev/null | awk '{print $1}')
      sm2=$(md5sum "$MODDIR/system/product/media/audio/ui/Lock.ogg" 2>/dev/null | awk '{print $1}')
      if [ -n "$sm1" ] && [ -n "$sm2" ] && [ "$sm1" != "$sm2" ]; then health_dot="warn"; health_msg="音效待重启/异常"; fi
    fi
  fi
  printf '%s\n%s\n%s\n' "$_sig" "$health_dot" "$health_msg" > "${_hcache}.tmp.$$" 2>/dev/null && mv -f "${_hcache}.tmp.$$" "$_hcache" 2>/dev/null || rm -f "${_hcache}.tmp.$$" 2>/dev/null
}

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\r\n' '  '; }
safe_int() { _v=$(printf '%s' "$1" | tr -dc '0-9-'); case "$_v" in ''|'-'|?*-*) echo 0 ;; *) echo "$_v" ;; esac; }

cmd_status() {
  init_conf
  model=$(getprop ro.product.marketname 2>/dev/null); [ -z "$model" ] && model="Redmi K50 Ultra"
  android_ver=$(getprop ro.build.version.release 2>/dev/null)
  hyper_ver=$(getprop ro.build.version.incremental 2>/dev/null)
  kernel_ver=$(uname -r 2>/dev/null | cut -c1-28)
  visual_rel=$(getprop persist.sys.advanced_visual_release 2>/dev/null)

  bat_level=$(read_num /sys/class/power_supply/battery/capacity)
  bat_temp=$(read_num /sys/class/power_supply/battery/temp)
  bat_curr=$(read_num /sys/class/power_supply/battery/current_now)
  bat_volt=$(read_num /sys/class/power_supply/battery/voltage_now)
  bat_cycles=$(read_num /sys/class/power_supply/battery/cycle_count)
  bat_full=$(read_num /sys/class/power_supply/battery/charge_full)
  bat_design=$(read_num /sys/class/power_supply/battery/charge_full_design)
  bat_status=$(read_str /sys/class/power_supply/battery/status); [ -z "$bat_status" ] && bat_status="Unknown"
  real_type=$(read_str /sys/class/qcom-battery/real_type); [ -z "$real_type" ] && real_type=$(read_str /sys/class/power_supply/usb/real_type)

  bat_node_pct=0
  if [ "$bat_design" -gt 1000 ] && [ "$bat_full" -gt 1000 ]; then
    bat_node_pct=$(( bat_full * 100 / bat_design )); [ "$bat_node_pct" -gt 100 ] && bat_node_pct=100
  fi
  bat_health_est=0; bat_health_src="unknown"
  if [ "$bat_cycles" -gt 0 ]; then
    [ "$bat_cycles" -lt 100 ] && cycle_est=$(( 95 - (bat_cycles / 50) )) || cycle_est=$(( 95 - ((bat_cycles - 100) * 15 / 900) ))
    [ "$cycle_est" -lt 60 ] && cycle_est=60; [ "$cycle_est" -gt 95 ] && cycle_est=95
    if [ "$bat_node_pct" -gt 0 ]; then
      diff=$(( cycle_est - bat_node_pct )); [ "$diff" -lt 0 ] && diff=$(( -diff ))
      [ "$diff" -le 10 ] && { bat_health_est=$(( (cycle_est + bat_node_pct) / 2 )); bat_health_src="cross_checked"; } \
                         || { bat_health_est="$cycle_est"; bat_health_src="cycle_cap_node_diverged"; }
    else
      bat_health_est="$cycle_est"; bat_health_src="cycle_cap_est"
    fi
  elif [ "$bat_node_pct" -gt 0 ]; then
    bat_health_est="$bat_node_pct"; bat_health_src="node_est"
  fi

  mem_total=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null); : "${mem_total:=0}"
  mem_avail=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null); : "${mem_avail:=0}"
  zram_swaps=$(count_swaps)

  bootanim_mounted=0; [ -f "$MODDIR/system/product/media/bootanimation.zip" ] && bootanim_mounted=1
  gxml_mounted=0; [ -f "$MODDIR/system/product/etc/sysconfig/google.xml" ] && gxml_mounted=1
  legacy_boot_conflict=""
  for lm in apple_ios_bootanim_k50u zz_bootanim zz_bootfix zz_doze_unwl; do
    is_module_active "$lm" && legacy_boot_conflict="${legacy_boot_conflict}${legacy_boot_conflict:+,}${lm}"
  done
  frosty_active=0; is_module_active "Frosty" && frosty_active=1
  yh_hosts_active=0; is_module_active "YH_hosts" && yh_hosts_active=1
  selinux_ok=0; ls -Z /product/media/audio/ui/Lock.ogg 2>/dev/null | grep -q "system_file" && selinux_ok=1
  eval_health_dot

  cable_attached=$(is_cable_attached)
  charge_paused_hw=$(is_charge_paused_hw)
  charge_backends=$(list_charge_backends)
  active_backend=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")
  slow_supported=0; [ -n "$(probe_slow_charge_node)" ] && slow_supported=1

  tcp_cur=$(read_str /proc/sys/net/ipv4/tcp_congestion_control)
  tcp_avail=$(read_str /proc/sys/net/ipv4/tcp_available_congestion_control)
  io_raw=$(read_str /sys/block/sda/queue/scheduler)
  io_cur=$(printf '%s' "$io_raw" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
  io_avail=$(printf '%s' "$io_raw" | tr -d '[]')

  custom_sound_cnt=0; for cf in "$CUSTOM_SOUNDS"/*.ogg; do [ -f "$cf" ] && custom_sound_cnt=$((custom_sound_cnt + 1)); done
  custom_emoji_ready=0; [ -f "$CUSTOM_EMOJI_FILE" ] && custom_emoji_ready=1
  hosts_conflict=$(detect_hosts_conflict)
  hosts_rules=0
  if [ -f "$MODDIR/assets/hosts_adblock" ]; then
    hosts_rules=$(grep -c '^0\.0\.0\.0 ' "$MODDIR/assets/hosts_adblock" 2>/dev/null || true)
    hosts_rules=$(printf '%s' "$hosts_rules" | head -n 1 | tr -dc '0-9')
    : "${hosts_rules:=0}"
  fi
  gms_installed=0
  if [ -d "/data/data/com.google.android.gms" ] || [ -d "/data/user/0/com.google.android.gms" ] || pm path com.google.android.gms </dev/null >/dev/null 2>&1; then
    gms_installed=1
  fi
  bootfix_count=$(count_nonempty_lines "$BOOTFIX_TASKS")
  sleep_win_active=$(is_in_sleep_window "$SLEEP_CHARGE_WIN")
  active_slow_ma=0; [ "$cable_attached" = "1" ] && active_slow_ma=$(read_active_slow_ma)
  game_cnt=$(count_nonempty_lines "$GAME_PKGS_FILE")
  art_cnt=$(count_nonempty_lines "$ART_PKGS_FILE")
  set -- $(count_ksu_modules); ksu_mod_total="${1:-0}"; ksu_mod_enabled="${2:-0}"
  daemon_mode=$(get_daemon_mode)
  daemon_alive=0; [ "$daemon_mode" != "offline" ] && daemon_alive=1
  pi_state="idle"; pi_ma=0
  if [ "$cable_attached" = "1" ] && [ -r "$CONF_DIR/.daemon_state" ]; then
    IFS='|' read -r pi_state pi_ma _pc _py < "$CONF_DIR/.daemon_state" 2>/dev/null
    case "$pi_ma" in ''|*[!0-9]*) pi_ma=0 ;; esac
    case "$pi_state" in ''|*[!a-zA-Z0-9_-]*) pi_state="idle" ;; esac
  fi

  printf '{"model":"%s","android":"%s","hyperos":"%s","kernel":"%s","visual_rel":"%s","bat_level":%s,"bat_temp":%s,"bat_curr":%s,"bat_volt":%s,"bat_cycles":%s,"bat_health_est":%s,"bat_node_pct":%s,"bat_health_src":"%s","bat_status":"%s","real_type":"%s","cable_attached":%s,"charge_paused_hw":%s,"charge_node":"%s","charge_backends":"%s","charge_backend":"%s","slow_supported":%s,"slow_charge_ma":%s,"mem_total":%s,"mem_avail":%s,"zram_swaps":%s,"bootanim_enable":%s,"bootanim_mounted":%s,"gxml_mounted":%s,"legacy_boot_conflict":"%s","frosty_active":%s,"yh_hosts_active":%s,"selinux_ok":%s,"health_dot":"%s","health_msg":"%s","tcp_cur":"%s","tcp_avail":"%s","io_cur":"%s","io_avail":"%s","custom_sound_cnt":%s,"custom_emoji_ready":%s,"hosts_conflict":"%s","hosts_rules":%s,"gms_installed":%s,"ksu_mod_total":%s,"ksu_mod_enabled":%s,"bootfix_enable":%s,"bootfix_count":%s,"game_cnt":%s,"art_cnt":%s,"charge_limit":%s,"thermal_guard":%s,"thermal_bypass_temp":%s,"game_bypass":%s,"bypass_force":%s,"bypass_notify":%s,"override_full":%s,"action_mode":"%s","low_bat_guard":%s,"refresh_mode":"%s","anim_scale":"%s","haptic_mode":"%s","ios_sound":%s,"custom_emoji":%s,"hyper_blur":%s,"tcp_cc":"%s","tcp_tune":%s,"io_sched":"%s","wifi_nosleep":%s,"dns_mode":"%s","doze_mode":"%s","logd_silence":%s,"wq_power_eff":%s,"telemetry_kill":%s,"gms_doze":%s,"adblock_hosts":%s,"daemon_alive":%s,"daemon_mode":"%s","step_thermal_limit":%s,"thermal_target_temp":%s,"pi_state":"%s","pi_ma":%s,"sleep_charge_win":"%s","sleep_win_active":%s,"active_slow_ma":%s}\n' \
    "$(json_escape "$model")" "$(json_escape "$android_ver")" "$(json_escape "$hyper_ver")" "$(json_escape "$kernel_ver")" "$(json_escape "$visual_rel")" \
    "$bat_level" "$bat_temp" "$bat_curr" "$bat_volt" "$bat_cycles" "$bat_health_est" "$bat_node_pct" "$(json_escape "$bat_health_src")" "$(json_escape "$bat_status")" "$(json_escape "$real_type")" \
    "$cable_attached" "$charge_paused_hw" "$(json_escape "$active_backend")" "$(json_escape "$charge_backends")" "$(json_escape "$CHARGE_BACKEND")" "$slow_supported" "$(safe_int "$SLOW_CHARGE_MA")" \
    "$(safe_int "$mem_total")" "$(safe_int "$mem_avail")" "$(safe_int "$zram_swaps")" "$(safe_int "$BOOTANIM_ENABLE")" "$bootanim_mounted" "$gxml_mounted" "$(json_escape "$legacy_boot_conflict")" \
    "$frosty_active" "$yh_hosts_active" "$selinux_ok" "$(json_escape "$health_dot")" "$(json_escape "$health_msg")" \
    "$(json_escape "$tcp_cur")" "$(json_escape "$tcp_avail")" "$(json_escape "$io_cur")" "$(json_escape "$io_avail")" \
    "$custom_sound_cnt" "$custom_emoji_ready" "$(json_escape "$hosts_conflict")" "$hosts_rules" "$gms_installed" \
    "$ksu_mod_total" "$ksu_mod_enabled" "$(safe_int "$BOOTFIX_ENABLE")" "$bootfix_count" "$game_cnt" "$art_cnt" \
    "$(safe_int "$CHARGE_LIMIT")" "$(safe_int "$THERMAL_GUARD")" "$(safe_int "$THERMAL_BYPASS_TEMP")" "$(safe_int "$GAME_BYPASS")" "$(safe_int "$BYPASS_FORCE")" "$(safe_int "$BYPASS_NOTIFY")" "$(safe_int "$OVERRIDE_FULL")" \
    "$(json_escape "$ACTION_MODE")" "$(safe_int "$LOW_BAT_GUARD")" "$(json_escape "$REFRESH_MODE")" "$(json_escape "$ANIM_SCALE")" "$(json_escape "$HAPTIC_MODE")" "$(safe_int "$IOS_SOUND")" "$(safe_int "$CUSTOM_EMOJI")" "$(safe_int "$HYPER_BLUR")" \
    "$(json_escape "$TCP_CC")" "$(safe_int "$TCP_TUNE")" "$(json_escape "$IO_SCHED")" "$(safe_int "$WIFI_NOSLEEP")" "$(json_escape "$DNS_MODE")" "$(json_escape "$DOZE_MODE")" "$(safe_int "$LOGD_SILENCE")" "$(safe_int "$WQ_POWER_EFF")" "$(safe_int "$TELEMETRY_KILL")" "$(safe_int "$GMS_DOZE")" "$(safe_int "$ADBLOCK_HOSTS")" "$daemon_alive" "$(json_escape "$daemon_mode")" "$(safe_int "$STEP_THERMAL_LIMIT")" "$(safe_int "$THERMAL_TARGET_TEMP")" "$(json_escape "$pi_state")" "$(safe_int "$pi_ma")" "$(json_escape "$SLEEP_CHARGE_WIN")" "$(safe_int "$sleep_win_active")" "$(safe_int "$active_slow_ma")"
}

daemon_health_line() {
  _dp=""
  [ -f "$CONF_DIR/daemon.pid" ] && _dp=$(cat "$CONF_DIR/daemon.pid" 2>/dev/null | tr -dc '0-9')
  _dm=$(get_daemon_mode)
  if [ "$_dm" != "offline" ] && [ -n "$_dp" ]; then
    _rss=$(awk '/^VmRSS:/ {printf "%.1f", $2/1024}' "/proc/$_dp/status" 2>/dev/null)
    _tag="Shell 回退"
    [ "$_dm" = "native_c" ] && _tag="C 原生守护"
    echo "PID ${_dp} [${_tag}] (RSS ${_rss:-?} MB)"
  else
    echo "未检测到活跃守护进程"
  fi
}

read_miui_chg_setting() {
  _mk="$1"; _mres=""
  for _mns in system secure global; do
    _mv=$(settings get "$_mns" "$_mk" </dev/null 2>/dev/null | tr -d '\r\n')
    if [ -n "$_mv" ] && [ "$_mv" != "null" ]; then _mres="$_mv"; break; fi
  done
  echo "${_mres:-unset}"
}

cmd_summary() {
  init_conf
  cap=$(read_num /sys/class/power_supply/battery/capacity)
  temp_c=$(awk -v t="$(read_num /sys/class/power_supply/battery/temp)" 'BEGIN {printf "%.1f", t/10}')
  ma=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
  echo "电量: ${cap}% ($(read_str /sys/class/power_supply/battery/status)) | 温度: ${temp_c}°C | 可用运存: ${ma} MB (0 ZRAM)"
  echo "物理插线: $(is_cable_attached) | 硬件停充: $(is_charge_paused_hw) | 后端: ${CHARGE_BACKEND}->$(resolve_charge_backend "$CHARGE_BACKEND" limit)"
  echo "上限: ${CHARGE_LIMIT}% | 高温停充: ${THERMAL_BYPASS_TEMP}°C | PI锁温: ${THERMAL_TARGET_TEMP}°C | 睡眠窗: ${SLEEP_CHARGE_WIN} | 生效限流: $(read_active_slow_ma)mA | 临时充满: ${OVERRIDE_FULL}"
  echo "守护进程: $(daemon_health_line)"
}

cmd_ram_boost() {
  before=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
  am kill-all >/dev/null 2>&1
  [ -w /proc/sys/vm/compact_memory ] && echo 1 > /proc/sys/vm/compact_memory 2>/dev/null
  sync; [ -w /proc/sys/vm/drop_caches ] && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
  sleep 1
  after=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
  echo "✅ 0 ZRAM 物理运存整理完成（活跃Swap=$(count_swaps)）"
  echo "📊 整理前: ${before} MB -> 整理后: ${after} MB（净释放 $((after - before)) MB）"
}

cmd_ram_top() {
  echo "====== 物理内存大户 Top 12 (PSS) ======"
  awk '/^MemTotal:|^MemAvailable:|^MemFree:/ {printf "  %-14s %d MB\n", $1, $2/1024}' /proc/meminfo 2>/dev/null
  echo "  活跃 Swap: $(count_swaps) (坚持 0 ZRAM)"
  echo ""
  dumpsys meminfo 2>/dev/null | awk '/Total PSS by process:/{f=1;next} /^$/{if(f) exit} f{print}' | head -n 12
}

cmd_clean_dumps() {
  kb=0
  for d in /data/tombstones /data/anr /data/system/dropbox; do
    [ -d "$d" ] && { k=$(du -sk "$d" 2>/dev/null | awk '{print $1}'); kb=$((kb + ${k:-0})); rm -rf "$d"/* 2>/dev/null; }
  done
  echo "✅ 已清空崩溃转储 (tombstones/anr/dropbox)，释放约 $(awk -v k="$kb" 'BEGIN{printf "%.2f", k/1024}') MB。"
}

cmd_clean_ota() {
  kb=0
  for d in /data/ota_package /data/data/com.android.updater/cache; do
    [ -d "$d" ] && { k=$(du -sk "$d" 2>/dev/null | awk '{print $1}'); kb=$((kb + ${k:-0})); rm -rf "$d"/* 2>/dev/null; }
  done
  echo "✅ 已清理 OTA 更新缓存，释放约 $(awk -v k="$kb" 'BEGIN{printf "%.2f", k/1024}') MB。"
}

cmd_wifi_refresh() {
  ndc resolver flushdefaultif >/dev/null 2>&1 || true
  ip neigh flush all >/dev/null 2>&1 || true
  echo "✅ 已刷新默认网络接口 DNS 缓存与邻居表（不踢代理）。"
}

cmd_hw_probe() {
  echo "====== SM8475 (骁龙 8+ Gen 1) 硬件透视卡 ======"
  echo "【1. CPU 4+3+1 实时频率】"
  for c in 0 4 7; do
    cur=$(( $(read_num "/sys/devices/system/cpu/cpu${c}/cpufreq/scaling_cur_freq") / 1000 ))
    max=$(( $(read_num "/sys/devices/system/cpu/cpu${c}/cpufreq/scaling_max_freq") / 1000 ))
    gov=$(read_str "/sys/devices/system/cpu/cpu${c}/cpufreq/scaling_governor")
    case "$c" in 0) l="小核(0-3)" ;; 4) l="大核(4-6)" ;; 7) l="超大核(7)" ;; esac
    echo "  • ${l}: ${cur}/${max} MHz [${gov}]"
  done
  echo ""
  echo "【2. GPU 与 mok 状态】"
  mok_st="未启用"; is_module_active "mok" && mok_st="⚠️ 启用中"
  echo "  • Adreno 730: $(read_num /sys/class/kgsl/kgsl-3d0/clock_mhz) MHz | 功耗档位: $(read_str /sys/class/kgsl/kgsl-3d0/min_pwrlevel)/$(read_str /sys/class/kgsl/kgsl-3d0/default_pwrlevel)/$(read_str /sys/class/kgsl/kgsl-3d0/max_pwrlevel) | mok: ${mok_st}"
  echo ""
  echo "【3. 电池与快充握手】"
  bt=$(awk -v t="$(read_num /sys/class/power_supply/battery/temp)" 'BEGIN{printf "%.1f", t/10}')
  echo "  • 温度: ${bt}°C | 握手: $(read_str /sys/class/qcom-battery/real_type) | Type-C: $(read_str /sys/class/qcom-battery/typec_mode)"
  echo "  • 电流: $(read_num /sys/class/power_supply/battery/current_now) uA | 电压: $(read_num /sys/class/power_supply/battery/voltage_now) uV"
  echo "  • 慢充节点: $(probe_slow_charge_node)"
  echo "  • 视觉档位: $(getprop persist.sys.advanced_visual_release 2>/dev/null) | 活跃Swap: $(count_swaps)"
}

cmd_list_apps() {
  lf="$GAME_PKGS_FILE"; [ "$1" = "art" ] && lf="$ART_PKGS_FILE"
  sel=""; [ -f "$lf" ] && sel=$(grep -vE '^[[:space:]]*(#|$)' "$lf" | tr '\n' '|')
  pm list packages -3 2>/dev/null | sed 's/^package://' | sort | while IFS= read -r pkg; do
    [ -z "$pkg" ] && continue
    case "|${sel}" in *"|${pkg}|"*) echo "1|${pkg}" ;; *) echo "0|${pkg}" ;; esac
  done
}

cmd_save_pkg_list() {
  tf="$1"; csv="$2"; tmp="${tf}.tmp.$$"; : > "$tmp"
  old_ifs="$IFS"; IFS=','
  if [ "$csv" != "__EMPTY__" ]; then for p in $csv; do c=$(printf '%s' "$p" | tr -cd 'a-zA-Z0-9._-'); [ -n "$c" ] && echo "$c" >> "$tmp"; done; fi
  IFS="$old_ifs"; mv -f "$tmp" "$tf"
  echo "OK: 已保存 $(wc -l < "$tf" 2>/dev/null | tr -dc '0-9') 个应用"
}

cmd_apply_profile() {
  init_conf; _prev_ref="$REFRESH_MODE"; note=""; is_module_active "Frosty" && note="（已自动避让 Frosty）"
  [ "$HAPTIC_MODE" = "off" ] && note="${note}（保留全关震动）"
  case "$1" in
    daily) CHARGE_LIMIT=80; THERMAL_BYPASS_TEMP=38; GAME_BYPASS=0; BYPASS_FORCE=0; OVERRIDE_FULL=0; LOW_BAT_GUARD=1; REFRESH_MODE=keep
      [ "$HAPTIC_MODE" != "off" ] && { apply_haptic crisp && HAPTIC_MODE=crisp; }
      save_conf; apply_charge_policy_now
      case "$_prev_ref" in 60|120) apply_refresh auto ;; esac
      echo "✅ 已切【日常均衡】：80%上限+38℃停充+低电护航${note}" ;;
    powersave) CHARGE_LIMIT=80; THERMAL_BYPASS_TEMP=38; GAME_BYPASS=0; BYPASS_FORCE=0; OVERRIDE_FULL=0; LOW_BAT_GUARD=1; REFRESH_MODE=60
      [ "$HAPTIC_MODE" != "off" ] && { apply_haptic soft && HAPTIC_MODE=soft; }
      save_conf; apply_charge_policy_now; apply_refresh 60; cmd_ram_boost >/dev/null 2>&1
      echo "✅ 已切【极致省电】：60Hz+80%上限+低电护航+物理运存整理${note}" ;;
    gaming) THERMAL_BYPASS_TEMP=38; GAME_BYPASS=1; OVERRIDE_FULL=0; REFRESH_MODE=120
      [ "$HAPTIC_MODE" != "off" ] && { apply_haptic strong && HAPTIC_MODE=strong; }
      save_conf; apply_charge_policy_now; apply_refresh 120; cmd_ram_boost >/dev/null 2>&1
      echo "✅ 已切【游戏控充】：120Hz+38℃高温停充+游戏停充+清运存${note}" ;;
    *) echo "ERR: 未知档案"; return 1 ;;
  esac
}

cmd_snapshot_env() {
  init_conf; ts=$(date +"%Y%m%d_%H%M%S" 2>/dev/null || echo "latest")
  out_dir=$(resolve_download_dir); out_file="${out_dir}/k50u_env_snapshot_${ts}.txt"
  cp -f "$CONF_FILE" "$BACKUP_CONF_FILE" 2>/dev/null
  {
    echo "=== Redmi K50U 环境清单快照 ($ts) ==="
    echo "--- 工具箱配置 ---"; cat "$CONF_FILE" 2>/dev/null
    echo "--- BootFix 任务 ---"; [ -f "$BOOTFIX_TASKS" ] && cat "$BOOTFIX_TASKS" || echo "(无)"
    echo "--- KSU 模块 ---"
    for md in /data/adb/modules/*; do
      [ -d "$md" ] || continue; st="ENABLED"; [ -f "$md/disable" ] && st="DISABLED"
      echo "  [$st] ${md##*/}"
    done
    echo "--- 第三方应用 ---"; pm list packages -3 2>/dev/null | sed 's/^package://' | sort
  } > "$out_file" 2>&1
  bundle_file="${out_dir}/k50u_toolbox_bundle.tar.gz"
  _bfiles=""
  for _bf in config.conf game_pkgs.list art_pkgs.list; do
    [ -f "$CONF_DIR/$_bf" ] && _bfiles="${_bfiles} $_bf"
  done
  if [ -n "$_bfiles" ]; then
    (cd "$CONF_DIR" && tar -czf "${bundle_file}.tmp.$$" $_bfiles 2>/dev/null) && mv -f "${bundle_file}.tmp.$$" "$bundle_file" 2>/dev/null && chmod 0664 "$bundle_file" 2>/dev/null || rm -f "${bundle_file}.tmp.$$" 2>/dev/null
  fi
  if [ -s "$out_file" ]; then
    chmod 0664 "$out_file" 2>/dev/null
    echo "✅ 环境快照与配置备份完成！"
    echo "📄 快照：${out_file} ($(ls -lh "$out_file" 2>/dev/null | awk '{print $5}'))"
    [ -s "$bundle_file" ] && echo "📦 跨刷机便携包：${bundle_file}（含配置+游戏/ART名单，不含可执行任务）"
  else
    echo "❌ 写入失败 (${out_dir})"
  fi
}

cmd_restore_cfg() {
  if [ -f "$BACKUP_CONF_FILE" ]; then
    _got_rlk=0; acquire_conf_lock && _got_rlk=1
    _rtmp="${CONF_FILE}.tmp.$$"
    cp -f "$BACKUP_CONF_FILE" "$_rtmp" 2>/dev/null && [ -s "$_rtmp" ] && mv -f "$_rtmp" "$CONF_FILE" 2>/dev/null || rm -f "$_rtmp" 2>/dev/null
    [ "$_got_rlk" = "1" ] && release_conf_lock
    init_conf
    save_conf
    apply_charge_policy_now
    if [ "$HAPTIC_MODE" != "keep" ] || [ -f "$VIB_BACKUP_FILE" ]; then apply_haptic "$HAPTIC_MODE" || echo "⚠️ 震动策略重放失败，已保留原快照"; fi
    echo "✅ 已从本机快照恢复配置并重新应用控充与震动策略。"
    return 0
  fi
  _bfound=""
  for _bd in "/storage/emulated/0/Download" "/data/media/0/Download" "/data/local/tmp"; do
    [ -s "${_bd}/k50u_toolbox_bundle.tar.gz" ] && { _bfound="${_bd}/k50u_toolbox_bundle.tar.gz"; break; }
  done
  if [ -n "$_bfound" ]; then
    _stmp="$CONF_DIR/.bundle_import.$$"
    mkdir -p "$_stmp" 2>/dev/null
    _listf="$_stmp/.tarlist"
    tar -tzf "$_bfound" > "$_listf" 2>/dev/null
    _bad=0; _ecnt=0
    while IFS= read -r _ent || [ -n "$_ent" ]; do
      _ecnt=$((_ecnt + 1))
      case "$_ent" in
        config.conf|./config.conf|game_pkgs.list|./game_pkgs.list|art_pkgs.list|./art_pkgs.list) ;;
        *) _bad=1; break ;;
      esac
    done < "$_listf"
    rm -f "$_listf" 2>/dev/null
    if [ "$_bad" = "1" ] || [ "$_ecnt" -eq 0 ]; then
      rm -rf "$_stmp" 2>/dev/null
      echo "❌ 便携包校验失败（含未授权或异常条目），已拒绝导入。" >&2; return 1
    fi
    if tar -xzf "$_bfound" -C "$_stmp" 2>/dev/null && [ -f "$_stmp/config.conf" ] && [ ! -L "$_stmp/config.conf" ]; then
      tr -d '\r' < "$_stmp/config.conf" | grep -E '^(BOOTANIM_ENABLE|CHARGE_LIMIT|CHARGE_BACKEND|THERMAL_GUARD|THERMAL_BYPASS_TEMP|GAME_BYPASS|BYPASS_FORCE|BYPASS_NOTIFY|SLOW_CHARGE_MA|OVERRIDE_FULL|ACTION_MODE|LOW_BAT_GUARD|BOOTFIX_ENABLE|REFRESH_MODE|ANIM_SCALE|HAPTIC_MODE|IOS_SOUND|CUSTOM_EMOJI|HYPER_BLUR|TCP_CC|TCP_TUNE|IO_SCHED|WIFI_NOSLEEP|DNS_MODE|DOZE_MODE|LOGD_SILENCE|WQ_POWER_EFF|TELEMETRY_KILL|GMS_DOZE|ADBLOCK_HOSTS|STEP_THERMAL_LIMIT|THERMAL_TARGET_TEMP|SLEEP_CHARGE_WIN)=[A-Za-z0-9._-]+$' > "$_stmp/config.clean" 2>/dev/null
      if [ ! -s "$_stmp/config.clean" ]; then
        rm -rf "$_stmp" 2>/dev/null
        echo "❌ 便携包配置格式异常，已拒绝导入。" >&2; return 1
      fi
      _got_blk=0; acquire_conf_lock && _got_blk=1
      mv -f "$_stmp/config.clean" "$CONF_FILE" 2>/dev/null
      [ "$_got_blk" = "1" ] && release_conf_lock
      for _bf in game_pkgs.list art_pkgs.list; do
        if [ -f "$_stmp/$_bf" ] && [ ! -L "$_stmp/$_bf" ]; then
          tr -d '\r' < "$_stmp/$_bf" | grep -E '^[a-zA-Z0-9._-]+$' > "${CONF_DIR}/${_bf}.tmp.$$" 2>/dev/null && mv -f "${CONF_DIR}/${_bf}.tmp.$$" "$CONF_DIR/$_bf" 2>/dev/null || rm -f "${CONF_DIR}/${_bf}.tmp.$$" 2>/dev/null
        fi
      done
      rm -rf "$_stmp" 2>/dev/null
      init_conf
      save_conf
      apply_charge_policy_now
      if [ "$HAPTIC_MODE" != "keep" ] || [ -f "$VIB_BACKUP_FILE" ]; then apply_haptic "$HAPTIC_MODE" || echo "⚠️ 震动策略重放失败，已保留原快照"; fi
      echo "✅ 已通过白名单安全清洗并从便携包导入配置与名单（${_bfound}）。"
      return 0
    fi
    rm -rf "$_stmp" 2>/dev/null
    echo "❌ 便携包解压失败：${_bfound}" >&2; return 1
  fi
  echo "⚠️ 暂无备份，请先点「环境清单快照」（可同步生成跨双清便携包）。"
}

cmd_restore_all() {
  init_conf
  _notes=""
  if ! is_native_daemon_alive; then
    apply_slow_charge_ma 0 >/dev/null 2>&1
    resume_all_charging
  fi
  if [ -s "$VIB_BACKUP_FILE" ]; then
    apply_haptic keep || _notes="${_notes}\n  ⚠️ 震动快照还原未完全成功，已保留原备份文件"
  fi
  [ "$REFRESH_MODE" != "keep" ] && apply_refresh auto
  [ "$ANIM_SCALE" != "keep" ] && apply_anim 1.0
  [ "$WIFI_NOSLEEP" = "1" ] && apply_wifi_nosleep 0
  [ "$DNS_MODE" != "keep" ] && apply_dns_mode keep
  [ "$TCP_TUNE" = "1" ] && apply_tcp_tune 0
  if [ "$TELEMETRY_KILL" = "1" ] || [ -f "$DISABLED_PKGS_FILE" ]; then
    apply_telemetry_kill 0
  fi
  if ! is_module_active "Frosty"; then
    [ "$GMS_DOZE" = "1" ] && apply_gms_doze 0
    [ "$DOZE_MODE" != "keep" ] && apply_doze_mode keep
    [ "$LOGD_SILENCE" = "1" ] && apply_logd_silence 0
    [ "$WQ_POWER_EFF" = "1" ] && apply_wq_eff 0
  fi
  if [ -n "$MODDIR" ] && [ "$MODDIR" != "/" ]; then
    rm -f "$MODDIR/system/etc/hosts" "$MODDIR/system.prop" "$MODDIR/system/product/etc/sysconfig/google.xml" 2>/dev/null
    rmdir "$MODDIR/system/etc" "$MODDIR/system/product/etc/sysconfig" 2>/dev/null || true
  fi

  CHARGE_LIMIT=0; CHARGE_BACKEND=auto; THERMAL_GUARD=0; THERMAL_BYPASS_TEMP=0
  GAME_BYPASS=0; BYPASS_FORCE=0; BYPASS_NOTIFY=0; SLOW_CHARGE_MA=0
  OVERRIDE_FULL=0; LOW_BAT_GUARD=0; REFRESH_MODE=keep; ANIM_SCALE=keep
  [ ! -s "$VIB_BACKUP_FILE" ] && HAPTIC_MODE=keep
  HYPER_BLUR=0; TCP_CC=keep; TCP_TUNE=0; IO_SCHED=keep; WIFI_NOSLEEP=0
  DNS_MODE=keep; DOZE_MODE=keep; LOGD_SILENCE=0; WQ_POWER_EFF=0
  TELEMETRY_KILL=0; GMS_DOZE=0; ADBLOCK_HOSTS=0; STEP_THERMAL_LIMIT=0; THERMAL_TARGET_TEMP=0; SLEEP_CHARGE_WIN=off
  if ! is_native_daemon_alive; then
    rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null
  fi
  save_conf
  is_native_daemon_alive && notify_native_daemon
  echo "✅ 已完成主力机一键零侵入复位（全部优化/控充/震动/遥测已归零还原）。"
  echo "• 已保留：开机动画、18 组音效、BootFix 任务与 0 ZRAM/视觉档位 6 红线。"
  [ -n "$_notes" ] && printf '%b\n' "$_notes"
  return 0
}

cmd_wakelocks() {
  echo "====== 熄屏唤醒源排行 (只读) ======"
  dumpsys batterystats --charged 2>/dev/null | grep -E "Time on battery:|Screen off:|Discharge:|Screen off discharge:" | head -n 6 | sed 's/^[[:space:]]*/  /'
  echo ""; echo "【Kernel Wake Locks】"
  dumpsys batterystats --charged 2>/dev/null | awk '/All kernel wake locks:/{f=1;next} /^$/{f=0} f' | head -n 10
  echo ""; echo "【Partial Wake Locks】"
  dumpsys batterystats --charged 2>/dev/null | awk '/All partial wake locks:/{f=1;next} /^$/{f=0} f' | head -n 10
}

cmd_probe_charge() {
  init_conf
  echo "=== 红米 K50U 充电底层探针 v3.7.3 ==="
  echo "状态: $(read_str /sys/class/power_supply/battery/status) | 电量: $(read_num /sys/class/power_supply/battery/capacity)% | 电流: $(read_num /sys/class/power_supply/battery/current_now) uA"
  echo "物理插线=$(is_cable_attached) | 硬件停充=$(is_charge_paused_hw) | 可用后端: $(list_charge_backends) | 慢充节点: $(probe_slow_charge_node)"
  _mi_p=$(read_miui_chg_setting cb_always_charge_protect)
  _mi_s=$(read_miui_chg_setting cb_intellect_charge_protect)
  echo "原厂控充开关: 电池保护=${_mi_p} | 智能充电=${_mi_s}"
  if [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && { [ "$_mi_p" = "1" ] || [ "$_mi_s" = "1" ]; }; then
    echo "⚠️ 双投票提醒：系统原厂充电保护与本模块 ${CHARGE_LIMIT}% 上限同时开启，建议在系统设置中关闭原厂保护。"
  fi
  for n in /sys/class/power_supply/usb/present /sys/class/power_supply/usb/online /sys/class/qcom-battery/typec_mode /sys/class/qcom-battery/real_type /sys/class/qcom-battery/input_suspend /sys/class/qcom-battery/night_charging /sys/class/qcom-battery/bypass_charging_enable; do
    [ -e "$n" ] && echo "  $n = $(read_str "$n")"
  done
  return 0
}

cmd_test_charge() {
  init_conf
  echo "=== 控充 3 秒无损实测 ==="
  [ "$(is_cable_attached)" = "0" ] && { echo "⚠️ 请先插上充电线再测试！"; return 0; }
  be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")
  [ "$be" = "none" ] && { echo "❌ 当前内核无可用硬件控充节点"; return 1; }
  echo "$$" > "$CHARGE_TEST_LOCK"
  trap 'rm -f "$CHARGE_TEST_LOCK" 2>/dev/null' EXIT
  trap 'rm -f "$CHARGE_TEST_LOCK" 2>/dev/null; apply_charge_policy_now >/dev/null 2>&1; exit 1' INT TERM HUP
  sleep 1
  echo "后端: $be | 测前: status=$(read_str /sys/class/power_supply/battery/status), curr=$(read_num /sys/class/power_supply/battery/current_now) uA"
  if pause_charging_with "$be"; then
    sleep 3
    _tc_st=$(read_str /sys/class/power_supply/battery/status)
    _tc_c=$(read_num /sys/class/power_supply/battery/current_now)
    _tc_ca=$(is_cable_attached)
    _tc_ph=$(is_charge_paused_hw)
    echo "停充3秒后: status=${_tc_st}, curr=${_tc_c} uA, cable=${_tc_ca}, paused=${_tc_ph}"
    _abs_c="$_tc_c"; [ "$_abs_c" -lt 0 ] && _abs_c=$((-_abs_c))
    _tc_v=$(read_num /sys/class/power_supply/battery/voltage_now)
    [ "$_tc_v" -lt 0 ] && _tc_v=$((-_tc_v))
    if [ "$_tc_v" -gt 100000 ] || [ "$_abs_c" -gt 20000 ]; then
      _tc_ma=$((_abs_c / 1000))
    else
      _tc_ma="$_abs_c"
    fi
    if [ "$_tc_ph" = "1" ]; then
      if [ "$_tc_ma" -le 50 ]; then
        echo "💡 判别：真旁路直供（电池近零电流 ~${_tc_ma}mA，充电器直供整机不耗电池）"
      else
        echo "💡 判别：纯输入断充（当前电池供电 ~${_tc_ma}mA；≤15% 自动放行防关机，也可切「夜间停充」后端对比）"
      fi
    fi
  else
    echo "❌ 写入 $be 失败"
  fi
  rm -f "$CHARGE_TEST_LOCK"
  trap - EXIT INT TERM HUP
  apply_charge_policy_now; sleep 1
  echo "恢复后: status=$(read_str /sys/class/power_supply/battery/status), curr=$(read_num /sys/class/power_supply/battery/current_now) uA"
}

cmd_audit_system() {
  set -- $(count_ksu_modules)
  echo "====== K50U 全机深度审计 v3.7.3 (${2:-0}/${1:-0} 启用) ======"
  echo "系统: $(getprop ro.build.version.incremental) / Android $(getprop ro.build.version.release) | 视觉档位: $(getprop persist.sys.advanced_visual_release) | Swap: $(count_swaps)"
  echo "守护: $(daemon_health_line)"
  _mi_p=$(read_miui_chg_setting cb_always_charge_protect)
  _mi_s=$(read_miui_chg_setting cb_intellect_charge_protect)
  if [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && { [ "$_mi_p" = "1" ] || [ "$_mi_s" = "1" ]; }; then
    echo "  ⚠️ 澎湃原厂充电保护 (${_mi_p}/${_mi_s}) 与本模块上限 (${CHARGE_LIMIT}%) 双投票冲突，建议关闭原厂保护"
  fi
  is_module_active "Frosty" && echo "  • Frosty 启用 -> 自动避让 Doze/GMS/logd"
  is_module_active "YH_hosts" && echo "  • YH_hosts 启用 -> 自动避让 Hosts"
  is_module_active "scene_swap_controller" && echo "  ⚠️ scene_swap_controller 仍启用（与 0 ZRAM 互搏，建议禁用）"
  is_module_active "mok" && echo "  ℹ️ mok 仍启用（如未做 GPU 降压建议禁用）"
  for lm in zz_bootfix zz_doze_unwl apple_ios_bootanim_k50u zz_bootanim; do
    is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.7.3 已吸收，建议禁用）"
  done
  echo ""
  echo "【资产 MD5 / SELinux 校验】"
  if [ -f "$MODDIR/system/product/media/bootanimation.zip" ]; then
    bm1=$(md5sum /product/media/bootanimation.zip 2>/dev/null | awk '{print $1}')
    bm2=$(md5sum "$MODDIR/system/product/media/bootanimation.zip" 2>/dev/null | awk '{print $1}')
    [ -n "$bm1" ] && [ "$bm1" = "$bm2" ] && echo "  ✅ 开机动画 MD5 一致 ($(ls -Z /product/media/bootanimation.zip 2>/dev/null | awk '{print $1}'))" || echo "  ⏳ 开机动画待重启生效"
  fi
  ok_cnt=0; tot_cnt=0
  for mf in "$MODDIR/system/product/media/audio/ui"/*.ogg; do
    [ -f "$mf" ] || continue; bn="${mf##*/}"; tot_cnt=$((tot_cnt + 1))
    m1=$(md5sum "/product/media/audio/ui/$bn" 2>/dev/null | awk '{print $1}')
    m2=$(md5sum "$mf" 2>/dev/null | awk '{print $1}')
    [ -n "$m1" ] && [ "$m1" = "$m2" ] && ok_cnt=$((ok_cnt + 1))
  done
  echo "  • 音效 MD5 一致: ${ok_cnt}/${tot_cnt}（Lock标签: $(ls -Z /product/media/audio/ui/Lock.ogg 2>/dev/null | awk '{print $1}')）"
  [ -f "$MODDIR/system/product/etc/sysconfig/google.xml" ] && echo "  • google.xml 标签: $(ls -Z /product/etc/sysconfig/google.xml 2>/dev/null | awk '{print $1}')"
  return 0
}

cmd_export_log() {
  init_conf; ts=$(date +"%Y%m%d_%H%M%S" 2>/dev/null || echo "latest")
  out_dir=$(resolve_download_dir)
  out_file="${out_dir}/k50u_diag_${ts}.txt"
  latest_file="${out_dir}/k50u_diag_latest.txt"
  {
    echo "=== K50U 果味一体套件 v3.7.3 全量诊断日志 ($(date 2>/dev/null)) ==="
    echo ""; cmd_audit_system
    echo ""; cmd_hw_probe
    echo ""; cmd_probe_charge
    echo ""; cmd_ram_top
    echo ""; cmd_wakelocks
    echo ""; cmd_view_bootfix
    echo ""; echo "=== config.conf ==="; cat "$CONF_FILE" 2>/dev/null
    echo ""; echo "=== status JSON ==="; cmd_status
  } > "$out_file" 2>&1
  if [ -s "$out_file" ]; then
    cp -f "$out_file" "$latest_file" 2>/dev/null
    chmod 0664 "$out_file" "$latest_file" 2>/dev/null
    sz=$(ls -lh "$out_file" 2>/dev/null | awk '{print $5}')
    echo "✅ 诊断日志已导出并校验非空！"
    echo "📄 实际路径：${out_file} (${sz})"
    echo "📄 最新副本：${latest_file}"
  else
    echo "❌ 导出失败（文件为空），请检查目录权限：${out_dir}"; return 1
  fi
}

cmd_scan_ads() {
  total_kb=0; dirs_found=0; list_out=""
  for BASE in "/storage/emulated/0/Android/data" "/data/media/0/Android/data"; do [ -d "$BASE" ] && break; done
  if [ -d "$BASE" ]; then
    for appdir in "$BASE"/*; do
      [ -d "$appdir/cache" ] || continue; pkg="${appdir##*/}"
      for sub in splash splash_ad splashAd adcache ad_cache ads pangle gdt csj mbridge tt_ad; do
        target="$appdir/cache/$sub"
        if [ -d "$target" ]; then
          kb=$(du -sk "$target" 2>/dev/null | awk '{print $1}'); : "${kb:=0}"
          total_kb=$((total_kb + kb)); dirs_found=$((dirs_found + 1))
          [ "$dirs_found" -le 20 ] && list_out="${list_out}\n• ${pkg}/cache/${sub} (${kb} KB)"
        fi
      done
    done
  fi
  mb=$(awk -v k="$total_kb" 'BEGIN {printf "%.2f", k/1024}')
  if [ "$dirs_found" -eq 0 ]; then
    echo "FOUND=0"; echo "未扫描到任何开屏广告缓存目录，手机很干净！"
  else
    echo "FOUND=${dirs_found}"; echo "发现 ${dirs_found} 个广告缓存目录（约 ${mb} MB）："
    printf '%b\n' "$list_out"
  fi
}

init_conf
ACTION="$1"; ARG="$2"
case "$ACTION" in
  status) cmd_status ;;
  summary) cmd_summary ;;
  wakelocks) cmd_wakelocks ;;
  probe_charge) cmd_probe_charge ;;
  test_charge) cmd_test_charge ;;
  audit_system|audit_v2) cmd_audit_system ;;
  export_log) cmd_export_log ;;
  scan_ads) cmd_scan_ads ;;
  ram_boost) cmd_ram_boost ;;
  ram_top) cmd_ram_top ;;
  clean_dumps) cmd_clean_dumps ;;
  clean_ota) cmd_clean_ota ;;
  wifi_refresh) cmd_wifi_refresh ;;
  hw_probe) cmd_hw_probe ;;
  fix_charge_sound) cmd_fix_charge_sound ;;
  run_bootfix) cmd_run_bootfix ;;
  view_bootfix) cmd_view_bootfix ;;
  list_apps) cmd_list_apps "$ARG" ;;
  save_game_pkgs) cmd_save_pkg_list "$GAME_PKGS_FILE" "$ARG"; is_native_daemon_alive && notify_native_daemon ;;
  save_art_pkgs) cmd_save_pkg_list "$ART_PKGS_FILE" "$ARG" ;;
  apply_profile) cmd_apply_profile "$ARG" ;;
  snapshot_env|backup_cfg) cmd_snapshot_env ;;
  restore_cfg) cmd_restore_cfg ;;
  restore_all) cmd_restore_all ;;
  _apply_refresh_raw) apply_refresh "$ARG" ;;
  set_bootfix_enable)
    case "$ARG" in 0|1) BOOTFIX_ENABLE="$ARG"; save_conf; echo "OK: 开机自愈已更新 ($ARG)" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_action_mode)
    case "$ARG" in lock|ram_boost|toggle_override) ACTION_MODE="$ARG"; save_conf; echo "OK: 快捷按钮已设为 $ARG" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_thermal_bypass)
    case "$ARG" in 0|36|38|40|42) THERMAL_BYPASS_TEMP="$ARG"; save_conf; apply_charge_policy_now; echo "OK: 高温自动旁路已设为 ${ARG}℃" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_game_bypass)
    case "$ARG" in 0|1) GAME_BYPASS="$ARG"; save_conf; is_native_daemon_alive && notify_native_daemon; echo "OK: 游戏自动旁路已更新 ($ARG)" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_bypass_notify)
    case "$ARG" in 0|1) BYPASS_NOTIFY="$ARG"; save_conf; is_native_daemon_alive && notify_native_daemon; echo "OK: 旁路静默通知已更新 ($ARG)" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_slow_charge)
    case "$ARG" in
      0)
        if is_native_daemon_alive; then
          SLOW_CHARGE_MA=0; save_conf; notify_native_daemon
          [ "$(is_cable_attached)" = "1" ] && echo "OK: 已关闭手动限流（已交由 C 守护即时接管）" || echo "OK: 手动限流已关闭（当前未插线）"
          exit 0
        fi
        _old_sc="$SLOW_CHARGE_MA"
        SLOW_CHARGE_MA=0
        if [ "$(is_cable_attached)" = "1" ]; then
          _had_orig=0; [ -f "$CONF_DIR/.orig_charge_limit" ] && _had_orig=1
          _sc_cap=$(read_num /sys/class/power_supply/battery/capacity)
          _sc_temp=$(read_num /sys/class/power_supply/battery/temp)
          apply_smart_slow_charge 0 "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"
          _as_rc=$?
          if [ "$_as_rc" -eq 1 ]; then
            SLOW_CHARGE_MA="$_old_sc"
            echo "ERR: 限流状态还原失败，请检查内核节点权限" >&2; exit 1
          fi
          save_conf
          _eff=$(read_active_slow_ma)
          if [ "$_as_rc" -eq 2 ]; then
            echo "OK: 已关闭手动限流（原厂温控当前更严，自动让行）"
          elif [ "$_eff" -gt 0 ]; then
            echo "OK: 已关闭手动限流（当前仍由阶梯温控/睡眠窗维持 ${_eff}mA）"
          elif [ "$_had_orig" = "1" ]; then
            echo "OK: 手动限流已关闭并恢复原值"
          else
            echo "OK: 手动限流已关闭（节点未被模块改动，无需还原）"
          fi
        else
          save_conf; apply_charge_policy_now
          echo "OK: 手动限流已关闭（当前未插线）"
        fi ;;
      1000|1500|2000)
        _scn=$(probe_slow_charge_node)
        if [ -z "$_scn" ]; then
          echo "ERR: 当前内核无可用可写限流节点（如 usb/current_max 为只读 0444）" >&2; exit 1
        fi
        _ca=$(is_cable_attached)
        if is_native_daemon_alive; then
          SLOW_CHARGE_MA="$ARG"; save_conf; notify_native_daemon
          if [ "$_ca" = "1" ] && [ "$OVERRIDE_FULL" != "1" ]; then
            echo "OK: 限流慢充 ${ARG}mA 已提交至 C 守护即时生效"
          elif [ "$_ca" = "0" ]; then
            echo "OK: 已记录限流慢充 ${ARG}mA，插上充电器后即时生效"
          else
            echo "OK: 已记录限流慢充 ${ARG}mA（临时充满放行中，取消后生效）"
          fi
          exit 0
        fi
        if [ "$_ca" = "1" ] && [ "$OVERRIDE_FULL" != "1" ]; then
          _sc_cap=$(read_num /sys/class/power_supply/battery/capacity)
          _sc_temp=$(read_num /sys/class/power_supply/battery/temp)
          apply_smart_slow_charge "$ARG" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"
          _as_rc=$?
          if [ "$_as_rc" -eq 1 ]; then
            echo "ERR: 写入限流节点 (${_scn}) 失败，未修改配置" >&2; exit 1
          fi
          SLOW_CHARGE_MA="$ARG"; save_conf
          _eff=$(read_active_slow_ma)
          if [ "$_as_rc" -eq 2 ]; then
            echo "OK: 已记录限流慢充 ${ARG}mA（原厂温控当前更严，自动让行不反向抬高）"
          elif [ "$_sc_cap" -gt 0 ] && [ "$_sc_cap" -le 15 ]; then
            echo "OK: 已记录手动限流 ${ARG}mA（低电 ≤15% 应急豁免，充过 15% 后生效）"
          elif [ "$_eff" -gt 0 ] && [ "$_eff" -lt "$ARG" ]; then
            echo "OK: 已记录手动限流 ${ARG}mA（当前温控/睡眠窗更严，生效 ${_eff}mA）"
          else
            echo "OK: 限流慢充已生效 ${ARG}mA（节点 ${_scn}）"
          fi
        else
          SLOW_CHARGE_MA="$ARG"; save_conf
          if [ "$_ca" = "0" ]; then
            echo "OK: 已记录限流慢充 ${ARG}mA，插上充电器后生效（当前未插线）"
          else
            echo "OK: 已记录限流慢充 ${ARG}mA（临时充满放行中，取消后生效）"
          fi
        fi ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_thermal_target)
    case "$ARG" in
      0|36|37|38|39)
        if [ "$ARG" != "0" ] && [ -z "$(probe_slow_charge_node)" ]; then
          echo "ERR: 当前内核无可用可写电流节点，无法开启 PI 恒温闭环控流" >&2; exit 1
        fi
        THERMAL_TARGET_TEMP="$ARG"; STEP_THERMAL_LIMIT=0; save_conf; apply_charge_policy_now
        if [ "$ARG" = "0" ]; then
          echo "OK: PI 恒温闭环控流已关闭"
        elif [ "$(is_cable_attached)" = "1" ]; then
          echo "OK: PI 恒温闭环控流已锁定 ${ARG}℃（整数 PI + 温升斜率前馈）"
        else
          echo "OK: 已设 PI 目标温度 ${ARG}℃（插上充电器后自动接管）"
        fi ;;
      *) echo "ERR: 无效目标温度 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_step_thermal)
    case "$ARG" in
      0)
        THERMAL_TARGET_TEMP=0; STEP_THERMAL_LIMIT=0; save_conf; apply_charge_policy_now
        echo "OK: PI 恒温闭环控流已关闭" ;;
      1)
        if [ -z "$(probe_slow_charge_node)" ]; then
          echo "ERR: 当前内核无可用可写电流节点，无法开启恒温控流" >&2; exit 1
        fi
        THERMAL_TARGET_TEMP=38; STEP_THERMAL_LIMIT=0; save_conf; apply_charge_policy_now
        echo "OK: 已兼容升级并开启 PI 38℃ 恒温闭环控流" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  set_sleep_charge_win)
    case "$ARG" in
      off|2300_0630|2230_0700|0000_0600)
        if [ "$ARG" != "off" ] && [ -z "$(probe_slow_charge_node)" ]; then
          echo "ERR: 当前内核无可用可写电流节点，无法开启定时睡眠慢充" >&2; exit 1
        fi
        SLEEP_CHARGE_WIN="$ARG"; save_conf; apply_charge_policy_now
        if [ "$ARG" = "off" ]; then
          echo "OK: 定时睡眠慢充已关闭"
        else
          [ "$(is_cable_attached)" = "1" ] && echo "OK: 定时睡眠慢充已设为 $ARG（<80% 1.5A / ≥80% 1.0A，起床放行）" || echo "OK: 已记录定时睡眠慢充 $ARG（插线且进入时段后自动生效）"
        fi ;;
      *) echo "ERR: 无效时间窗 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_low_bat_guard)
    case "$ARG" in 0|1) LOW_BAT_GUARD="$ARG"; save_conf; is_native_daemon_alive && notify_native_daemon; echo "OK: 低电自动护航已更新 ($ARG)" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_haptic)
    case "$ARG" in
      keep)
        _had_vb=0; [ -f "$VIB_BACKUP_FILE" ] && _had_vb=1
        if [ "$_had_vb" = "1" ]; then
          if apply_haptic keep; then
            HAPTIC_MODE="keep"; save_conf
            echo "OK: 已无损还原修改前的系统震动设置"
          else
            echo "ERR: 震动快照还原失败，已保留原备份文件" >&2; exit 1
          fi
        else
          HAPTIC_MODE="keep"; save_conf
          echo "OK: 已交还系统管理（当前无震动修改快照）"
        fi ;;
      off)
        if apply_haptic off; then
          HAPTIC_MODE="off"; save_conf
          echo "OK: 已取消全机所有震动（含闹钟；切回「随系统」可无损还原）"
        else
          echo "ERR: 全关震动写入或快照校验失败，未修改配置" >&2; exit 1
        fi ;;
      soft|crisp|strong)
        if apply_haptic "$ARG"; then
          HAPTIC_MODE="$ARG"; save_conf
          echo "OK: 线性马达触感已设为 $ARG（切回「随系统」可无损还原）"
        else
          echo "ERR: 震动档位切换或基线还原失败，已保留原快照" >&2; exit 1
        fi ;;
      *) echo "ERR: 无效震动档位 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_wifi_nosleep)
    case "$ARG" in 0|1) WIFI_NOSLEEP="$ARG"; save_conf; apply_wifi_nosleep "$ARG"; echo "OK: Wi-Fi 防断流已更新 ($ARG)" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_dns)
    case "$ARG" in keep|off|alidns|dnspod|google) _prev="$DNS_MODE"; DNS_MODE="$ARG"; save_conf; { [ "$ARG" != "keep" ] || [ "$_prev" != "keep" ]; } && apply_dns_mode "$ARG"; echo "OK: 私人 DNS 已设为 $ARG" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_doze_mode)
    case "$ARG" in keep|light|deep) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" != "keep" ] && { echo "⚠️ Frosty 启用中，已自动避让"; exit 0; }
    DOZE_MODE="$ARG"; save_conf; apply_doze_mode "$ARG"; echo "OK: Doze 档位已设为 $ARG" ;;
  set_logd)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" = "1" ] && { echo "⚠️ Frosty 启用中，跳过 logd"; exit 0; }
    LOGD_SILENCE="$ARG"; save_conf; apply_logd_silence "$ARG"; echo "OK: 日志静默已更新" ;;
  set_wq_eff)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" = "1" ] && { echo "⚠️ Frosty 启用中，跳过工作队列"; exit 0; }
    WQ_POWER_EFF="$ARG"; save_conf; apply_wq_eff "$ARG"; echo "OK: 工作队列节能已更新" ;;
  set_telemetry_kill)
    case "$ARG" in 0|1) TELEMETRY_KILL="$ARG"; save_conf; apply_telemetry_kill "$ARG"; echo "OK: 小米广告遥测设置已更新" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_gms_doze)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "Frosty" && [ "$ARG" = "1" ] && { echo "⚠️ Frosty 启用中，已自动避让 GMS Doze"; exit 0; }
    GMS_DOZE="$ARG"; save_conf; apply_gms_doze "$ARG"; echo "OK: GMS Doze 已更新" ;;
  set_adblock_hosts)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    is_module_active "YH_hosts" && [ "$ARG" = "1" ] && { echo "⚠️ YH_hosts 启用中，已自动避让内置 Hosts"; exit 0; }
    ADBLOCK_HOSTS="$ARG"; save_conf; sync_adblock_hosts
    cf=$(detect_hosts_conflict)
    [ "$ARG" = "1" ] && [ -n "$cf" ] && echo "OK: Hosts 已就绪（⚠️ 检测到 $cf 启用中）" || echo "OK: Hosts 开关已更新（重启生效）" ;;
  set_bootanim)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    BOOTANIM_ENABLE="$ARG"; save_conf
    if [ "$ARG" = "1" ]; then
      mkdir -p "$MODDIR/system/product/media"
      [ -f "$MODDIR/assets/bootanimation.zip" ] && mv -f "$MODDIR/assets/bootanimation.zip" "$MODDIR/system/product/media/bootanimation.zip"
      chmod 0644 "$MODDIR/system/product/media/bootanimation.zip" 2>/dev/null
      chcon -R u:object_r:system_file:s0 "$MODDIR/system" 2>/dev/null
    else
      mkdir -p "$MODDIR/assets"
      [ -f "$MODDIR/system/product/media/bootanimation.zip" ] && mv -f "$MODDIR/system/product/media/bootanimation.zip" "$MODDIR/assets/bootanimation.zip"
    fi
    echo "OK: 开机动画已更新（重启生效）" ;;
  disable_legacy_bootanim)
    dis=""
    for lm in apple_ios_bootanim_k50u zz_bootanim zz_bootfix zz_doze_unwl; do
      is_module_active "$lm" && touch "/data/adb/modules/$lm/disable" 2>/dev/null && dis="${dis} ${lm}"
    done
    [ -n "$dis" ] && echo "已停用重复旧模块:${dis}，重启后由 v3.7.3 接管！" || echo "无重复启用的旧模块。" ;;
  set_charge_backend)
    case "$ARG" in
      auto)
        CHARGE_BACKEND="auto"; save_conf; apply_charge_policy_now; echo "OK: 后端已切为 auto" ;;
      bypass|night_charging|input_suspend|bat_suspend|charging_enabled|bat_chg_enabled)
        _av_be=$(list_charge_backends)
        case " $_av_be " in
          *" $ARG "*)
            CHARGE_BACKEND="$ARG"; save_conf; apply_charge_policy_now; echo "OK: 后端已切为 $ARG" ;;
          *)
            echo "ERR: 当前内核无「${ARG}」控充节点，未修改配置（可用：${_av_be:-无}）" >&2; exit 1 ;;
        esac ;;
      *) echo "ERR: 无效后端 ($ARG)" >&2; exit 1 ;;
    esac ;;
  set_charge_limit)
    case "$ARG" in 0|60|70|80|85|90) CHARGE_LIMIT="$ARG"; [ "$ARG" = "0" ] && OVERRIDE_FULL=0; save_conf; apply_charge_policy_now; echo "OK: 充电上限 ${ARG}%" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_thermal_guard)
    case "$ARG" in 0|1) THERMAL_GUARD="$ARG"; save_conf; apply_charge_policy_now; echo "OK: 42℃紧急保护已更新" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_bypass)
    case "$ARG" in
      1)
        if [ "$(is_cable_attached)" = "0" ]; then
          echo "ERR: 当前未插线，请先插上充电器再开启手动停充" >&2; exit 1
        fi
        _bcap=$(read_num /sys/class/power_supply/battery/capacity)
        if [ "$_bcap" -gt 0 ] && [ "$_bcap" -le 15 ]; then
          echo "ERR: 电量仅 ${_bcap}%（≤15% 防关机保护红线），已拒绝开启手动停充" >&2; exit 1
        fi
        _bbe=$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")
        if [ "$_bbe" = "none" ]; then
          echo "ERR: 当前内核无可用硬件控充节点" >&2; exit 1
        fi
        BYPASS_FORCE=1; OVERRIDE_FULL=0; save_conf; apply_charge_policy_now
        case "$_bbe" in
          bypass) echo "OK: 已开启硬件旁路直供 (${_bbe})" ;;
          night_charging) echo "OK: 已开启停充保护 (${_bbe})" ;;
          *) echo "OK: 已暂停充电（${_bbe} 输入断充，改用电池供电，电量会缓慢下降）" ;;
        esac ;;
      0)
        BYPASS_FORCE=0; save_conf; apply_charge_policy_now
        [ "$(is_cable_attached)" = "1" ] && echo "OK: 已恢复正常充电" || echo "OK: 已取消手动停充（当前未插线）" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  toggle_override)
    if [ "$OVERRIDE_FULL" = "1" ]; then
      OVERRIDE_FULL=0; save_conf; apply_charge_policy_now
      echo "🔒 已取消临时充满"
    else
      if [ "$(is_cable_attached)" = "0" ]; then
        echo "ERR: 当前未插线，请先插上充电器后再点「临时充满」" >&2; exit 1
      fi
      OVERRIDE_FULL=1; BYPASS_FORCE=0; save_conf; apply_charge_policy_now
      echo "🔓 已开启临时充满（拔线自动复位）"
    fi ;;
  set_refresh)
    case "$ARG" in keep|auto|60|120) _prev="$REFRESH_MODE"; REFRESH_MODE="$ARG"; save_conf; if [ "$ARG" = "keep" ]; then case "$_prev" in 60|120) apply_refresh auto ;; esac; else apply_refresh "$ARG"; fi; echo "OK: 刷新率已设为 $ARG" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_anim)
    case "$ARG" in keep|0.5|0.75|1.0|1.25|1.5) _prev="$ANIM_SCALE"; ANIM_SCALE="$ARG"; save_conf; if [ "$ARG" = "keep" ]; then [ "$_prev" != "keep" ] && apply_anim 1.0; else apply_anim "$ARG"; fi; echo "OK: 动画倍率已设为 $ARG" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_ios_sound)
    case "$ARG" in 0|1) IOS_SOUND="$ARG"; save_conf; sync_sound_mount; echo "OK: iOS 音效包已更新（重启生效）" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  sync_custom_sounds)
    sync_sound_mount; cnt=0; for cf in "$CUSTOM_SOUNDS"/*.ogg; do [ -f "$cf" ] && cnt=$((cnt + 1)); done
    echo "已同步内置 18 组音效 + 小米充电音别名 + ${cnt} 个外挂音源，重启生效。" ;;
  set_custom_emoji)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    if [ "$ARG" = "1" ]; then
      [ -f "$CUSTOM_EMOJI_FILE" ] || { echo "未找到文件！请把 NotoColorEmoji.ttf 放入 $CONF_DIR/custom_emoji/"; exit 0; }
      CUSTOM_EMOJI=1; save_conf; mkdir -p "$MODDIR/system/fonts"
      cp -f "$CUSTOM_EMOJI_FILE" "$MODDIR/system/fonts/NotoColorEmoji.ttf"
      chmod 0644 "$MODDIR/system/fonts/NotoColorEmoji.ttf"; chcon -R u:object_r:system_file:s0 "$MODDIR/system" 2>/dev/null
      echo "已挂载自定义 iOS Emoji，重启生效！"
    else
      CUSTOM_EMOJI=0; save_conf; rm -f "$MODDIR/system/fonts/NotoColorEmoji.ttf" 2>/dev/null; echo "已取消 Emoji 挂载。"
    fi ;;
  set_hyper_blur)
    case "$ARG" in 0|1) ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    HYPER_BLUR="$ARG"; save_conf
    if [ "$ARG" = "1" ]; then
      printf 'persist.sys.background_blur_supported=true\npersist.sys.background_blur_status_default=true\npersist.sys.background_blur_mode=0\n' > "$MODDIR/system.prop"
    else rm -f "$MODDIR/system.prop"; fi
    echo "OK: 高斯模糊开关已更新（重启生效）" ;;
  set_tcp_cc)
    case "$ARG" in ""|*[!a-zA-Z0-9_-]*) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    TCP_CC="$ARG"; save_conf; apply_tcp_cc "$ARG"; echo "OK: TCP 算法已更新" ;;
  set_tcp_tune)
    case "$ARG" in 0|1) TCP_TUNE="$ARG"; save_conf; apply_tcp_tune "$ARG"; echo "OK: TCP 低延迟已更新" ;; *) echo "ERR: 无效参数" >&2; exit 1 ;; esac ;;
  set_io_sched)
    case "$ARG" in ""|*[!a-zA-Z0-9_-]*) echo "ERR: 无效参数" >&2; exit 1 ;; esac
    IO_SCHED="$ARG"; save_conf; apply_io_sched "$ARG"; echo "OK: I/O 调度已切为 $ARG" ;;
  fstrim_ufs) command -v sm >/dev/null 2>&1 && sm fstrim >/dev/null 2>&1; command -v fstrim >/dev/null 2>&1 && fstrim -v /data 2>&1 || echo "✅ 已触发 UFS fstrim 整理。" ;;
  drop_caches)
    b=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo); sync; echo 3 > /proc/sys/vm/drop_caches 2>/dev/null; sleep 1
    a=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo); echo "✅ 已释放页缓存：${b} MB -> ${a} MB" ;;
  clean_ads)
    kb=0; dc=0
    for BASE in "/storage/emulated/0/Android/data" "/data/media/0/Android/data"; do [ -d "$BASE" ] && break; done
    if [ -d "$BASE" ]; then
      for appdir in "$BASE"/*; do
        [ -d "$appdir/cache" ] || continue
        for sub in splash splash_ad splashAd adcache ad_cache ads pangle gdt csj mbridge tt_ad; do
          t="$appdir/cache/$sub"; [ -d "$t" ] && { k=$(du -sk "$t" 2>/dev/null | awk '{print $1}'); kb=$((kb + ${k:-0})); rm -rf "$t" 2>/dev/null; dc=$((dc + 1)); }
        done
      done
    fi
    echo "✅ 已清理 ${dc} 个广告缓存目录，释放 $(awk -v k="$kb" 'BEGIN{printf "%.2f", k/1024}') MB。" ;;
  dexopt_hot|art_compile)
    echo "开始对已选高频应用执行 ART speed-profile 精准编译..."
    [ -s "$ART_PKGS_FILE" ] && priority=$(grep -vE '^[[:space:]]*(#|$)' "$ART_PKGS_FILE" | tr '\n' ' ') || priority="com.tencent.mm com.tencent.mobileqq tv.danmaku.bili com.coolapk.market com.android.systemui"
    cnt=0; dl=""
    for p in $priority; do
      pm path "$p" </dev/null >/dev/null 2>&1 && cmd package compile -m speed-profile "$p" </dev/null >/dev/null 2>&1 && { cnt=$((cnt + 1)); dl="${dl}\n  ✓ ${p}"; }
    done
    echo "✅ 已精准编译 ${cnt} 个应用："; printf '%b\n' "$dl" ;;
  reboot) svc power reboot 2>/dev/null || /system/bin/reboot ;;
  *) echo "Unknown command: $ACTION"; exit 1 ;;
esac
