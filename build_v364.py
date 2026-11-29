#!/usr/bin/env python3
"""
Apple_iOS_Ultimate_K50U_HyperOS4_KSU v3.6.3 -> v3.6.4 (P45 P3 让行关闭措辞闭环 + 开机冷态满速基线预热终版)
无损合包与整树打包脚本
- 基于已真机验绿的 v3.6.3 源包精确修补 7 个文本文件，其余 22 个二进制资产逐字节原样拷贝
- 继承全套防毁包护栏（src==dst/samefile 拦截、--from-dir 禁位置参数与目录内输出、原子临时写入）
- 全部 ZipInfo 显式设置 create_system = 3 (Unix)，保证跨平台打包中央目录元数据一致 (P29)
- v3.6.4 变更清单（P45，彻底清零 v3.6.3 真机验收最后 1 条 P3 与冷启动预热）：
  * P45a (scripts/toolbox.sh — 修复让行后关闭限流的 P3 措辞):
      - `set_slow_charge 0` 在调用 `apply_smart_slow_charge` 前记录 `_had_orig`（是否存在 `.orig_charge_limit`）；
      - 若此前原厂更严已自动让行（模块从未改写硬件节点、无 `.orig_charge_limit`），关闭手动限流时
        诚实回报 `OK: 手动限流已关闭（节点未被模块改动，无需还原）`，不再误说「并恢复原值」；
      - 确实改写过节点并完成还原时，仍准确输出 `OK: 手动限流已关闭并恢复原值`。
  * P45b (service.sh — 开机冷态预热 `.slow_node_cache` 与 `.slow_node_max`):
      - 守护进程完成 `sys.boot_completed=1` 初始化后执行一次 `probe_slow_charge_node >/dev/null 2>&1`，
        在机身未触发 `mi_thermald` 温控降流前抢先锁住出厂真满速基线（如 `6000000|uA`）并预热节点缓存，
        同时让首次打开 WebUI 的冷同步更快。
  * 版本号同步: 统一升级至 v3.6.4 (versionCode=52)，默认内置仓库 updateJson
"""

import argparse
import hashlib
import os
import zipfile
from pathlib import Path

DEFAULT_SRC = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.6.3_release.zip")
DEFAULT_DST = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.6.4_release.zip")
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
    s = must_replace(s, "version=v3.6.3\nversionCode=51", "version=v3.6.4\nversionCode=52", "module.prop ver")
    s = must_replace(s, "description=【v3.6.3 开源旗舰版】", "description=【v3.6.4 开源旗舰版】", "module.prop desc")
    url = (update_json_url or DEFAULT_UPDATE_JSON).strip()
    if url:
        lines = [l for l in s.splitlines() if not l.startswith("updateJson=")]
        s = "\n".join(lines) + f"\nupdateJson={url}\n"
    return s


def patch_customize_sh(s: str) -> str:
    s = must_replace(s, '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.6.3"', '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.6.4"', "customize.sh banner")
    s = must_replace(s, "已初始化 v3.6.3 零侵入默认配置", "已初始化 v3.6.4 零侵入默认配置", "customize.sh init")
    s = must_replace(s, "已保留现有配置并平滑升级至 v3.6.3", "已保留现有配置并平滑升级至 v3.6.4", "customize.sh upgrade")
    s = must_replace(s, "✅ v3.6.3 开源旗舰版安装完成！", "✅ v3.6.4 开源旗舰版安装完成！", "customize.sh done")
    return s


def patch_action_sh(s: str) -> str:
    return must_replace(s, "v3.6.3 · 快捷操作", "v3.6.4 · 快捷操作", "action.sh banner")


def patch_service_sh(s: str) -> str:
    # P45b: 开机冷态预热 .slow_node_cache 与 .slow_node_max，抢先捕获出厂未降流满速基线
    old_boot = '[ "$BOOTFIX_ENABLE" = "1" ] && [ -f "$CONF_DIR/bootfix_tasks.conf" ] && sh "$TOOLBOX" run_bootfix >/dev/null 2>&1'
    new_boot = (
        '[ "$BOOTFIX_ENABLE" = "1" ] && [ -f "$CONF_DIR/bootfix_tasks.conf" ] && sh "$TOOLBOX" run_bootfix >/dev/null 2>&1\n'
        'probe_slow_charge_node >/dev/null 2>&1'
    )
    return must_replace(s, old_boot, new_boot, "service.sh P45b cold-boot slow_node_max warmup")


