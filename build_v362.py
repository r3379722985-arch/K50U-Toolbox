#!/usr/bin/env python3
"""
Apple_iOS_Ultimate_K50U_HyperOS4_KSU v3.6.1 -> v3.6.2 (P43 零冗余写盘 + 零 Fork 字符串读取 + 并发配置锁 + 原厂让行诚实状态 + 1Hz 实时生效限流透视)
无损合包与整树打包脚本
- 基于已验绿的 v3.6.1 源包精确修补 7 个文本文件，其余 22 个二进制资产逐字节原样拷贝
- 继承全套防毁包护栏（src==dst/samefile 拦截、--from-dir 禁位置参数与目录内输出、原子临时写入）
- 全部 ZipInfo 显式设置 create_system = 3 (Unix)，保证跨平台打包中央目录元数据一致 (P29)
- v3.6.2 变更清单（P43，极致底层打磨与边界清零）：
  * P43a (scripts/charge_lib.sh + scripts/toolbox.sh — 原厂 mi_thermald 让行诚实状态):
      - `apply_slow_charge_ma()` 检测到原厂温控已限得更严（`cur > 0 && target >= cur`）让行时返回明确状态码 `2`；
      - `apply_smart_slow_charge()` 捕获 `rc=2` 后不再误写虚假 `.active_slow_ma`，而是清零并返回 `2`；
      - `set_slow_charge` 遇到 `rc=2` 时诚实回报「原厂温控当前更严，自动让行不反向抬高」；
      - `OVERRIDE_FULL=1` 与解除限流分支改为「先还原硬件节点成功，再清状态文件」，消除硬件还原失败时的假归零。
  * P43b (scripts/charge_lib.sh + service.sh — 零冗余 UFS 写盘 + 纯内建零 Fork `read_str()`):
      - `read_str()` 升级为纯 POSIX 内建 `read` + 剥离 `\r`，彻底消除每次 sysfs 读取的 `cat | tr` 双进程 Fork；
      - `write_step_therm_level()`、`write_active_slow_ma()`、`SLEEP_SLOW_OWNED` 与拔线清理全部严格幂等，
        整夜充电 `/data/adb` 写盘次数从数千次降至个位数，极大减少 UFS 磨损与后台唤醒；
      - `is_charge_test_locked()` 补齐 `/proc/$pid/cmdline` 核验，杜绝 PID 复用假锁死守护进程。
  * P43c (scripts/charge_lib.sh + scripts/toolbox.sh — 零依赖 POSIX `mkdir` 配置写锁):
      - `atomic_set_conf_key()` 与 `save_conf()` 统一加轻量级原子 `mkdir` 写锁（带死 PID 回收），
        彻底消除 `service.sh` 与 WebUI 并发改写 `config.conf` 时的丢更新竞态。
  * P43d (scripts/toolbox.sh + webroot/index.html — 1Hz 实时生效限流透视 + 健壮性收尾):
      - `fast_status` 零 Fork 扩展至 12 键（新增 `active_slow_ma`，仍兼容空 `PATH`），WebUI `applyHotUI()` 1 秒级
        同步更新当前仲裁生效限流档位；
      - `cmd_test_charge()` 提前拦截 `be=none` 无节点机型；`cmd_apply_profile()` 对齐最新诚实文案。
  * 版本号同步: 统一升级至 v3.6.2 (versionCode=50)
"""

import argparse
import hashlib
import os
import zipfile
from pathlib import Path

DEFAULT_SRC = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.6.1_release.zip")
DEFAULT_DST = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.6.2_release.zip")


def must_replace(text: str, old: str, new: str, label: str, expected_count: int = 1) -> str:
    cnt = text.count(old)
    assert cnt == expected_count, f"[{label}] 锚点命中数异常: 期望 {expected_count}, 实际 {cnt}"
    return text.replace(old, new)


def is_same_path(a: Path, b: Path) -> bool:
    if a.resolve() == b.resolve():
        return True
    try:
        return a.exists() and b.exists() and os.path.samefile(a, b)
    except OSError:
        return False


def is_inside_dir(target: Path, directory: Path) -> bool:
    t = target.resolve()
    d = directory.resolve()
    return t == d or d in t.parents


