#!/usr/bin/env bash
set -euo pipefail

BIN="${1:-./build/k50u_chgd_host}"
[ -x "$BIN" ] || { echo "ERR: binary not found: $BIN"; exit 1; }

WORK="$(mktemp -d)"
SYSFS="$WORK/sys"
CONF="$WORK/conf"
PROC="$WORK/proc"
CMDLOG="$WORK/cmd.log"
DAEMON_PID=""
LOCK_SLEEP_PID=""

cleanup() {
  [ -n "$LOCK_SLEEP_PID" ] && kill "$LOCK_SLEEP_PID" 2>/dev/null || true
  [ -n "$DAEMON_PID" ] && kill "$DAEMON_PID" 2>/dev/null || true
  wait 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$SYSFS/class/power_supply/battery" \
         "$SYSFS/class/power_supply/usb" \
         "$SYSFS/class/qcom-battery" \
         "$SYSFS/class/backlight/panel0" \
         "$CONF" "$PROC/sys/kernel/random"

echo "11111111-2222-3333-4444-555555555555" > "$PROC/sys/kernel/random/boot_id"
echo "50"       > "$SYSFS/class/power_supply/battery/capacity"
echo "320"      > "$SYSFS/class/power_supply/battery/temp"
echo "6000000"  > "$SYSFS/class/power_supply/battery/constant_charge_current"
echo "1"        > "$SYSFS/class/power_supply/usb/present"
echo "0"        > "$SYSFS/class/qcom-battery/input_suspend"
echo "0"        > "$SYSFS/class/qcom-battery/night_charging"
echo "100"      > "$SYSFS/class/backlight/panel0/brightness"

printf '%s\n' "com.miHoYo.Yuanshen" > "$CONF/game_pkgs.list"

cat << 'EOF' > "$CONF/config.conf"
CHARGE_LIMIT=0
CHARGE_BACKEND=auto
THERMAL_GUARD=1
THERMAL_BYPASS_TEMP=0
THERMAL_TARGET_TEMP=0
GAME_BYPASS=0
BYPASS_FORCE=0
BYPASS_NOTIFY=1
SLOW_CHARGE_MA=0
OVERRIDE_FULL=0
LOW_BAT_GUARD=1
REFRESH_MODE=keep
SLEEP_CHARGE_WIN=off
EOF

fail() { echo "❌ FAIL: $*"; exit 1; }
pass() { echo "✅ PASS: $*"; }
wait_eq() {
  local file="$1" expect="$2" tries="${3:-30}"
  for _ in $(seq 1 "$tries"); do
    if [ -f "$file" ] && [ "$(cat "$file" 2>/dev/null)" = "$expect" ]; then return 0; fi
    sleep 0.05
  done
  fail "expected $file == '$expect', got '$(cat "$file" 2>/dev/null || echo MISSING)'"
}

atomic_conf() {
  local key="$1" val="$2"
  sed "s|^${key}=.*|${key}=${val}|" "$CONF/config.conf" > "$CONF/config.conf.tmp"
  mv -f "$CONF/config.conf.tmp" "$CONF/config.conf"
}

"$BIN" --sysfs-root "$SYSFS" --conf-dir "$CONF" --proc-root "$PROC" \
       --cmd-log "$CMDLOG" --pi-period-ms 100 --unplug-debounce-ms 200 \
       --test-mode --no-netlink &
DAEMON_PID=$!
# 固定 sleep 在 ASan 构建下会因冷启动变慢而误判，改为轮询等待基线落盘（最长 5s）
for _ in $(seq 1 100); do
  [ -f "$CONF/.slow_node_max" ] && grep -q "6000000|uA" "$CONF/.slow_node_max" && break
  kill -0 "$DAEMON_PID" 2>/dev/null || fail "daemon 启动后立即退出（疑似崩溃/ASan 报错）"
  sleep 0.05
done

grep -q "6000000|uA" "$CONF/.slow_node_max" || fail ".slow_node_max missing 6000000|uA"
pass "1. 冷态 .slow_node_max 满速基线捕获 (6000000 uA)"

T0_NS=$(date +%s%N)
atomic_conf "SLOW_CHARGE_MA" "1500"
HIT=0
for _ in $(seq 1 40); do
  if [ "$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")" = "1500000" ]; then
    HIT=1; break
  fi
  sleep 0.005
done
T1_NS=$(date +%s%N)
LAT_MS=$(( (T1_NS - T0_NS) / 1000000 ))
[ "$HIT" = "1" ] || fail "inotify did not apply SLOW_CHARGE_MA=1500"
[ "$LAT_MS" -le 150 ] || fail "inotify latency too high: ${LAT_MS}ms"
pass "2. inotify 原子热重载与低延迟响应 (${LAT_MS} ms)"

atomic_conf "SLOW_CHARGE_MA" "0"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000"
pass "3. 关闭手动限流后准确还原出厂基线 6000000 uA"

echo "395" > "$SYSFS/class/power_supply/battery/temp"
atomic_conf "THERMAL_TARGET_TEMP" "38"
sleep 0.04
CUR1=$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")
[ "$CUR1" -lt 6000000 ] || fail "PI failed to throttle on 39.5C (got $CUR1)"
[ "$CUR1" -ge 5000000 ] || fail "PI slew-rate clamp violated on first step (got $CUR1)"
sleep 0.8
CUR2=$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")
[ "$CUR2" -lt "$CUR1" ] && [ "$CUR2" -ge 1000000 ] || fail "PI failed to converge down (CUR1=$CUR1 CUR2=$CUR2)"
pass "4. PI 阶跃降流 + 单步钳位 + 下限保护 ($CUR1 -> $CUR2 uA)"

echo "1200000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
echo "382" > "$SYSFS/class/power_supply/battery/temp"
sleep 0.35
CUR_MI=$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")
[ "$CUR_MI" -eq 1200000 ] || fail "Daemon overrode stricter mi_thermald! got $CUR_MI"
grep -q "^yield|" "$CONF/.daemon_state" || fail "PI did not enter yield state on mi_thermald clamp"
pass "5. mi_thermald 更严让行不反向抬高 + 抗积分饱和冻结"

echo "355" > "$SYSFS/class/power_supply/battery/temp"
atomic_conf "THERMAL_TARGET_TEMP" "0"
echo "6000000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
atomic_conf "THERMAL_TARGET_TEMP" "38"
sleep 0.25
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000"
atomic_conf "THERMAL_TARGET_TEMP" "0"
pass "6. 低温区间 PI 零侵入待命与基线保持"

echo "2330" > "$CONF/.test_hhmm"
echo "60"   > "$SYSFS/class/power_supply/battery/capacity"
atomic_conf "SLEEP_CHARGE_WIN" "2300_0630"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "1500000"
echo "82"   > "$SYSFS/class/power_supply/battery/capacity"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "1000000"
echo "0700" > "$CONF/.test_hhmm"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000"
atomic_conf "SLEEP_CHARGE_WIN" "off"
pass "7. 两段睡眠慢充 (1.5A -> 1.0A -> 起床放行 6.0A)"

echo "14" > "$SYSFS/class/power_supply/battery/capacity"
echo "350" > "$SYSFS/class/power_supply/battery/temp"
atomic_conf "SLOW_CHARGE_MA" "1000"
atomic_conf "BYPASS_FORCE" "1"
sleep 0.2
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000"
echo "432" > "$SYSFS/class/power_supply/battery/temp"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "1"
echo "350" > "$SYSFS/class/power_supply/battery/temp"
echo "55"  > "$SYSFS/class/power_supply/battery/capacity"
atomic_conf "SLOW_CHARGE_MA" "0"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
pass "8. <=15% 应急低电豁免与 43℃ 紧急保护"

sleep 30 &
LOCK_SLEEP_PID=$!
mkdir -p "$PROC/$LOCK_SLEEP_PID"
printf 'sh\0/data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh\0test_charge\0' > "$PROC/$LOCK_SLEEP_PID/cmdline"
echo "$LOCK_SLEEP_PID" > "$CONF/.charge_test.lock"
sleep 0.1
atomic_conf "CHARGE_LIMIT" "50"
sleep 0.2
[ "$(cat "$SYSFS/class/qcom-battery/input_suspend")" = "0" ] || fail "Daemon wrote sysfs while .charge_test.lock active!"
kill "$LOCK_SLEEP_PID" 2>/dev/null || true; wait "$LOCK_SLEEP_PID" 2>/dev/null || true; LOCK_SLEEP_PID=""
rm -f "$CONF/.charge_test.lock"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "1"
pass "9. .charge_test.lock 避让与解锁后自动接管"

atomic_conf "CHARGE_LIMIT" "0"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
echo "com.miHoYo.Yuanshen" > "$CONF/.mock_focus"
atomic_conf "GAME_BYPASS" "1"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "1"
echo "com.android.launcher" > "$CONF/.mock_focus"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
atomic_conf "GAME_BYPASS" "0"
echo "421" > "$SYSFS/class/power_supply/battery/temp"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "1"
echo "380" > "$SYSFS/class/power_supply/battery/temp"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
pass "10. 前台游戏停充 + 42℃/39℃ 硬保护迟滞"

atomic_conf "OVERRIDE_FULL" "1"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
echo "18" > "$SYSFS/class/power_supply/battery/capacity"
echo "0"  > "$SYSFS/class/power_supply/usb/present"
kill -USR1 "$DAEMON_PID"
sleep 0.08
grep -q "^OVERRIDE_FULL=1$" "$CONF/config.conf" || fail "Unplug debounce fired too early!"
sleep 0.25
grep -q "^OVERRIDE_FULL=0$" "$CONF/config.conf" || fail "Unplug did not reset OVERRIDE_FULL=0!"
grep -q "REFRESH 60" "$CMDLOG" || fail "Low battery guard did not switch to 60Hz!"
echo "1" > "$SYSFS/class/power_supply/usb/present"
kill -USR1 "$DAEMON_PID"
sleep 0.1
grep -q "REFRESH auto" "$CMDLOG" || fail "Plug-in did not restore refresh rate!"
pass "11. 拔线去抖复位 + 低电 60Hz 护航与插线还原"

# 12. P0 回归：has_policy=1 且 g_paused=0 时外部 test_charge 写 input_suspend=1 后必须自动恢复且不误发通知
: > "$CMDLOG"
echo "50" > "$SYSFS/class/power_supply/battery/capacity"
echo "320" > "$SYSFS/class/power_supply/battery/temp"
atomic_conf "CHARGE_LIMIT" "80"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
echo "1" > "$SYSFS/class/qcom-battery/input_suspend"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
! grep -q "保护条件已解除" "$CMDLOG" || fail "Spurious resume notification after external pause recovery!"
pass "12. P0 回归：has_policy=1 下 test_charge 残留停充自动恢复且零误通知"

# 13. P2 回归：触发停充保护 (g_paused=1) 时清理 .active_slow_ma，解除停充后自动恢复
atomic_conf "SLOW_CHARGE_MA" "1500"
wait_eq "$CONF/.active_slow_ma" "1500"
echo "82" > "$SYSFS/class/power_supply/battery/capacity"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "1"
grep -q "^paused|0|limit|0$" "$CONF/.daemon_state" || fail "Expected paused|0|limit|0 in .daemon_state"
[ ! -f "$CONF/.active_slow_ma" ] || fail ".active_slow_ma leaked while charging is paused!"
echo "50" > "$SYSFS/class/power_supply/battery/capacity"
kill -USR1 "$DAEMON_PID"
wait_eq "$SYSFS/class/qcom-battery/input_suspend" "0"
wait_eq "$CONF/.active_slow_ma" "1500"
atomic_conf "SLOW_CHARGE_MA" "0"
atomic_conf "CHARGE_LIMIT" "0"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000"
pass "13. P2 回归：停充期间清理 .active_slow_ma，复充后自动恢复仲裁"

# 14. P1 回归：Netlink 不可用 (--no-netlink) 拔线后不永久死睡，重新插线无需信号也能自动唤醒接管
atomic_conf "SLOW_CHARGE_MA" "1500"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "1500000"
echo "0" > "$SYSFS/class/power_supply/usb/present"
kill -USR1 "$DAEMON_PID"
sleep 0.35
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000"
echo "1" > "$SYSFS/class/power_supply/usb/present"
# 故意不发 SIGUSR1，验证 nl_fd < 0 时的兜底定时唤醒
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "1500000" 20
atomic_conf "SLOW_CHARGE_MA" "0"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000"
pass "14. P1 回归：Netlink 不可用兜底唤醒（拔线不死睡、重插自动接管）"

# 15. P1 回归：Shell 回退路径 toolbox.sh set_slow_charge 0 保留 THERMAL_TARGET_TEMP 第 7 参数
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/../scripts/toolbox.sh" ] && [ -f "$SCRIPT_DIR/../scripts/charge_lib.sh" ]; then
  SH_WORK="$WORK/sh_fallback"
  mkdir -p "$SH_WORK/scripts" "$SH_WORK/conf" "$SH_WORK/sys/class/power_supply/battery" \
           "$SH_WORK/sys/class/power_supply/usb" "$SH_WORK/sys/class/qcom-battery"
  sed -e "s|CONF_DIR=\"/data/adb/apple_k50u_toolbox\"|CONF_DIR=\"$SH_WORK/conf\"|g" \
      -e "s|/sys/class/|$SH_WORK/sys/class/|g" \
      "$SCRIPT_DIR/../scripts/toolbox.sh" > "$SH_WORK/scripts/toolbox.sh"
  sed -e "s|/data/adb/apple_k50u_toolbox|$SH_WORK/conf|g" \
      -e "s|/sys/class/|$SH_WORK/sys/class/|g" \
      -e "s|/proc/sys/kernel/random/boot_id|$PROC/sys/kernel/random/boot_id|g" \
      "$SCRIPT_DIR/../scripts/charge_lib.sh" > "$SH_WORK/scripts/charge_lib.sh"
  echo "1" > "$SH_WORK/sys/class/power_supply/usb/present"
  echo "50" > "$SH_WORK/sys/class/power_supply/battery/capacity"
  echo "385" > "$SH_WORK/sys/class/power_supply/battery/temp"
  echo "6000000" > "$SH_WORK/sys/class/power_supply/battery/constant_charge_current"
  echo "0" > "$SH_WORK/sys/class/qcom-battery/input_suspend"
  sh "$SH_WORK/scripts/toolbox.sh" set_thermal_target 38 >/dev/null
  sh "$SH_WORK/scripts/toolbox.sh" set_slow_charge 1000 >/dev/null
  [ "$(cat "$SH_WORK/sys/class/power_supply/battery/constant_charge_current")" = "1000000" ] || fail "Shell fallback set_slow_charge 1000 failed"
  sh "$SH_WORK/scripts/toolbox.sh" set_slow_charge 0 >/dev/null
  [ "$(cat "$SH_WORK/sys/class/power_supply/battery/constant_charge_current")" = "1500000" ] || fail "Shell fallback set_slow_charge 0 lost THERMAL_TARGET_TEMP=38 (got $(cat "$SH_WORK/sys/class/power_supply/battery/constant_charge_current"))"
  pass "15. P1 回归：Shell 回退路径 set_slow_charge 0 保留 THERMAL_TARGET_TEMP 温控仲裁"
fi

# 16. P1 回归：PI 目标 38℃ 且温度在 [36.5, 38.0) 满速区间时，不得误报 yield，且保持 6000000 uA 待命
echo "1" > "$SYSFS/class/power_supply/usb/present"
echo "50" > "$SYSFS/class/power_supply/battery/capacity"
echo "370" > "$SYSFS/class/power_supply/battery/temp"
echo "6000000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
atomic_conf "SLOW_CHARGE_MA" "0"
atomic_conf "THERMAL_TARGET_TEMP" "38"
sleep 0.25
[ "$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")" = "6000000" ] || fail "PI throttled prematurely at 37.0C (target 38C)!"
grep -q "^idle|0||0$" "$CONF/.daemon_state" || fail "False yield/active at 37.0C full speed! got $(cat "$CONF/.daemon_state")"
[ ! -f "$CONF/.orig_charge_limit" ] || fail ".orig_charge_limit should not be held during full-speed PI standby"
atomic_conf "THERMAL_TARGET_TEMP" "0"
pass "16. P1 回归：PI [target-1.5℃, target) 满速区间零误报 yield、零冗余锁节点"

# 17. P1 回归：PI 从限流回升至满速 6000mA 后自动释放 .orig_charge_limit 与 .active_slow_ma
echo "395" > "$SYSFS/class/power_supply/battery/temp"
atomic_conf "THERMAL_TARGET_TEMP" "38"
sleep 0.25
CUR_HOT=$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")
[ "$CUR_HOT" -lt 6000000 ] || fail "PI did not throttle at 39.5C"
echo "355" > "$SYSFS/class/power_supply/battery/temp"
sleep 0.9
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "6000000" 40
[ ! -f "$CONF/.orig_charge_limit" ] || fail ".orig_charge_limit leaked after PI cooled back to full speed"
[ ! -f "$CONF/.active_slow_ma" ] || fail ".active_slow_ma leaked after PI cooled back to full speed"
atomic_conf "THERMAL_TARGET_TEMP" "0"
pass "17. P1 回归：PI 降温回升满速后自动释放 .orig_charge_limit 与 .active_slow_ma"

# 18. P1 回归：守护进程重启后若 mi_thermald 已将电流压得更低，重启恢复不得反向抬高
atomic_conf "SLOW_CHARGE_MA" "2000"
wait_eq "$SYSFS/class/power_supply/battery/constant_charge_current" "2000000"
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
# 模拟重启间隙 mi_thermald 压低电流至 1200000 uA
echo "1200000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
"$BIN" --sysfs-root "$SYSFS" --conf-dir "$CONF" --proc-root "$PROC"        --cmd-log "$CMDLOG" --pi-period-ms 100 --unplug-debounce-ms 200        --test-mode --no-netlink &
DAEMON_PID=$!
sleep 0.25
[ "$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")" = "1200000" ] || fail "Restarted daemon raised stricter mi_thermald 1200000 -> $(cat "$SYSFS/class/power_supply/battery/constant_charge_current")"
atomic_conf "SLOW_CHARGE_MA" "0"
sleep 0.2
[ "$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")" = "1200000" ] || fail "Disabling slow charge after restart raised mi_thermald 1200000 -> $(cat "$SYSFS/class/power_supply/battery/constant_charge_current")"
echo "6000000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
pass "18. P1 回归：守护重启后保留 mi_thermald 让行记忆，绝不反向抬高"

# 19. P1 回归：旧版 STEP_THERMAL_LIMIT=1 配置平滑迁移兼容（无 THERMAL_TARGET_TEMP 键 -> 自动映射 38℃）
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
cat << 'EOF' > "$CONF/config.conf"
CHARGE_LIMIT=0
CHARGE_BACKEND=auto
THERMAL_GUARD=1
THERMAL_BYPASS_TEMP=0
STEP_THERMAL_LIMIT=1
GAME_BYPASS=0
BYPASS_FORCE=0
BYPASS_NOTIFY=0
SLOW_CHARGE_MA=0
OVERRIDE_FULL=0
LOW_BAT_GUARD=0
REFRESH_MODE=keep
SLEEP_CHARGE_WIN=off
EOF
echo "395" > "$SYSFS/class/power_supply/battery/temp"
echo "6000000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
"$BIN" --sysfs-root "$SYSFS" --conf-dir "$CONF" --proc-root "$PROC"        --cmd-log "$CMDLOG" --pi-period-ms 100 --unplug-debounce-ms 200        --test-mode --no-netlink &
DAEMON_PID=$!
sleep 0.25
CUR_MIG=$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")
[ "$CUR_MIG" -lt 6000000 ] || fail "Legacy STEP_THERMAL_LIMIT=1 did not map to 38C PI (got $CUR_MIG)"
pass "19. P1 回归：旧版 STEP_THERMAL_LIMIT=1 无缝兼容映射至 38℃ PI 闭环"

# 20. P1 回归：真机 v3.7.0 实测缺陷——插线瞬间 6A 预协商值回落到 2A 后，
#     目标温度一旦变更，PI 必须立刻接管限流，不能卡在 yield 冻结里空转。
kill "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
cat << 'EOF' > "$CONF/config.conf"
CHARGE_LIMIT=0
CHARGE_BACKEND=auto
THERMAL_GUARD=1
THERMAL_BYPASS_TEMP=0
THERMAL_TARGET_TEMP=38
GAME_BYPASS=0
BYPASS_FORCE=0
BYPASS_NOTIFY=0
SLOW_CHARGE_MA=0
OVERRIDE_FULL=0
LOW_BAT_GUARD=0
REFRESH_MODE=keep
SLEEP_CHARGE_WIN=off
EOF
rm -f "$CONF/.orig_charge_limit" "$CONF/.active_slow_ma"
echo "374" > "$SYSFS/class/power_supply/battery/temp"
echo "6000000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
"$BIN" --sysfs-root "$SYSFS" --conf-dir "$CONF" --proc-root "$PROC"        --cmd-log "$CMDLOG" --pi-period-ms 100 --unplug-debounce-ms 200        --test-mode --no-netlink &
DAEMON_PID=$!
sleep 0.3
echo "2000000" > "$SYSFS/class/power_supply/battery/constant_charge_current"
sleep 0.3
atomic_conf "THERMAL_TARGET_TEMP" "36"
CUR_NOW=2000000
for _ in $(seq 1 40); do
  CUR_NOW=$(cat "$SYSFS/class/power_supply/battery/constant_charge_current")
  [ "$CUR_NOW" -lt 2000000 ] && break
  sleep 0.05
done
[ "$CUR_NOW" -lt 2000000 ] || fail "PI 未能在目标变更后接管限流（节点仍 $CUR_NOW，疑似 yield 冻结回归）"
grep -q "^active|" "$CONF/.daemon_state" || fail "PI 接管后状态未进入 active（got $(cat "$CONF/.daemon_state")）"
pass "20. P1 回归：节点 6A→2A 回落 + 目标变更后 PI 立即接管限流 ($CUR_NOW uA)"

echo "🎉 全部 20 项自动化回归测试通过！"
