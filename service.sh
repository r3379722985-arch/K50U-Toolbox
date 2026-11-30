#!/system/bin/sh
MODDIR="${0%/*}"
. "$MODDIR/scripts/charge_lib.sh"

CONF_DIR="/data/adb/apple_k50u_toolbox"
CONF_FILE="$CONF_DIR/config.conf"
TOOLBOX="$MODDIR/scripts/toolbox.sh"
GAME_PKGS_FILE="$CONF_DIR/game_pkgs.list"
PID_FILE="$CONF_DIR/daemon.pid"

mkdir -p "$CONF_DIR" 2>/dev/null
if [ -f "$PID_FILE" ]; then
  _oldp=$(cat "$PID_FILE" 2>/dev/null | tr -dc '0-9')
  if [ -n "$_oldp" ] && [ "$_oldp" != "$$" ] && kill -0 "$_oldp" 2>/dev/null; then
    if tr '\0' ' ' < "/proc/$_oldp/cmdline" 2>/dev/null | grep -qE "apple_k50u_toolbox/service\.sh|k50u_chgd"; then
      kill "$_oldp" 2>/dev/null
      sleep 1
      kill -0 "$_oldp" 2>/dev/null && kill -9 "$_oldp" 2>/dev/null
    fi
  fi
fi
echo "$$" > "$PID_FILE" 2>/dev/null
trap '[ "$(cat "$PID_FILE" 2>/dev/null)" = "$$" ] && rm -f "$PID_FILE" 2>/dev/null' EXIT
trap 'exit 0' INT TERM HUP

while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 2; done
sleep 10

[ -f "$CONF_FILE" ] && . "$CONF_FILE"
: "${BOOTFIX_ENABLE:=1}"
[ "$BOOTFIX_ENABLE" = "1" ] && [ -f "$CONF_DIR/bootfix_tasks.conf" ] && sh "$TOOLBOX" run_bootfix >/dev/null 2>&1
probe_slow_charge_node >/dev/null 2>&1

if [ -f "$CONF_FILE" ]; then
  . "$CONF_FILE"
  [ -n "$REFRESH_MODE" ] && [ "$REFRESH_MODE" != "keep" ] && sh "$TOOLBOX" set_refresh "$REFRESH_MODE" >/dev/null 2>&1
  [ -n "$ANIM_SCALE" ] && [ "$ANIM_SCALE" != "keep" ] && sh "$TOOLBOX" set_anim "$ANIM_SCALE" >/dev/null 2>&1
  [ -n "$HAPTIC_MODE" ] && [ "$HAPTIC_MODE" != "keep" ] && sh "$TOOLBOX" set_haptic "$HAPTIC_MODE" >/dev/null 2>&1
  [ -n "$TCP_CC" ] && [ "$TCP_CC" != "keep" ] && sh "$TOOLBOX" set_tcp_cc "$TCP_CC" >/dev/null 2>&1
  [ "$TCP_TUNE" = "1" ] && sh "$TOOLBOX" set_tcp_tune 1 >/dev/null 2>&1
  [ -n "$IO_SCHED" ] && [ "$IO_SCHED" != "keep" ] && sh "$TOOLBOX" set_io_sched "$IO_SCHED" >/dev/null 2>&1
  [ "$WIFI_NOSLEEP" = "1" ] && sh "$TOOLBOX" set_wifi_nosleep 1 >/dev/null 2>&1
  [ -n "$DNS_MODE" ] && [ "$DNS_MODE" != "keep" ] && sh "$TOOLBOX" set_dns "$DNS_MODE" >/dev/null 2>&1
  [ "$TELEMETRY_KILL" = "1" ] && setprop debug.atrace.tags.enableflags 0 2>/dev/null
  if ! is_module_active "Frosty"; then
    [ "$GMS_DOZE" = "1" ] && sh "$TOOLBOX" set_gms_doze 1 >/dev/null 2>&1
    [ -n "$DOZE_MODE" ] && [ "$DOZE_MODE" != "keep" ] && sh "$TOOLBOX" set_doze_mode "$DOZE_MODE" >/dev/null 2>&1
    [ "$LOGD_SILENCE" = "1" ] && sh "$TOOLBOX" set_logd 1 >/dev/null 2>&1
    [ "$WQ_POWER_EFF" = "1" ] && sh "$TOOLBOX" set_wq_eff 1 >/dev/null 2>&1
  fi
fi

