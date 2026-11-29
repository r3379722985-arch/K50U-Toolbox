#!/usr/bin/env python3
"""
Apple_iOS_Ultimate_K50U_HyperOS4_KSU v3.6.2 -> v3.6.3 (P44 审校问题全清 + boot_max 基线保护 + 大字体排版适配版)
无损合包与整树打包脚本
- 基于已验绿的 v3.6.2 源包精确修补 7 个文本文件，其余 22 个二进制资产逐字节原样拷贝
- 继承全套防毁包护栏（src==dst/samefile 拦截、--from-dir 禁位置参数与目录内输出、原子临时写入）
- 全部 ZipInfo 显式设置 create_system = 3 (Unix)，保证跨平台打包中央目录元数据一致 (P29)
- v3.6.3 变更清单（P44，一次性闭环 K50U-v3.6.2-review.txt 全部审校项与遗留观察点）：
  * P44a (module.prop — 永久内置仓库 updateJson):
      - 默认写入 `updateJson=https://raw.githubusercontent.com/r3379722985-arch/K50U-Toolbox/main/update.json`
        （仍支持 `--update-json` 覆盖），避免派生版本丢失 KernelSU 在线更新检查。
  * P44b (scripts/toolbox.sh — 恢复 set_charge_backend 严格节点校验):
      - 切换非 `auto` 后端时，核验目标后端是否在 `list_charge_backends` 中真实存在；
        缺失节点时拒绝写入并返回 `ERR: 当前内核无「xxx」控充节点，未修改配置（可用：...）` (exit 1)。
  * P44c (scripts/charge_lib.sh — 按 boot_id 追踪出厂最大电流基线 `.slow_node_max`):
      - 探针与读取节点时单调记录单次开机观测到的最高原值与单位 (`boot_id|node|max|unit`，严格幂等零冗余写盘)；
      - 同时解决审校报告两条遗留观察点：
        1) `cur=0` 尚未协商时可继承开机基线单位与原值；
        2) `mi_thermald` 临时压低电流后再开启慢充时，恢复基线取 `max(cur, boot_max)`，关闭限流可回到真满速；
        3) 仍严格保留 P42a/P43a 原厂更严时的让行保护（`cur > 0 && target >= cur` 返回 `2` 不抬高）。
  * P44d (webroot/index.html — 睡眠窗 2×2 网格适配 1.3× 大字体):
      - `#segSleepWin` 改为 2×2 网格排版（`.segmented.seg-grid-2`），彻底杜绝 1.3×/1.5× 系统大字体下按钮折行挤压；
      - 顺手转义 HTML 文本中的 `<80%` 为 `&lt;80%`。
  * 版本号同步: 统一升级至 v3.6.3 (versionCode=51)
"""

import argparse
import hashlib
import os
import zipfile
from pathlib import Path

DEFAULT_SRC = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.6.2_release.zip")
DEFAULT_DST = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.6.3_release.zip")
DEFAULT_UPDATE_JSON = "https://raw.githubusercontent.com/r3379722985-arch/K50U-Toolbox/main/update.json"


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


def patch_module_prop(s: str, update_json_url: str = DEFAULT_UPDATE_JSON) -> str:
    s = must_replace(s, "version=v3.6.2\nversionCode=50", "version=v3.6.3\nversionCode=51", "module.prop ver")
    s = must_replace(s, "description=【v3.6.2 开源旗舰版】", "description=【v3.6.3 开源旗舰版】", "module.prop desc")
    url = (update_json_url or DEFAULT_UPDATE_JSON).strip()
    if url:
        lines = [l for l in s.splitlines() if not l.startswith("updateJson=")]
        s = "\n".join(lines) + f"\nupdateJson={url}\n"
    return s


def patch_customize_sh(s: str) -> str:
    s = must_replace(s, '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.6.2"', '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.6.3"', "customize.sh banner")
    s = must_replace(s, "已初始化 v3.6.2 零侵入默认配置", "已初始化 v3.6.3 零侵入默认配置", "customize.sh init")
    s = must_replace(s, "已保留现有配置并平滑升级至 v3.6.2", "已保留现有配置并平滑升级至 v3.6.3", "customize.sh upgrade")
    s = must_replace(s, "✅ v3.6.2 开源旗舰版安装完成！", "✅ v3.6.3 开源旗舰版安装完成！", "customize.sh done")
    return s