def patch_module_prop(s: str, update_json_url: str = "") -> str:
    s = must_replace(s, "version=v3.6.1\nversionCode=49", "version=v3.6.2\nversionCode=50", "module.prop ver")
    s = must_replace(s, "description=【v3.6.1 开源旗舰版】", "description=【v3.6.2 开源旗舰版】", "module.prop desc")
    if update_json_url:
        if "\nupdateJson=" in s:
            lines = [l for l in s.splitlines() if not l.startswith("updateJson=")]
            s = "\n".join(lines) + f"\nupdateJson={update_json_url}\n"
        else:
            s = s.rstrip("\n") + f"\nupdateJson={update_json_url}\n"
    return s


def patch_customize_sh(s: str) -> str:
    s = must_replace(s, '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.6.1"', '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.6.2"', "customize.sh banner")
    s = must_replace(s, "已初始化 v3.6.1 零侵入默认配置", "已初始化 v3.6.2 零侵入默认配置", "customize.sh init")
    s = must_replace(s, "已保留现有配置并平滑升级至 v3.6.1", "已保留现有配置并平滑升级至 v3.6.2", "customize.sh upgrade")
    s = must_replace(s, "✅ v3.6.1 开源旗舰版安装完成！", "✅ v3.6.2 开源旗舰版安装完成！", "customize.sh done")
    return s


def patch_action_sh(s: str) -> str:
    return must_replace(s, "v3.6.1 · 快捷操作", "v3.6.2 · 快捷操作", "action.sh banner")


def patch_charge_lib(s: str) -> str:
    s = must_replace(
        s,
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.6.1",
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.6.2",
        "charge_lib header",
    )

    # 1. P43b: 纯 POSIX 内建零 Fork read_str()
    old_rstr = r"""read_str() {
  [ -r "$1" ] && cat "$1" 2>/dev/null | tr -d '\r\n'
}"""
    new_rstr = r"""_CR=$(printf '\r')
read_str() {
  _rs=""
  [ -r "$1" ] && IFS= read -r _rs < "$1" 2>/dev/null
  case "$_rs" in *${_CR}) _rs="${_rs%${_CR}}" ;; esac
  printf '%s' "$_rs"
}"""
    s = must_replace(s, old_rstr, new_rstr, "charge_lib P43b zero-fork read_str")

    # 2. P43a: apply_slow_charge_ma 原厂更严让行返回明确状态码 2
    s = must_replace(
        s,
        """      if [ "$cur" -gt 0 ] && [ "$target" -ge "$cur" ]; then
        return 0
      fi""",
        """      if [ "$cur" -gt 0 ] && [ "$target" -ge "$cur" ]; then
        return 2
      fi""",
        "charge_lib P43a yield return code 2",
    )

    # 3. P43c + P43b: 新增零依赖 POSIX mkdir 配置写锁 + is_charge_test_locked cmdline 核验
    old_atomic_and_lock = r"""atomic_set_conf_key() {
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
}"""

    new_atomic_and_lock = r"""CONF_LOCK_DIR="/data/adb/apple_k50u_toolbox/.conf.lock"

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
}"""
    s = must_replace(s, old_atomic_and_lock, new_atomic_and_lock, "charge_lib P43c conf lock + P43b cmdline check")

    # 4. P43b: write_step_therm_level 与 write_active_slow_ma 严格幂等（零冗余写盘）
    old_wstep = r"""write_step_therm_level() {
  _sv="$1"
  mkdir -p "${STEP_THERM_FILE%/*}" 2>/dev/null
  case "$_sv" in
    1000|1500|2500)
      printf '%s\n' "$_sv" > "${STEP_THERM_FILE}.tmp.$$" 2>/dev/null && mv -f "${STEP_THERM_FILE}.tmp.$$" "$STEP_THERM_FILE" 2>/dev/null || rm -f "${STEP_THERM_FILE}.tmp.$$" 2>/dev/null ;;
    *)
      rm -f "$STEP_THERM_FILE" "${STEP_THERM_FILE}".tmp.* 2>/dev/null ;;
  esac
}"""
    new_wstep = r"""write_step_therm_level() {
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
}"""
    s = must_replace(s, old_wstep, new_wstep, "charge_lib P43b idempotent write_step_therm_level")

    old_wact = r"""write_active_slow_ma() {
  _av="${1:-0}"
  mkdir -p "${ACTIVE_SLOW_FILE%/*}" 2>/dev/null
  case "$_av" in
    ''|0|*[!0-9]*) rm -f "$ACTIVE_SLOW_FILE" "${ACTIVE_SLOW_FILE}".tmp.* 2>/dev/null ;;
    *) printf '%s\n' "$_av" > "${ACTIVE_SLOW_FILE}.tmp.$$" 2>/dev/null && mv -f "${ACTIVE_SLOW_FILE}.tmp.$$" "$ACTIVE_SLOW_FILE" 2>/dev/null || rm -f "${ACTIVE_SLOW_FILE}.tmp.$$" 2>/dev/null ;;
  esac
}"""
    new_wact = r"""write_active_slow_ma() {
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
}"""
    s = must_replace(s, old_wact, new_wact, "charge_lib P43b idempotent write_active_slow_ma")

    # 5. P43a + P43b: apply_smart_slow_charge 先还原硬件再清状态 + 诚实处理 rc=2 让行 + 幂等 SLEEP_SLOW_OWNED
    old_ov_blk = r"""  if [ "$_ov" = "1" ]; then
    write_step_therm_level 0
    write_active_slow_ma 0
    rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    if [ -f "/data/adb/apple_k50u_toolbox/.orig_charge_limit" ]; then
      apply_slow_charge_ma 0 >/dev/null 2>&1 || return 1
    fi
    return 0
  fi"""
    new_ov_blk = r"""  if [ "$_ov" = "1" ]; then
    if [ -f "/data/adb/apple_k50u_toolbox/.orig_charge_limit" ]; then
      apply_slow_charge_ma 0 >/dev/null 2>&1 || return 1
    fi
    write_step_therm_level 0
    write_active_slow_ma 0
    [ -f "$SLEEP_SLOW_OWNED" ] && rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    return 0
  fi"""
    s = must_replace(s, old_ov_blk, new_ov_blk, "charge_lib P43a override restore-before-clear")

    old_tail_blk = r"""  if [ "$_desired_ma" -gt 0 ]; then
    if [ "$_need_sleep_own" = "1" ]; then
      mkdir -p "${SLEEP_SLOW_OWNED%/*}" 2>/dev/null
      : > "$SLEEP_SLOW_OWNED" 2>/dev/null
    else
      rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    fi
    apply_slow_charge_ma "$_desired_ma" >/dev/null 2>&1 || return 1
    write_active_slow_ma "$_desired_ma"
  else
    rm -f "$SLEEP_SLOW_OWNED" 2>/dev/null
    write_active_slow_ma 0
    if [ -f "/data/adb/apple_k50u_toolbox/.orig_charge_limit" ]; then
      apply_slow_charge_ma 0 >/dev/null 2>&1 || return 1
    fi
  fi
  return 0"""

    new_tail_blk = r"""  if [ "$_desired_ma" -gt 0 ]; then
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
  return 0"""
    return must_replace(s, old_tail_blk, new_tail_blk, "charge_lib P43a/b smart tail yield & idempotent")


