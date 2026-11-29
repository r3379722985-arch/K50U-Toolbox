#!/usr/bin/env python3
"""
Apple_iOS_Ultimate_K50U_HyperOS4_KSU v3.5.3 -> v3.5.4 (P39 彻底闭环 P3-A 未插线状态与文案一致性) 无损合包与整树打包脚本
- 支持两种构建模式：
  1) 默认差分升级模式：从 v3.5.3 源包精确修补 6 个文本文件，其余 23 个文件逐字节原样拷贝
  2) 整目录源码打包模式：`--from-dir <模块源码目录>`，无需历史旧包即可直接打包
- 全部 ZipInfo 显式设置 create_system = 3 (Unix)，保证跨平台打包中央目录元数据一致 (P29)
- 支持可选参数 `--update-json <URL>` 自动注入 KernelSU 在线更新字段到 module.prop
- v3.5.4 变更清单（P39，闭环 v3.5.3 真机验收报告 P3-A 及连带发现的未插线状态反弹问题）：
  * P3-A1 (scripts/toolbox.sh):
      - `set_bypass 1` 与 `toggle_override`（开启方向）均为“拔线自动复位”的单次控充操作，此前未插线时
        会先写 `1` 并报成功，随后被 `service.sh` 的拔线巡检（`UNPLUG_STREAK >= 2`）在 20 秒内静默弹回 `0`。
        现改为未插线时直接诚实拒绝（`exit 1`）并提示先插线，WebUI 自动弹回开关不再假成功。
  * P3-A2 (scripts/toolbox.sh):
      - `set_slow_charge` 为持久策略（拔线不复位）：按实际插线与放行状态精确分支回执：
        · 未插线 -> `OK: 已记录夜间限流 ${ARG}mA，插上充电器后生效（当前未插线）`
        · 临时充满放行中 -> `OK: 已记录夜间限流 ${ARG}mA（临时充满放行中，取消后生效）`
        · 已插线且已写入节点 -> `OK: 夜间限流已生效 ${ARG}mA（节点 ${_scn}）`
      - `set_bypass 0` 在未插线时输出 `OK: 已取消手动停充（当前未插线）`
  * 版本号同步: 统一升级至 v3.5.4 (versionCode=46)
"""

import argparse
import hashlib
import zipfile
from pathlib import Path

DEFAULT_SRC = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.5.3_release.zip")
DEFAULT_DST = Path("Apple_iOS_Ultimate_K50U_HyperOS4_KSU_v3.5.4_release.zip")


def must_replace(text: str, old: str, new: str, label: str, expected_count: int = 1) -> str:
    cnt = text.count(old)
    if cnt != expected_count:
        raise SystemExit(f"[{label}] 锚点命中数异常: 期望 {expected_count}, 实际 {cnt}")
    return text.replace(old, new)


def patch_module_prop(s: str, update_json_url: str = "") -> str:
    s = must_replace(s, "version=v3.5.3\nversionCode=45", "version=v3.5.4\nversionCode=46", "module.prop ver")
    s = must_replace(s, "description=【v3.5.3 开源旗舰版】", "description=【v3.5.4 开源旗舰版】", "module.prop desc")
    if update_json_url:
        if "\nupdateJson=" in s:
            lines = [l for l in s.splitlines() if not l.startswith("updateJson=")]
            s = "\n".join(lines) + f"\nupdateJson={update_json_url}\n"
        else:
            s = s.rstrip("\n") + f"\nupdateJson={update_json_url}\n"
    return s


def patch_customize_sh(s: str) -> str:
    s = must_replace(s, '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.5.3"', '  iOS 极客一体中心 · K50U 终极深度优化套件 v3.5.4"', "customize.sh banner")
    s = must_replace(s, "已初始化 v3.5.3 零侵入默认配置", "已初始化 v3.5.4 零侵入默认配置", "customize.sh init")
    s = must_replace(s, "已保留现有配置并平滑升级至 v3.5.3", "已保留现有配置并平滑升级至 v3.5.4", "customize.sh upgrade")
    s = must_replace(s, "✅ v3.5.3 开源旗舰版安装完成！", "✅ v3.5.4 开源旗舰版安装完成！", "customize.sh done")
    return s


def patch_action_sh(s: str) -> str:
    return must_replace(s, "v3.5.3 · 快捷操作", "v3.5.4 · 快捷操作", "action.sh banner")


def patch_charge_lib(s: str) -> str:
    return must_replace(
        s,
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.5.3",
        "# K50U (diting / SM8475 / qcom-battery) Charging & Sensor Library v3.5.4",
        "charge_lib header",
    )