def patch_action_sh(s: str) -> str:
    return must_replace(s, "v3.6.2 · 快捷操作", "v3.6.3 · 快捷操作", "action.sh banner")


def patch_charge_lib(s: str) -> str:
    s = must_replace(
        s,
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.6.2",
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.6.3",
        "charge_lib header",
    )

    # P44c: 新增按 boot_id 追踪的单调出厂最大基线缓存 `.slow_node_max`
    old_probe_end = r"""  if [ -n "$_sbid" ]; then
    mkdir -p "${_scache%/*}" 2>/dev/null
    printf '%s|%s\n' "$_sbid" "${_found:-NONE}" > "${_scache}.tmp.$$" 2>/dev/null && mv -f "${_scache}.tmp.$$" "$_scache" 2>/dev/null || rm -f "${_scache}.tmp.$$" 2>/dev/null
  fi
  echo "$_found"
}

apply_slow_charge_ma() {
  ma="$1"
  orig="/data/adb/apple_k50u_toolbox/.orig_charge_limit"
  if [ "$ma" -gt 0 ] 2>/dev/null; then
    node=$(probe_slow_charge_node); [ -n "$node" ] || return 1
    cur=$(read_num "$node")
    _saved_u=""
    _ref_v="$cur"
    if [ -f "$orig" ]; then
      IFS='|' read -r _on _ov _ou < "$orig" 2>/dev/null
      case "$_ov" in ''|*[!0-9]*) _ov=0 ;; esac
      [ "$_ov" -gt "$_ref_v" ] 2>/dev/null && _ref_v="$_ov"
      _saved_u="$_ou"
    fi
    # P2-3: 仅依据节点原值量级与已存单位判定 uA/mA（删除恒为真的 battery/voltage_now 死代码）
    if [ "$_saved_u" = "mA" ]; then
      unit="mA"
    elif [ "$_saved_u" = "uA" ]; then
      unit="uA"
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
      # P42a: 若系统原厂(如 mi_thermald)当前已限得比目标更严，绝不反向抬高，也不误存临时低压值为出厂基线
      if [ "$cur" -gt 0 ] && [ "$target" -ge "$cur" ]; then
        return 2
      fi
      mkdir -p "${orig%/*}" 2>/dev/null
      printf '%s|%s|%s\n' "$node" "$cur" "$unit" > "$orig" 2>/dev/null && _created_orig=1
    else
      if [ "${_ov:-0}" -gt 0 ] && [ "$target" -gt "$_ov" ]; then
        target="$_ov"
      fi
    fi"""

    new_probe_end = r"""  if [ -n "$_sbid" ]; then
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
    fi"""
    return must_replace(s, old_probe_end, new_probe_end, "charge_lib P44c boot_max baseline protection")