def patch_service_sh(s: str) -> str:
    # P43b: 拔线态零多余 rm 进程（仅当状态文件存在时才 rm）
    return must_replace(
        s,
        '      rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null',
        '      if [ -f "$CONF_DIR/.sleep_slow_owned" ] || [ -f "$CONF_DIR/.step_therm_level" ] || [ -f "$CONF_DIR/.active_slow_ma" ]; then\n        rm -f "$CONF_DIR/.sleep_slow_owned" "$CONF_DIR/.step_therm_level" "$CONF_DIR/.active_slow_ma" 2>/dev/null\n      fi',
        "service.sh P43b zero-fork unplug cleanup",
    )


def patch_toolbox_sh(s: str) -> str:
    # 1. P43d: fast_status 零 Fork 扩展至 12 键（新增 active_slow_ma，仍兼容空 PATH）
    old_fs = r"""  printf '{"bat_level":%s,"bat_temp":%s,"bat_curr":%s,"bat_volt":%s,"bat_status":"%s","real_type":"%s","cable_attached":%s,"charge_paused_hw":%s,"mem_total":%s,"mem_avail":%s,"override_full":%s}\n' \
    "$_bl" "$_bt" "$_bc" "$_bv" "$_bs" "$_rt" "$_ca" "$_cp" "$_mt" "$_ma" "$_ov" """.rstrip()

    new_fs = r"""  _asm=0
  if [ "$_ca" = "1" ]; then
    _rnum "$CONF_DIR/.active_slow_ma"; _asm="$_v"
  fi

  printf '{"bat_level":%s,"bat_temp":%s,"bat_curr":%s,"bat_volt":%s,"bat_status":"%s","real_type":"%s","cable_attached":%s,"charge_paused_hw":%s,"mem_total":%s,"mem_avail":%s,"override_full":%s,"active_slow_ma":%s}\n' \
    "$_bl" "$_bt" "$_bc" "$_bv" "$_bs" "$_rt" "$_ca" "$_cp" "$_mt" "$_ma" "$_ov" "$_asm" """.rstrip()
    s = must_replace(s, old_fs, new_fs, "toolbox P43d fast_status 12 keys")

    # 2. P43c: save_conf() 接入 acquire_conf_lock / release_conf_lock 消除与 service.sh 写竞态
    old_save = """save_conf() {
  tmp="${CONF_FILE}.tmp.$$" """.rstrip()
    new_save = """save_conf() {
  _got_slk=0; acquire_conf_lock && _got_slk=1
  tmp="${CONF_FILE}.tmp.$$" """.rstrip()
    s = must_replace(s, old_save, new_save, "toolbox P43c save_conf lock acquire")

    s = must_replace(
        s,
        '  [ -s "$tmp" ] && mv -f "$tmp" "$CONF_FILE" || rm -f "$tmp"\n}',
        '  [ -s "$tmp" ] && mv -f "$tmp" "$CONF_FILE" || rm -f "$tmp"\n  [ "$_got_slk" = "1" ] && release_conf_lock\n}',
        "toolbox P43c save_conf lock release",
    )

    # 3. P43d: cmd_apply_profile() 同步对齐诚实文案
    s = must_replace(
        s,
        '      echo "✅ 已切【日常均衡】：80%上限+38℃旁路+低电护航${note}" ;;',
        '      echo "✅ 已切【日常均衡】：80%上限+38℃停充+低电护航${note}" ;;',
        "toolbox P43d daily profile wording",
    )
    s = must_replace(
        s,
        '      echo "✅ 已切【游戏直供】：120Hz+38℃高温旁路+游戏旁路+清运存${note}" ;;',
        '      echo "✅ 已切【游戏控充】：120Hz+38℃高温停充+游戏停充+清运存${note}" ;;',
        "toolbox P43d gaming profile wording",
    )

    # 4. P43d: cmd_test_charge() 提前拦截 be=none 无节点机型
    old_tc_be = """  [ "$(is_cable_attached)" = "0" ] && { echo "⚠️ 请先插上充电线再测试！"; return 0; }
  echo "$$" > "$CHARGE_TEST_LOCK"
  trap 'rm -f "$CHARGE_TEST_LOCK" 2>/dev/null' EXIT
  trap 'apply_charge_policy_now >/dev/null 2>&1; rm -f "$CHARGE_TEST_LOCK" 2>/dev/null; exit 1' INT TERM HUP
  sleep 1
  be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")"""

    new_tc_be = """  [ "$(is_cable_attached)" = "0" ] && { echo "⚠️ 请先插上充电线再测试！"; return 0; }
  be=$(resolve_charge_backend "$CHARGE_BACKEND" "limit")
  [ "$be" = "none" ] && { echo "❌ 当前内核无可用硬件控充节点"; return 1; }
  echo "$$" > "$CHARGE_TEST_LOCK"
  trap 'rm -f "$CHARGE_TEST_LOCK" 2>/dev/null' EXIT
  trap 'apply_charge_policy_now >/dev/null 2>&1; rm -f "$CHARGE_TEST_LOCK" 2>/dev/null; exit 1' INT TERM HUP
  sleep 1"""
    s = must_replace(s, old_tc_be, new_tc_be, "toolbox P43d test_charge none guard")

    # 5. P43a: set_slow_charge 完整区分 rc=0 (已写入) / rc=2 (让行原厂温控) / rc=1 (真写入失败)
    old_sc_0 = """          if ! apply_smart_slow_charge 0 "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL"; then
            SLOW_CHARGE_MA="$_old_sc"
            echo "ERR: 限流状态还原失败，请检查内核节点权限" >&2; exit 1
          fi
          save_conf
          _eff=$(read_active_slow_ma)
          if [ "$_eff" -gt 0 ]; then
            echo "OK: 已关闭手动限流（当前仍由阶梯温控/睡眠窗维持 ${_eff}mA）"
          else
            echo "OK: 手动限流已关闭并恢复原值"
          fi"""

    new_sc_0 = """          apply_smart_slow_charge 0 "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL"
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
          else
            echo "OK: 手动限流已关闭并恢复原值"
          fi"""
    s = must_replace(s, old_sc_0, new_sc_0, "toolbox P43a set_slow_charge 0 yield handling")

    old_sc_val = """          if ! apply_smart_slow_charge "$ARG" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL"; then
            echo "ERR: 写入限流节点 (${_scn}) 失败，未修改配置" >&2; exit 1
          fi
          SLOW_CHARGE_MA="$ARG"; save_conf
          _eff=$(read_active_slow_ma)
          if [ "$_sc_cap" -gt 0 ] && [ "$_sc_cap" -le 15 ]; then
            echo "OK: 已记录手动限流 ${ARG}mA（低电 ≤15% 应急豁免，充过 15% 后生效）"
          elif [ "$_eff" -gt 0 ] && [ "$_eff" -lt "$ARG" ]; then
            echo "OK: 已记录手动限流 ${ARG}mA（当前温控/睡眠窗更严，生效 ${_eff}mA）"
          else
            echo "OK: 限流慢充已生效 ${ARG}mA（节点 ${_scn}）"
          fi"""

    new_sc_val = """          apply_smart_slow_charge "$ARG" "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL"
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
          fi"""
    s = must_replace(s, old_sc_val, new_sc_val, "toolbox P43a set_slow_charge val yield handling")

    # 6. 版本号同步
    s = must_replace(s, '  echo "[$ts] ===== v3.6.1 BootFix 开始 =====" >> "$BOOTFIX_LOG"', '  echo "[$ts] ===== v3.6.2 BootFix 开始 =====" >> "$BOOTFIX_LOG"', "toolbox bootfix ver")
    s = must_replace(s, 'echo "=== 红米 K50U 充电底层探针 v3.6.1 ==="', 'echo "=== 红米 K50U 充电底层探针 v3.6.2 ==="', "toolbox probe ver")
    s = must_replace(s, 'echo "====== K50U 全机深度审计 v3.6.1 (${2:-0}/${1:-0} 启用) ======"', 'echo "====== K50U 全机深度审计 v3.6.2 (${2:-0}/${1:-0} 启用) ======"', "toolbox audit ver")
    s = must_replace(s, 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.6.1 已吸收，建议禁用）"', 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.6.2 已吸收，建议禁用）"', "toolbox audit legacy ver")
    s = must_replace(s, 'echo "=== K50U 果味一体套件 v3.6.1 全量诊断日志 ($(date 2>/dev/null)) ==="', 'echo "=== K50U 果味一体套件 v3.6.2 全量诊断日志 ($(date 2>/dev/null)) ==="', "toolbox export ver")
    s = must_replace(s, "重启后由 v3.6.1 接管！", "重启后由 v3.6.2 接管！", "toolbox disable legacy ver")
    return s


def patch_index_html(s: str) -> str:
    # 1. 版本号同步
    s = must_replace(s, "<title>K50U 终极深度优化中心 v3.6.1</title>", "<title>K50U 终极深度优化中心 v3.6.2</title>", "index.html title")
    s = must_replace(s, '<span class="ver-badge">v3.6.1</span>', '<span class="ver-badge">v3.6.2</span>', "index.html badge")
    s = must_replace(s, "v3.6.1 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "v3.6.2 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "index.html conflictBanner")
    s = must_replace(s, "控充引擎 v3.6.1（节点", "控充引擎 v3.6.2（节点", "index.html batTitle")
    s = must_replace(s, "Apple Ultimate Suite v3.6.1 ·", "Apple Ultimate Suite v3.6.2 ·", "index.html footer")

    # 2. P43d: 将 slowChargeDesc 更新从 applyStatusUI 移入 applyHotUI，实现 1Hz 实时生效限流档位更新
    old_hot_end = """  if (d.zram_swaps !== undefined) {
    document.getElementById("ramDesc").textContent = Number(d.zram_swaps) === 0
      ? `当前 0 ZRAM 纯物理运存（可用 ${(Number(d.mem_avail)||0)} MB / 总计 ${(Number(d.mem_total)||0)} MB）`
      : `当前活跃 Swap=${d.zram_swaps}（点击整理绝不改 Swap）`;
  }
}"""
    new_hot_end = """  if (d.zram_swaps !== undefined) {
    document.getElementById("ramDesc").textContent = Number(d.zram_swaps) === 0
      ? `当前 0 ZRAM 纯物理运存（可用 ${(Number(d.mem_avail)||0)} MB / 总计 ${(Number(d.mem_total)||0)} MB）`
      : `当前活跃 Swap=${d.zram_swaps}（点击整理绝不改 Swap）`;
  }
  if (d.active_slow_ma !== undefined && document.getElementById("slowChargeDesc")) {
    const effMa = Number(d.active_slow_ma) || 0;
    document.getElementById("slowChargeDesc").textContent = (effMa > 0 && Number(d.cable_attached) === 1)
      ? `当前智能仲裁生效：${(effMa / 1000).toFixed(1)}A（取手动/温控/睡眠最严值）`
      : "内核支持电流写入；低电 ≤15% 自动豁免防关机";
  }
}"""
    s = must_replace(s, old_hot_end, new_hot_end, "index.html P43d move slowChargeDesc into applyHotUI")

    old_dup_status = """  if (document.getElementById("slowChargeDesc")) {
    const effMa = Number(d.active_slow_ma) || 0;
    document.getElementById("slowChargeDesc").textContent = (effMa > 0 && Number(d.cable_attached) === 1)
      ? `当前智能仲裁生效：${(effMa / 1000).toFixed(1)}A（取手动/温控/睡眠最严值）`
      : "内核支持电流写入；低电 ≤15% 自动豁免防关机";
  }
"""
    return must_replace(s, old_dup_status, "", "index.html P43d remove duplicate slowChargeDesc in applyStatusUI")


def pack_from_directory(src_dir: Path, dst_zip: Path, update_json_url: str = "") -> None:
    if not src_dir.is_dir():
        raise SystemExit(f"ERR: 未找到源码目录: {src_dir}")
    if is_inside_dir(dst_zip, src_dir):
        raise SystemExit(f"ERR: 输出路径不能位于源码目录内（防覆盖源文件或自包含打包）: {dst_zip}")

    skip_dirs = {".git", ".github", "__pycache__", ".vscode", ".idea"}
    skip_names = {".DS_Store", "Thumbs.db", "update.json", "README.md", "CHANGELOG.md", "LICENSE"}
    all_files = sorted(
        p for p in src_dir.rglob("*")
        if p.is_file()
        and not (set(p.relative_to(src_dir).parts) & skip_dirs)
        and p.name not in skip_names
        and (not p.name.endswith((".pyc", ".bak", ".zip")) or p.relative_to(src_dir).as_posix() == "assets/bootanimation.zip")
    )
    all_files = [
        p for p in all_files
        if not (p.parent == src_dir and p.name.startswith("build_") and p.name.endswith(".py"))
    ]
    if not all_files:
        raise SystemExit(f"ERR: 源码目录为空: {src_dir}")

    dst_zip.parent.mkdir(parents=True, exist_ok=True)
    tmp_zip = dst_zip.parent / f".{dst_zip.name}.tmp.{os.getpid()}"
    try:
        with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zout:
            for fp in all_files:
                rel = fp.relative_to(src_dir).as_posix()
                data = fp.read_bytes()
                if rel == "module.prop" and update_json_url:
                    txt = data.decode("utf-8").replace("\r\n", "\n")
                    lines = [l for l in txt.splitlines() if not l.startswith("updateJson=")]
                    data = ("\n".join(lines) + f"\nupdateJson={update_json_url}\n").encode("utf-8")
                elif rel.endswith((".sh", ".html", ".prop")):
                    assert b"\r" not in data, f"{rel} 含非法 CR"
                zi = zipfile.ZipInfo(filename=rel, date_time=(2026, 11, 29, 21, 0, 0))
                zi.create_system = 3
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = (0o100755 if rel.endswith(".sh") else 0o100644) << 16
                zout.writestr(zi, data)
        os.replace(tmp_zip, dst_zip)
    except Exception:
        tmp_zip.unlink(missing_ok=True)
        raise

    zip_md5 = hashlib.md5(dst_zip.read_bytes()).hexdigest()
    print(f"OK: 已从目录 {src_dir} 独立打包生成 {dst_zip}")
    print(f"    entries={len(all_files)} | size={dst_zip.stat().st_size} B | md5={zip_md5}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Build K50U Apple Ultimate Suite v3.6.2 from v3.6.1 OR standalone --from-dir")
    parser.add_argument("src", nargs="?", default=None, help="差分模式：源包路径 (默认 v3.6.1)")
    parser.add_argument("dst", nargs="?", default=None, help="差分模式：输出包路径 (默认 v3.6.2)")
    parser.add_argument("--from-dir", default="", help="整树模式：脱离旧包，直接从解压/开源源码目录打包")
    parser.add_argument("-o", "--output", default="", help="显式指定输出包路径（--from-dir 模式推荐）")
    parser.add_argument("--update-json", default="", help="可选：写入 module.prop 的 KernelSU 在线更新 JSON 直链")
    args = parser.parse_args()

    if args.from_dir.strip():
        if args.src is not None or args.dst is not None:
            raise SystemExit("ERR: --from-dir 模式下禁止传位置参数（防误覆输入包），请改用 -o/--output 指定输出路径")
        out_path = Path(args.output.strip()) if args.output.strip() else DEFAULT_DST
        pack_from_directory(Path(args.from_dir.strip()), out_path, args.update_json.strip())
        return

    src_zip = Path(args.src) if args.src is not None else DEFAULT_SRC
    dst_zip = Path(args.output.strip()) if args.output.strip() else (Path(args.dst) if args.dst is not None else DEFAULT_DST)

    if not src_zip.is_file():
        raise SystemExit(f"ERR: 未找到源包: {src_zip}")
    if is_same_path(src_zip, dst_zip):
        raise SystemExit(f"ERR: 源包与输出包指向同一文件（已拒绝原地覆盖以防毁包）: {src_zip}")

    patchers = {
        "module.prop": lambda s: patch_module_prop(s, args.update_json.strip()),
        "customize.sh": patch_customize_sh,
        "action.sh": patch_action_sh,
        "service.sh": patch_service_sh,
        "scripts/charge_lib.sh": patch_charge_lib,
        "scripts/toolbox.sh": patch_toolbox_sh,
        "webroot/index.html": patch_index_html,
    }

    dst_zip.parent.mkdir(parents=True, exist_ok=True)
    tmp_zip = dst_zip.parent / f".{dst_zip.name}.tmp.{os.getpid()}"
    try:
        with zipfile.ZipFile(src_zip, "r") as zin, zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zout:
            patched = set()
            src_hashes, dst_hashes = {}, {}
            for info in zin.infolist():
                data = zin.read(info.filename)
                src_hashes[info.filename] = hashlib.md5(data).hexdigest()
                new_info = zipfile.ZipInfo(filename=info.filename, date_time=info.date_time)
                new_info.create_system = 3
                new_info.compress_type = info.compress_type
                new_info.external_attr = info.external_attr
                if info.filename in patchers:
                    text = data.decode("utf-8").replace("\r\n", "\n")
                    new_text = patchers[info.filename](text)
                    assert "\r" not in new_text, f"{info.filename} 含非法 CR"
                    new_bytes = new_text.encode("utf-8")
                    zout.writestr(new_info, new_bytes)
                    dst_hashes[info.filename] = hashlib.md5(new_bytes).hexdigest()
                    patched.add(info.filename)
                else:
                    zout.writestr(new_info, data)
                    dst_hashes[info.filename] = hashlib.md5(data).hexdigest()

            assert patched == set(patchers.keys()), f"漏改文件: {set(patchers.keys()) - patched}"
            untouched = [k for k in src_hashes if k not in patchers]
            assert all(src_hashes[k] == dst_hashes[k] for k in untouched), "二进制资产哈希漂移！"
        os.replace(tmp_zip, dst_zip)
    except Exception:
        tmp_zip.unlink(missing_ok=True)
        raise

    zip_md5 = hashlib.md5(dst_zip.read_bytes()).hexdigest()
    print(f"OK: 已无损生成 {dst_zip}")
    print(f"    size={dst_zip.stat().st_size} B | md5={zip_md5}")
    print(f"    精确修补 {len(patched)} 个文本文件，{len(untouched)} 个文件逐字节原样拷贝")
    print(f"    bootanimation.zip md5={dst_hashes['assets/bootanimation.zip']}")
    if args.update_json.strip():
        print(f"    updateJson={args.update_json.strip()}")


if __name__ == "__main__":
    main()