def patch_charge_lib(s: str) -> str:
    return must_replace(
        s,
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.6.3",
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.6.4",
        "charge_lib header",
    )


def patch_toolbox_sh(s: str) -> str:
    # 1. P45a: set_slow_charge 0 区分是否实际改写过节点（有无 .orig_charge_limit）
    old_sc0 = """        if [ "$(is_cable_attached)" = "1" ]; then
          _sc_cap=$(read_num /sys/class/power_supply/battery/capacity)
          _sc_temp=$(read_num /sys/class/power_supply/battery/temp)
          apply_smart_slow_charge 0 "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL"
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

    new_sc0 = """        if [ "$(is_cable_attached)" = "1" ]; then
          _had_orig=0; [ -f "$CONF_DIR/.orig_charge_limit" ] && _had_orig=1
          _sc_cap=$(read_num /sys/class/power_supply/battery/capacity)
          _sc_temp=$(read_num /sys/class/power_supply/battery/temp)
          apply_smart_slow_charge 0 "$STEP_THERMAL_LIMIT" "$SLEEP_CHARGE_WIN" "$_sc_cap" "$_sc_temp" "$OVERRIDE_FULL"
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
          fi"""
    s = must_replace(s, old_sc0, new_sc0, "toolbox P45a honest set_slow_charge 0 when no orig")

    # 2. 版本号同步
    s = must_replace(s, '  echo "[$ts] ===== v3.6.3 BootFix 开始 =====" >> "$BOOTFIX_LOG"', '  echo "[$ts] ===== v3.6.4 BootFix 开始 =====" >> "$BOOTFIX_LOG"', "toolbox bootfix ver")
    s = must_replace(s, 'echo "=== 红米 K50U 充电底层探针 v3.6.3 ==="', 'echo "=== 红米 K50U 充电底层探针 v3.6.4 ==="', "toolbox probe ver")
    s = must_replace(s, 'echo "====== K50U 全机深度审计 v3.6.3 (${2:-0}/${1:-0} 启用) ======"', 'echo "====== K50U 全机深度审计 v3.6.4 (${2:-0}/${1:-0} 启用) ======"', "toolbox audit ver")
    s = must_replace(s, 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.6.3 已吸收，建议禁用）"', 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.6.4 已吸收，建议禁用）"', "toolbox audit legacy ver")
    s = must_replace(s, 'echo "=== K50U 果味一体套件 v3.6.3 全量诊断日志 ($(date 2>/dev/null)) ==="', 'echo "=== K50U 果味一体套件 v3.6.4 全量诊断日志 ($(date 2>/dev/null)) ==="', "toolbox export ver")
    s = must_replace(s, "重启后由 v3.6.3 接管！", "重启后由 v3.6.4 接管！", "toolbox disable legacy ver")
    return s


def patch_index_html(s: str) -> str:
    s = must_replace(s, "<title>K50U 终极深度优化中心 v3.6.3</title>", "<title>K50U 终极深度优化中心 v3.6.4</title>", "index.html title")
    s = must_replace(s, '<span class="ver-badge">v3.6.3</span>', '<span class="ver-badge">v3.6.4</span>', "index.html badge")
    s = must_replace(s, "v3.6.3 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "v3.6.4 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "index.html conflictBanner")
    s = must_replace(s, "控充引擎 v3.6.3（节点", "控充引擎 v3.6.4（节点", "index.html batTitle")
    s = must_replace(s, "Apple Ultimate Suite v3.6.3 ·", "Apple Ultimate Suite v3.6.4 ·", "index.html footer")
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
                zi = zipfile.ZipInfo(filename=rel, date_time=(2026, 11, 29, 21, 30, 0))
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
    parser = argparse.ArgumentParser(description="Build K50U Apple Ultimate Suite v3.6.4 from v3.6.3 OR standalone --from-dir")
    parser.add_argument("src", nargs="?", default=None, help="差分模式：源包路径 (默认 v3.6.3)")
    parser.add_argument("dst", nargs="?", default=None, help="差分模式：输出包路径 (默认 v3.6.4)")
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