def patch_toolbox_sh(s: str) -> str:
    # 1. P3-A2: set_slow_charge 按未插线 / 临时充满放行 / 已插线实写 三分支诚实回执
    old_sc = """      1000|1500|2000)
        _scn=$(probe_slow_charge_node)
        if [ -z "$_scn" ]; then
          echo "ERR: 当前内核无可用可写限流节点（如 usb/current_max 为只读 0444）" >&2; exit 1
        fi
        if [ "$(is_cable_attached)" = "1" ] && [ "$OVERRIDE_FULL" != "1" ]; then
          if ! apply_slow_charge_ma "$ARG"; then
            echo "ERR: 写入限流节点 (${_scn}) 失败，未修改配置" >&2; exit 1
          fi
        fi
        SLOW_CHARGE_MA="$ARG"; save_conf
        echo "OK: 夜间限流已设为 ${ARG}mA（节点 ${_scn}）" ;;"""

    new_sc = """      1000|1500|2000)
        _scn=$(probe_slow_charge_node)
        if [ -z "$_scn" ]; then
          echo "ERR: 当前内核无可用可写限流节点（如 usb/current_max 为只读 0444）" >&2; exit 1
        fi
        _ca=$(is_cable_attached)
        if [ "$_ca" = "1" ] && [ "$OVERRIDE_FULL" != "1" ]; then
          if ! apply_slow_charge_ma "$ARG"; then
            echo "ERR: 写入限流节点 (${_scn}) 失败，未修改配置" >&2; exit 1
          fi
          SLOW_CHARGE_MA="$ARG"; save_conf
          echo "OK: 夜间限流已生效 ${ARG}mA（节点 ${_scn}）"
        else
          SLOW_CHARGE_MA="$ARG"; save_conf
          if [ "$_ca" = "0" ]; then
            echo "OK: 已记录夜间限流 ${ARG}mA，插上充电器后生效（当前未插线）"
          else
            echo "OK: 已记录夜间限流 ${ARG}mA（临时充满放行中，取消后生效）"
          fi
        fi ;;"""
    s = must_replace(s, old_sc, new_sc, "toolbox P3-A2 set_slow_charge honest unplugged/override wording")

    # 2. P3-A1: set_bypass 1 与 toggle_override（开启）未插线时直接拒绝，杜绝被 service.sh 拔线巡检 20 秒内静默弹回 0
    old_byp = """  set_bypass)
    case "$ARG" in
      1)
        _bcap=$(read_num /sys/class/power_supply/battery/capacity)
        if [ "$(is_cable_attached)" = "1" ] && [ "$_bcap" -gt 0 ] && [ "$_bcap" -le 15 ]; then
          echo "ERR: 电量仅 ${_bcap}%（≤15% 防关机保护红线），已拒绝开启旁路停充" >&2; exit 1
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
        BYPASS_FORCE=0; save_conf; apply_charge_policy_now; echo "OK: 已恢复正常充电" ;;
      *) echo "ERR: 无效参数" >&2; exit 1 ;;
    esac ;;
  toggle_override)
    if [ "$OVERRIDE_FULL" = "1" ]; then OVERRIDE_FULL=0; save_conf; apply_charge_policy_now; echo "🔒 已取消临时充满"
    else OVERRIDE_FULL=1; BYPASS_FORCE=0; save_conf; apply_charge_policy_now; echo "🔓 已开启临时充满（拔线自动复位）"; fi ;;"""

    new_byp = """  set_bypass)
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
    fi ;;"""
    s = must_replace(s, old_byp, new_byp, "toolbox P3-A1 set_bypass & toggle_override unplugged guard")

    # 3. 版本号同步
    s = must_replace(s, '  echo "[$ts] ===== v3.5.3 BootFix 开始 =====" >> "$BOOTFIX_LOG"', '  echo "[$ts] ===== v3.5.4 BootFix 开始 =====" >> "$BOOTFIX_LOG"', "toolbox bootfix ver")
    s = must_replace(s, 'echo "=== 红米 K50U 充电底层探针 v3.5.3 ==="', 'echo "=== 红米 K50U 充电底层探针 v3.5.4 ==="', "toolbox probe ver")
    s = must_replace(s, 'echo "====== K50U 全机深度审计 v3.5.3 (${2:-0}/${1:-0} 启用) ======"', 'echo "====== K50U 全机深度审计 v3.5.4 (${2:-0}/${1:-0} 启用) ======"', "toolbox audit ver")
    s = must_replace(s, 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.5.3 已吸收，建议禁用）"', 'is_module_active "$lm" && echo "  ⚠️ $lm 仍启用（v3.5.4 已吸收，建议禁用）"', "toolbox audit legacy ver")
    s = must_replace(s, 'echo "=== K50U 果味一体套件 v3.5.3 全量诊断日志 ($(date 2>/dev/null)) ==="', 'echo "=== K50U 果味一体套件 v3.5.4 全量诊断日志 ($(date 2>/dev/null)) ==="', "toolbox export ver")
    s = must_replace(s, "重启后由 v3.5.3 接管！", "重启后由 v3.5.4 接管！", "toolbox disable legacy ver")
    return s


def patch_index_html(s: str) -> str:
    s = must_replace(s, "<title>K50U 终极深度优化中心 v3.5.3</title>", "<title>K50U 终极深度优化中心 v3.5.4</title>", "index.html title")
    s = must_replace(s, '<span class="ver-badge">v3.5.3</span>', '<span class="ver-badge">v3.5.4</span>', "index.html badge")
    s = must_replace(s, "v3.5.3 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "v3.5.4 已整合开机动画、zz_bootfix 与 zz_doze_unwl", "index.html conflictBanner")
    s = must_replace(s, "控充引擎 v3.5.3（节点", "控充引擎 v3.5.4（节点", "index.html batTitle")
    s = must_replace(s, "Apple Ultimate Suite v3.5.3 ·", "Apple Ultimate Suite v3.5.4 ·", "index.html footer")
    return s


def pack_from_directory(src_dir: Path, dst_zip: Path, update_json_url: str = "") -> None:
    assert src_dir.is_dir(), f"未找到源码目录: {src_dir}"
    skip_dirs = {".git", ".github", "__pycache__", ".vscode", ".idea"}
    skip_names = {".DS_Store", "Thumbs.db", "update.json", ".gitignore", "README.md", "NOTICE.md", "CHANGELOG.md", "LICENSE"}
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
    assert all_files, f"源码目录为空: {src_dir}"
    with zipfile.ZipFile(dst_zip, "w", compression=zipfile.ZIP_DEFLATED) as zout:
        for fp in all_files:
            rel = fp.relative_to(src_dir).as_posix()
            data = fp.read_bytes()
            if rel == "module.prop" and update_json_url:
                txt = data.decode("utf-8").replace("\r\n", "\n")
                lines = [l for l in txt.splitlines() if not l.startswith("updateJson=")]
                data = ("\n".join(lines) + f"\nupdateJson={update_json_url}\n").encode("utf-8")
            elif rel.endswith((".sh", ".html", ".prop")):
                assert b"\r" not in data, f"{rel} 含非法 CR"
            zi = zipfile.ZipInfo(filename=rel, date_time=(2026, 11, 29, 17, 50, 0))
            zi.create_system = 3
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = (0o100755 if rel.endswith(".sh") else 0o100644) << 16
            zout.writestr(zi, data)
    zip_md5 = hashlib.md5(dst_zip.read_bytes()).hexdigest()
    print(f"OK: 已从目录 {src_dir} 独立打包生成 {dst_zip}")
    print(f"    entries={len(all_files)} | size={dst_zip.stat().st_size} B | md5={zip_md5}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Build K50U Apple Ultimate Suite v3.5.4 (patch from v3.5.3 OR standalone --from-dir)")
    parser.add_argument("src", nargs="?", default=str(DEFAULT_SRC), help="源包路径 (v3.5.3)")
    parser.add_argument("dst", nargs="?", default=str(DEFAULT_DST), help="输出包路径 (v3.5.4)")
    parser.add_argument("--from-dir", default="", help="可选：脱离旧包，直接从解压/开源源码目录打包")
    parser.add_argument("--update-json", default="", help="可选：写入 module.prop 的 KernelSU 在线更新 JSON 直链")
    parser.add_argument("--out", default="", help="可选：--from-dir 模式的输出 zip 路径")
    args = parser.parse_args()

    if args.from_dir.strip():
        if args.out.strip():
            out_path = Path(args.out.strip())
        elif args.dst != str(DEFAULT_DST):
            out_path = Path(args.dst)
        else:
            out_path = Path(DEFAULT_DST)
        if args.src != str(DEFAULT_SRC):
            raise SystemExit(
                f"目录模式不接受把第一个位置参数当输出（收到 {args.src}）。"
                "请用 --out <路径> 或第二个位置参数指定输出，避免误覆盖源包。"
            )
        pack_from_directory(Path(args.from_dir.strip()), out_path, args.update_json.strip())
        return
    dst_zip = Path(args.dst)

    src_zip = Path(args.src)
    assert src_zip.is_file(), f"未找到源包: {src_zip}"
    if src_zip.resolve() == dst_zip.resolve():
        raise SystemExit("源包与输出路径相同，会截断并毁掉源包，请换一个输出文件名")

    patchers = {
        "module.prop": lambda s: patch_module_prop(s, args.update_json.strip()),
        "customize.sh": patch_customize_sh,
        "action.sh": patch_action_sh,
        "scripts/charge_lib.sh": patch_charge_lib,
        "scripts/toolbox.sh": patch_toolbox_sh,
        "webroot/index.html": patch_index_html,
    }

    with zipfile.ZipFile(src_zip, "r") as zin, zipfile.ZipFile(dst_zip, "w", compression=zipfile.ZIP_DEFLATED) as zout:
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

    zip_md5 = hashlib.md5(dst_zip.read_bytes()).hexdigest()
    print(f"OK: 已无损生成 {dst_zip}")
    print(f"    size={dst_zip.stat().st_size} B | md5={zip_md5}")
    print(f"    精确修补 {len(patched)} 个文本文件，{len(untouched)} 个文件逐字节原样拷贝")
    print(f"    bootanimation.zip md5={dst_hashes['assets/bootanimation.zip']}")
    if args.update_json.strip():
        print(f"    updateJson={args.update_json.strip()}")


if __name__ == "__main__":
    main()