post_bypass_notify() {
  [ "${BYPASS_NOTIFY:-0}" = "1" ] || return 0
  if [ "$1" = "1" ]; then
    cmd notification post -t "K50U 控充保护已介入" "k50u_bypass_tag" "$2" </dev/null >/dev/null 2>&1
  else
    cmd notification post -t "K50U 已恢复正常充电" "k50u_bypass_tag" "$2" </dev/null >/dev/null 2>&1
  fi
}

format_pause_desc() {
  _f_be="$1"; _f_ctx="$2"
  case "$_f_be" in
    bypass) echo "${_f_ctx}：硬件旁路直供 (${_f_be})" ;;
    night_charging) echo "${_f_ctx}：夜间停充保护 (${_f_be})" ;;
    *) echo "${_f_ctx}：暂停充电（${_f_be} 输入断充，改用电池供电，电量会下降）" ;;
  esac
}

is_game_foreground() {
  [ -s "$GAME_PKGS_FILE" ] || { echo 0; return; }
  top_win=$(dumpsys window </dev/null 2>/dev/null | grep -E "mCurrentFocus|mFocusedApp" | head -n 2)
  [ -z "$top_win" ] && { echo 0; return; }
  while IFS= read -r pkg || [ -n "$pkg" ]; do
    pkg=$(printf '%s' "$pkg" | tr -d '\r')
    case "$pkg" in ""|\#*) continue ;; esac
    case "$top_win" in *"$pkg"*) echo 1; return ;; esac
  done < "$GAME_PKGS_FILE"
  echo 0
}

# v3.7.2：C 守护是静态 musl 二进制，Android 无 /etc/localtime → localtime() 退化成 UTC，
# 必须显式导出 TZ，否则「睡眠充电窗口」会在本地白天误判命中（v3.7.1 实测 1A 降流）。
k50u_export_tz

# v3.7.2 单 PID 原地 exec 切换至纯 C 事件驱动守护；二进制缺失或不可执行时无缝回退纯 Shell 守护
NATIVE_CHGD="$MODDIR/bin/k50u_chgd"
if [ -x "$NATIVE_CHGD" ] && "$NATIVE_CHGD" --version >/dev/null 2>&1; then
  trap - EXIT INT TERM HUP
  exec "$NATIVE_CHGD" --conf-dir "$CONF_DIR" --toolbox "$TOOLBOX"
fi

PAUSED=0; PAUSE_CAUSE=""; UNPLUG_STREAK=0; LOW_BAT_ACTIVE=0; SAVED_REFRESH=""