def patch_toolbox_sh(s: str) -> str:
    # 1. P44b: 恢复 set_charge_backend 严格节点存在校验，杜绝假成功
    old_be = """  set_charge_backend)
    case "$ARG" in auto|bypass|night_charging|input_suspend|bat_suspend|charging_enabled|bat_chg_enabled)
      CHARGE_BACKEND="$ARG"; save_conf; apply_charge_policy_now; echo "OK: 后端已切为 $ARG" ;;
    *) echo "ERR: 无效后端 ($ARG)" >&2; exit 1 ;; esac ;;"""

    new_be = """  set_charge_backend)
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
    esac ;;"""
    s = must_replace(s, old_be, new_be, "toolbox P44b set_charge_backend strict node check")

    # 2. 版本号同步
    s = must_replace(s, '  echo "[$ts] ===== v3.6.2 BootFix 开始 =====" >> "$BOOTFIX_LOG"', '  echo "[$ts] ===== v3.6.3 BootFix 开始 =====" >> "$BOOTFIX_LOG"', "toolbox bootfix ver")
    s = must_replace(s, 'echo "=== 红米 K50U 充电底层探针 v3.6.2 ==="', 'echo "=== 红米 K50U 充电底层探针 v3.6.3 ==="', "toolbox probe ver")
    s = must_replace(s, 'echo "====== K50U 全机深度审计 v3.6.2 (${2:-0}/${1:-0} 启用) ======"', 'echo "====== K50U 全机深度审计 v3.6.3 (${2:-0}/${1:-0} 启用) ======"', "toolbox audit ver")
    s = must_replace(s, 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.6.2 已吸收，建议禁用）"', 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.6.3 已吸收，建议禁用）"', "toolbox audit legacy ver")
    s = must_replace(s, 'echo "=== K50U 果味一体套件 v3.6.2 全量诊断日志 ($(date 2>/dev/null)) ==="', 'echo "=== K50U 果味一体套件 v3.6.3 全量诊断日志 ($(date 2>/dev/null)) ==="', "toolbox export ver")
    s = must_replace(s, "重启后由 v3.6.2 接管！", "重启后由 v3.6.3 接管！", "toolbox disable legacy ver")
    return s


def patch_index_html(s: str) -> str:
    # 1. 版本号同步
    s = must_replace(s, "<title>K50U 终极深度优化中心 v3.6.2</title>", "<title>K50U 终极深度优化中心 v3.6.3</title>", "index.html title")
    s = must_replace(s, '<span class="ver-badge">v3.6.2</span>', '<span class="ver-badge">v3.6.3</span>', "index.html badge")
    s = must_replace(s, "v3.6.2 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "v3.6.3 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "index.html conflictBanner")
    s = must_replace(s, "控充引擎 v3.6.2（节点", "控充引擎 v3.6.3（节点", "index.html batTitle")
    s = must_replace(s, "Apple Ultimate Suite v3.6.2 ·", "Apple Ultimate Suite v3.6.3 ·", "index.html footer")

    # 2. P44d: 为睡眠窗增加 2×2 网格样式，1.3x/1.5x 系统大字体下完全不挤压折行 + 转义 &lt;80%
    s = must_replace(
        s,
        '  .segmented { margin-top: 11px; display: grid; grid-auto-flow: column; grid-auto-columns: 1fr; background: var(--seg-bg); padding: 3px; border-radius: 11px; gap: 2px; }',
        '  .segmented { margin-top: 11px; display: grid; grid-auto-flow: column; grid-auto-columns: 1fr; background: var(--seg-bg); padding: 3px; border-radius: 11px; gap: 2px; }\n  .segmented.seg-grid-2 { grid-auto-flow: row; grid-template-columns: repeat(2, 1fr); gap: 4px; }',
        "index.html P44d seg-grid-2 css",
    )
    s = must_replace(
        s,
        '          <div class="row-desc" id="sleepWinDesc">时段内 <80% 1.5A / ≥80% 1.0A，起床自动放行</div>\n        </div>\n      </div>\n      <div class="segmented" id="segSleepWin">',
        '          <div class="row-desc" id="sleepWinDesc">时段内 &lt;80% 1.5A / ≥80% 1.0A，起床自动放行</div>\n        </div>\n      </div>\n      <div class="segmented seg-grid-2" id="segSleepWin">',
        "index.html P44d segSleepWin 2x2 grid & escape",
    )
    return s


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
                zi = zipfile.ZipInfo(filename=rel, date_time=(2026, 11, 29, 21, 10, 0))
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
    parser = argparse.ArgumentParser(description="Build K50U Apple Ultimate Suite v3.6.3 from v3.6.2 OR standalone --from-dir")
    parser.add_argument("src", nargs="?", default=None, help="差分模式：源包路径 (默认 v3.6.2)")
    parser.add_argument("dst", nargs="?", default=None, help="差分模式：输出包路径 (默认 v3.6.3)")
    parser.add_argument("--from-dir", default="", help="整树模式：脱离旧包，直接从解压/开源源码目录打包")
    parser.add_argument("-o", "--output", default="", help="显式指定输出包路径（--from-dir 模式推荐）")
    parser.add_argument("--update-json", default=DEFAULT_UPDATE_JSON, help="写入 module.prop 的 KernelSU 在线更新 JSON 直链")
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