while true; do
  if is_charge_test_locked; then
    sleep 2
    continue
  fi
  CHARGE_LIMIT=0; CHARGE_BACKEND=auto; THERMAL_GUARD=0; THERMAL_BYPASS_TEMP=0
  GAME_BYPASS=0; BYPASS_FORCE=0; BYPASS_NOTIFY=0; SLOW_CHARGE_MA=0
  OVERRIDE_FULL=0; LOW_BAT_GUARD=0; REFRESH_MODE=keep; STEP_THERMAL_LIMIT=0; THERMAL_TARGET_TEMP=0; SLEEP_CHARGE_WIN=off
  [ -f "$CONF_FILE" ] && . "$CONF_FILE"

  if [ "$(is_cable_attached)" = "0" ]; then
    UNPLUG_STREAK=$((UNPLUG_STREAK + 1))
    if [ "$UNPLUG_STREAK" -ge 2 ]; then
      changed=0
      [ "$OVERRIDE_FULL" = "1" ] && { atomic_set_conf_key "$CONF_FILE" "OVERRIDE_FULL" "0"; changed=1; }
      [ "$BYPASS_FORCE" = "1" ] && { atomic_set_conf_key "$CONF_FILE" "BYPASS_FORCE" "0"; changed=1; }
      if [ -f "$CONF_DIR/.sleep_slow_owned" ] || [ -f "$CONF_DIR/.step_therm_level" ] || [ -f "$CONF_DIR/.active_slow_ma" ]; then
        rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null
      fi
      [ -f "$CONF_DIR/.orig_charge_limit" ] && apply_slow_charge_ma 0 >/dev/null 2>&1
      if [ "$PAUSED" = "1" ] || [ "$changed" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ]; then
        resume_all_charging
        [ "$PAUSED" = "1" ] && post_bypass_notify 0 "已物理拔线，恢复默认充电策略"
        PAUSED=0; PAUSE_CAUSE=""
      fi
      if [ "$LOW_BAT_GUARD" = "1" ]; then
        cap=$(read_num /sys/class/power_supply/battery/capacity)
        if [ "$cap" -gt 0 ] && [ "$cap" -le 20 ] && [ "$LOW_BAT_ACTIVE" = "0" ]; then
          SAVED_REFRESH="$REFRESH_MODE"; sh "$TOOLBOX" _apply_refresh_raw 60 >/dev/null 2>&1; LOW_BAT_ACTIVE=1
        elif [ "$cap" -ge 25 ] && [ "$LOW_BAT_ACTIVE" = "1" ]; then
          [ -n "$SAVED_REFRESH" ] && [ "$SAVED_REFRESH" != "keep" ] && sh "$TOOLBOX" _apply_refresh_raw "$SAVED_REFRESH" >/dev/null 2>&1 || sh "$TOOLBOX" _apply_refresh_raw auto >/dev/null 2>&1
          LOW_BAT_ACTIVE=0
        fi
      elif [ "$LOW_BAT_ACTIVE" = "1" ]; then
        [ -n "$SAVED_REFRESH" ] && [ "$SAVED_REFRESH" != "keep" ] && sh "$TOOLBOX" _apply_refresh_raw "$SAVED_REFRESH" >/dev/null 2>&1 || sh "$TOOLBOX" _apply_refresh_raw auto >/dev/null 2>&1
        LOW_BAT_ACTIVE=0
      fi
      [ "$(is_screen_on)" = "0" ] && sleep 60 || sleep 20
    else
      sleep 3
    fi
    continue
  fi

  UNPLUG_STREAK=0
  if [ "$LOW_BAT_ACTIVE" = "1" ]; then
    [ -n "$SAVED_REFRESH" ] && [ "$SAVED_REFRESH" != "keep" ] && sh "$TOOLBOX" _apply_refresh_raw "$SAVED_REFRESH" >/dev/null 2>&1 || sh "$TOOLBOX" _apply_refresh_raw auto >/dev/null 2>&1
    LOW_BAT_ACTIVE=0
  fi

  cap=$(read_num /sys/class/power_supply/battery/capacity)
  temp=$(read_num /sys/class/power_supply/battery/temp)
  apply_smart_slow_charge "$SLOW_CHARGE_MA" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$cap" "$temp" "$OVERRIDE_FULL" "$THERMAL_TARGET_TEMP"

  # P36b: 插线低电 ≤ 15% 强制防关机红线（保留 43℃ 紧急电池安全温控）
  if [ "$cap" -gt 0 ] && [ "$cap" -le 15 ]; then
    if [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 430 ]; then
      be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit"); pause_charging_with "$be"
      [ "$PAUSED" = "0" ] && post_bypass_notify 1 "电池达到 43℃ 紧急温控暂停"; PAUSED=1; PAUSE_CAUSE="thermal"
    else
      [ "$BYPASS_FORCE" = "1" ] && atomic_set_conf_key "$CONF_FILE" "BYPASS_FORCE" "0"
      if [ "$PAUSED" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ]; then
        resume_all_charging
        post_bypass_notify 0 "电量仅 ${cap}%，触发防关机红线已放行充电"
        PAUSED=0; PAUSE_CAUSE=""
      fi
    fi
    sleep 10; continue
  fi

  if [ "$BYPASS_FORCE" = "1" ]; then
    be=$(resolve_charge_backend "$CHARGE_BACKEND" "bypass")
    pause_charging_with "$be"
    [ "$PAUSED" = "0" ] && post_bypass_notify 1 "$(format_pause_desc "$be" "手动停充")"
    PAUSED=1; PAUSE_CAUSE="force"; sleep 6; continue
  fi

  if [ "$OVERRIDE_FULL" = "1" ]; then
    if [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 430 ]; then
      be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit"); pause_charging_with "$be"
      [ "$PAUSED" = "0" ] && post_bypass_notify 1 "电池达到 43℃ 紧急温控暂停"; PAUSED=1; PAUSE_CAUSE="thermal"
    elif [ "$PAUSED" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ]; then
      resume_all_charging; [ "$PAUSED" = "1" ] && post_bypass_notify 0 "临时充满放行中"; PAUSED=0; PAUSE_CAUSE=""
    fi
    sleep 10; continue
  fi

  has_policy=0
  [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && has_policy=1
  [ "$THERMAL_GUARD" = "1" ] && has_policy=1
  [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && has_policy=1
  [ "$GAME_BYPASS" = "1" ] && has_policy=1

  if [ "$has_policy" = "1" ]; then
    scr_on=$(is_screen_on)
    need_pause=0; new_reason=""; purpose="limit"; new_cause=""
    if [ "$GAME_BYPASS" = "1" ] && [ "$scr_on" = "1" ] && [ "$(is_game_foreground)" = "1" ]; then
      need_pause=1; new_reason="前台游戏 (${cap}%)"; purpose="bypass"; new_cause="game"
    elif [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -ge $((THERMAL_BYPASS_TEMP * 10)) ]; then
      need_pause=1; new_reason="电池达到 ${THERMAL_BYPASS_TEMP}℃ 高温保护"; purpose="bypass"; new_cause="tb"
    elif [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 420 ]; then
      need_pause=1; new_reason="电池 ≥ 42℃ 紧急高温"; new_cause="thermal"
    elif [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -ge "$CHARGE_LIMIT" ]; then
      need_pause=1; new_reason="已达 ${CHARGE_LIMIT}% 充电上限"; new_cause="limit"
    fi

    if [ "$need_pause" = "1" ]; then
      be=$(resolve_charge_backend "$CHARGE_BACKEND" "$purpose")
      pause_charging_with "$be"
      [ "$PAUSED" = "0" ] && post_bypass_notify 1 "$(format_pause_desc "$be" "$new_reason")"
      PAUSED=1; PAUSE_CAUSE="$new_cause"
    elif [ "$PAUSED" = "1" ]; then
      can_resume=1
      case "$PAUSE_CAUSE" in
        limit)
          [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -gt $((CHARGE_LIMIT - 3)) ] && can_resume=0 ;;
        thermal)
          [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -gt 390 ] && can_resume=0 ;;
        tb)
          [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -gt $(( (THERMAL_BYPASS_TEMP - 2) * 10 )) ] && can_resume=0 ;;
        game|force|"")
          can_resume=1 ;;
      esac
      if [ "$can_resume" = "1" ]; then
        resume_all_charging; post_bypass_notify 0 "保护条件已解除，恢复正常充电"; PAUSED=0; PAUSE_CAUSE=""
      else
        _kp="limit"; [ "$PAUSE_CAUSE" = "tb" ] && _kp="bypass"
        pause_charging_with "$(resolve_charge_backend "$CHARGE_BACKEND" "$_kp")"
      fi
    fi
    near_thr=0
    [ "$GAME_BYPASS" = "1" ] && [ "$scr_on" = "1" ] && near_thr=1
    [ "$CHARGE_LIMIT" -gt 0 ] 2>/dev/null && [ "$cap" -ge $((CHARGE_LIMIT - 8)) ] && near_thr=1
    [ "$THERMAL_BYPASS_TEMP" -gt 0 ] 2>/dev/null && [ "$temp" -ge $(( (THERMAL_BYPASS_TEMP - 2) * 10 )) ] && near_thr=1
    [ "$THERMAL_GUARD" = "1" ] && [ "$temp" -ge 390 ] && near_thr=1
    { [ "$STEP_THERMAL_LIMIT" = "1" ] || [ "${THERMAL_TARGET_TEMP:-0}" -gt 0 ] 2>/dev/null; } && [ "$temp" -ge 340 ] && near_thr=1
    [ "$PAUSED" = "1" ] && [ "$PAUSE_CAUSE" != "limit" ] && near_thr=1
    if [ "$PAUSED" = "1" ] && [ "$PAUSE_CAUSE" = "limit" ] && [ "$scr_on" = "0" ]; then
      sleep 20
    elif [ "$near_thr" = "1" ]; then
      [ "$scr_on" = "0" ] && sleep 12 || sleep 6
    else
      [ "$scr_on" = "0" ] && sleep 30 || sleep 15
    fi
  else
    if ! is_charge_test_locked; then
      [ "$PAUSED" = "1" ] || [ "$(is_charge_paused_owned)" = "1" ] && { resume_all_charging; PAUSED=0; PAUSE_CAUSE=""; }
    fi
    if { [ "$STEP_THERMAL_LIMIT" = "1" ] || [ "${THERMAL_TARGET_TEMP:-0}" -gt 0 ] 2>/dev/null; } && [ "$temp" -ge 340 ]; then sleep 10; else sleep 20; fi
  fi
done
