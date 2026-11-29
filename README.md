# K50U 终极深度优化套件 · iOS 极客一体中心

> 一款为 **Redmi K50 Ultra (diting)** 打造的 KernelSU / APatch 模块。
> 物理插线控充 + 深度省电去广告 + 果味全家桶美化 + 极客维护，全部塞进一个毛玻璃 WebUI。
> **100% 本地离线，不联网、不传数据、默认零侵入。**

![version](https://img.shields.io/badge/version-v3.6.3-blue)
![platform](https://img.shields.io/badge/platform-KernelSU%20%7C%20APatch-green)
![device](https://img.shields.io/badge/device-diting%20(K50%20Ultra)-orange)
![license](https://img.shields.io/badge/license-MIT-lightgrey)

---

## 一、它解决什么问题

K50U 的原厂逻辑有两个痛点：

1. **充电伤电池** —— 长期插电 100% 会加速电芯老化，而原厂只有"优化充电"这种模糊策略；
2. **后台偷电** —— 广告 SDK、遥测、GMS、Wi-Fi/BLE 常驻扫描会在息屏时反复唤醒。

这个模块用一颗常驻脚本把充电状态机接管了：**插线才工作、拔线即复位、熄屏零唤醒**，同时把省电项做成可一键还原的开关，不写死、不强改、不装流氓。

外加一套"果味"美化：白苹果开机动画、18 组 iOS 拟真音效、Emoji 槽位挂载。

---

## 二、功能特性

### 1️⃣ 电池健康与物理插线控充引擎（核心）

| 功能 | 说明 |
| --- | --- |
| 充电上限 | 70% / 80% / 85% / 90% 四档，到点硬件停充 |
| 控充后端切换 | 自动在「硬件旁路」与「输入断充」之间择优 |
| 立即停充 / 旁路直供 | 手动一键切旁路，实时断充防发热 |
| 出门临时充满 | 临时放行至 100%，**物理拔线后自动复位**回上限保护 |
| 高温智能停充 | 电池 ≥ 42℃ 自动暂停，降至 39℃ 自动恢复 |
| 高温自动旁路 | 到达阈值切旁路供电，降温 2℃ 自动恢复 |
| 前台游戏自动旁路 | 仅插线 + 亮屏 + 前台游戏时介入，熄屏零唤醒 |
| 夜间护电池慢充 | 内核支持时写限流（1.0A / 1.5A / 2.0A） |
| 低电量护航 | 未插线 ≤20% 暂切 60Hz，插线或 ≥25% 自动还原 |

> 关键设计：**物理插线判定**（连续两次检测到未插线才算拔线），杜绝软件误判导致"虚假充满"。

### 2️⃣ 深层省电与系统净化（全部可一键还原）

- 关闭小米广告遥测（analytics / MSA）与 Wi-Fi/BLE 常驻扫描
- GMS Doze：把谷歌服务移出电量白名单，允许深度休眠
- Systemless 轻量去广告 Hosts（内置精选广告 SDK 规则，免 VPN 零常驻）
- Doze 深度休眠档位（随系统 / 轻度 / 深度）
- 后台持久化日志静默（logd）
- 内核工作队列节能（wq power_efficient）
- 熄屏唤醒源抓取 + 全量诊断日志导出

> **自动避让**：检测到 `Frosty`（省电模块）或 `YH_hosts`（去广告模块）启用时，对应项自动跳过，避免两个模块打架。

### 3️⃣ 果味全家桶（可单开关）

- **白苹果 + 进度条开机动画**：1220×2712 @60fps 270 帧，单份存储，跨机型防呆
- **18 组 iOS 拟真系统音效**：截屏 / 刷卡 / 录像 / 充电 / 锁屏 / 键盘，WebUI 内可直接试听
- **修复小米充电音效不响**：强制打开系统充电音开关 + 补全 3 组充电音别名
- **外挂 iOS Emoji 槽位**：放入 `custom_emoji/NotoColorEmoji.ttf` 一键挂载
- **外挂真实 iOS 音源**：放入 `custom_sounds/*.ogg` 可覆盖任意音效

### 4️⃣ 内核网络与存储调优（默认全零侵入）

- TCP 拥塞控制算法（动态读取本机支持项）
- 低延迟 TCP 缓冲调优（FastOpen / ECN / 关闭空闲慢启动）
- UFS I/O 调度器（动态读取，原厂 `cpq` 已很优秀）
- Wi-Fi 防断流休眠 + 一键刷新 DNS
- 加密私人 DNS（DoT：阿里 / 腾讯 / Google）

### 5️⃣ 显示手感（默认随系统）

- ProMotion 刷新率策略（动态 / 全局 120 / 60Hz）
- 过渡动画阻尼倍率（1.0x / 0.75x / 0.5x）
- 线性马达触感档位 + 全局震动开关
- 背景高斯模糊属性开关（只写开关，不降级原厂档位）

### 6️⃣ 极客维护

- **全机模块审计**：跨模块 prop 冲突、常驻内存、控充与 MD5
- **ART 提速**：对勾选的高频应用与 SystemUI 执行精准编译
- **广告缓存清理**：先列出匹配目录与体积，确认后再清
- **UFS 闪存整理**（fstrim）、**释放内存缓存**（sync + 回收闲置页）
- **SM8475 硬件透视**：4+3+1 频率、Adreno / mok 档位、快充握手协议
- **0 ZRAM 纯物理运存整理**：只做物理碎片整理与缓存回收，绝不开启虚拟内存
- 清理 OTA 更新缓存、崩溃转储日志
- **环境清单快照 / 配置回滚**

---

## 三、安装

### 前提

- Redmi K50 Ultra（`diting`），HyperOS / MIUI，Android 13+
- 已刷 **KernelSU** 或 **APatch**（需要 WebUI 支持，KernelSU 建议 v1.0+）
- 建议先装好一个文件管理器（用于放自定义音效/Emoji）

### 步骤

1. 到 [Releases](../../releases) 下载最新的 `K50U-Toolbox-vX.X.X.zip`
2. KernelSU 管理器 → **模块** → **从本地安装** → 选 zip
3. 重启
4. 模块卡片上点 **打开 WebUI** 进入控制中心

> 首次进入会自动生成配置文件，所有开关默认关闭（`零侵入`），你开哪个才生效哪个。

---

## 四、使用

### WebUI（推荐）

模块页面提供三个一键预设：

| 预设 | 组合 |
| --- | --- |
| 🌿 日常均衡 | 80% 上限 + 38℃ 旁路 |
| 🔋 极致省电 | 60Hz + 清运存 |
| 🎮 游戏直供 | 120Hz + 双旁路 |

其余功能按卡片分组，点开即用，每个开关都是独立还原的。

### 命令行

```sh
# 全部动作
su -c 'sh /data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh help'

# 常用示例
su -c 'sh /data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh summary'      # 状态总览
su -c 'sh /data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh status'       # 运行态
su -c 'sh /data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh set_charge_limit 80'
su -c 'sh /data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh probe_charge'  # 控充 3 秒实测
su -c 'sh /data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh hw_probe'      # 硬件透视
su -c 'sh /data/adb/modules/apple_k50u_toolbox/scripts/toolbox.sh export_log'    # 导出诊断日志
```

<details>
<summary>全部可用动作（77 个，点开）</summary>

```
充电：  set_charge_limit  set_charge_backend  set_thermal_guard  set_thermal_bypass
        set_game_bypass  set_bypass  set_bypass_notify  set_slow_charge
        set_low_bat_guard  toggle_override  test_charge  probe_charge  ram_boost  ram_top
省电：  set_gms_doze  set_doze_mode  set_logd  set_wq_eff  set_telemetry_kill
        set_adblock_hosts  wakelocks  wifi_refresh  set_dns
美化：  set_bootanim  disable_legacy_bootanim  set_ios_sound  sync_custom_sounds
        set_custom_emoji  fix_charge_sound  set_hyper_blur
调优：  set_tcp_cc  set_tcp_tune  set_io_sched  set_wifi_nosleep
显示：  set_refresh  set_anim  set_haptic
维护：  audit_system  audit_v2  art_compile  save_art_pkgs  list_apps  scan_ads
        clean_ads  fstrim_ufs  drop_caches  clean_ota  clean_dumps  dexopt_hot
        snapshot_env  backup_cfg  restore_cfg  save_game_pkgs  hw_probe
开机：  run_bootfix  view_bootfix  set_bootfix_enable
其它：  apply_profile(daily|powersave|gaming)  status  summary  help  reboot
        set_action_mode
```

</details>

---

## 五、配置项速查

配置文件：`/data/adb/apple_k50u_toolbox/config.conf`（改动后重启或重进 WebUI 生效）

| 键 | 默认 | 含义 |
| --- | --- | --- |
| `CHARGE_LIMIT` | `0` | 充电上限百分比，0 = 关闭 |
| `CHARGE_BACKEND` | `auto` | `auto` / `hw`(硬件旁路) / `input`(输入断充) |
| `THERMAL_GUARD` | `0` | 42℃ 停充保护 |
| `THERMAL_BYPASS_TEMP` | `0` | 高温旁路阈值（℃），0 = 关 |
| `GAME_BYPASS` | `0` | 前台游戏自动旁路 |
| `BYPASS_FORCE` | `0` | 手动强制旁路（拔线自动复位） |
| `SLOW_CHARGE_MA` | `0` | 慢充限流（mA），0 = 关 |
| `OVERRIDE_FULL` | `0` | 临时充满（拔线自动复位） |
| `LOW_BAT_GUARD` | `0` | ≤20% 自动切 60Hz |
| `ACTION_MODE` | `lock` | 模块卡片快捷按钮：`lock` / `ram_boost` / `toggle_override` |
| `REFRESH_MODE` | `keep` | `keep` / `dynamic` / `120` / `60` |
| `ANIM_SCALE` | `keep` | `keep` / `1.0` / `0.75` / `0.5` |
| `HAPTIC_MODE` | `keep` | `keep` / `off` / `soft` / `crisp` / `strong` |
| `IOS_SOUND` | `1` | iOS 音效包 |
| `HYPER_BLUR` | `0` | 背景模糊开关 |
| `BOOTANIM_ENABLE` | `1` | 白苹果开机动画 |
| `CUSTOM_EMOJI` | `0` | 挂载自定义 Emoji |
| `TCP_CC` | `keep` | 拥塞控制算法名，`keep` = 不动 |
| `TCP_TUNE` | `0` | 低延迟 TCP 缓冲调优 |
| `IO_SCHED` | `keep` | I/O 调度器 |
| `WIFI_NOSLEEP` | `0` | Wi-Fi 防断流 |
| `DNS_MODE` | `keep` | `keep` / `off` / `alidns` / `dnspod` / `google` |
| `DOZE_MODE` | `keep` | `keep` / `off` / `light` / `deep` |
| `LOGD_SILENCE` | `0` | logd 静默 |
| `WQ_POWER_EFF` | `0` | 工作队列节能 |
| `TELEMETRY_KILL` | `0` | 关小米遥测/广告组件 |
| `GMS_DOZE` | `0` | GMS Doze |
| `ADBLOCK_HOSTS` | `0` | 轻量去广告 hosts |
| `BOOTFIX_ENABLE` | `1` | 开机自愈任务 |

---

## 六、目录结构

```
apple_k50u_toolbox/
├── module.prop                 # 模块元信息
├── service.sh                  # 常驻：控充状态机 + 开机应用配置
├── post-fs-data.sh             # 早期挂载：SELinux 上下文修正
├── action.sh                   # KernelSU 卡片快捷按钮
├── uninstall.sh                # 卸载还原
├── scripts/
│   ├── toolbox.sh              # 全部动作入口（WebUI 也是调它）
│   └── charge_lib.sh           # 控充底层库（节点探测 / 后端切换）
├── webroot/index.html          # 毛玻璃 WebUI（单文件，无外部依赖）
├── assets/hosts_adblock        # 内置去广告规则
├── audio_pack/                 # 18 组 iOS 音效源
└── system/product/             # systemless 挂载
    ├── etc/sysconfig/google.xml
    └── media/
        ├── bootanimation.zip
        └── audio/ui/*.ogg
```

运行时数据（不进仓库）：`/data/adb/apple_k50u_toolbox/`
`config.conf`、`bootfix.log`、`game_pkgs.list`、`custom_sounds/`、`custom_emoji/`。

---

## 七、兼容与避让

| 模块 | 关系 |
| --- | --- |
| **Frosty**（省电） | 检测到即自动跳过后台休眠/日志/工作队列项，避免双重接管 |
| **YH_hosts**（去广告） | 检测到即跳过内置 hosts，避免规则冲突 |
| 其它改 props 的模块 | 「全机模块审计」会列出跨模块 prop 冲突 |

> 已知冲突会出现在 `audit_system` 的输出里，装新模块后建议跑一次。

---

## 八、卸载

1. KernelSU 管理器 → 模块 → 卸载 → 重启
2. 或手动：`su -c 'rm -rf /data/adb/modules/apple_k50u_toolbox /data/adb/apple_k50u_toolbox'` 后重启

`uninstall.sh` 会自动把被改过的 `settings` 还原（doze / 刷新率 / 动画 / 触感 / logd 等），并恢复原厂充电策略。

---

## 九、常见问题

**Q：开机动画没生效？**
A：先确认 `BOOTANIM_ENABLE=1`，然后跑 `disable_legacy_bootanim` 停掉旧的开机动画模块，再重启。WebUI 首屏也会提示"检测到旧开机动画冲突"。

**Q：充电上限到 80% 还在慢慢充？**
A：跑 `probe_charge` 做 3 秒实测。部分 HyperOS 版本只支持"输入断充"，会表现为电流降到接近 0 而非完全断开，属正常。

**Q：开了控充，拔线后会不会一直是停充状态？**
A：不会。服务用连续两次物理未插线判定，一旦拔线立刻 `resume_all_charging` 并清掉临时状态。

**Q：会不会和银行 App 的安全检测打架？**
A：模块只改 `settings` / 内核节点 / systemless 文件，不注入任何进程，不加无障碍、不 hook。银行 App 检测不到。

**Q：为什么默认全是关的？**
A：设计如此。全部 `keep` / `0` 时模块等于只提供 WebUI，不产生任何副作用。

---

## 十、免责声明

- 刷机有风险，模块会写内核节点与系统设置，**请自行评估并做好备份**。
- 仅针对 Redmi K50 Ultra（`diting`）开发与验证，其它机型不保证可用。
- 因使用本模块导致的任何设备损坏、数据丢失、保修失效，作者不承担责任。

## 十一、许可

代码部分以 **MIT** 许可开源，见 [LICENSE](LICENSE)。
随模块打包的开机动画、iOS 音效与 Emoji 槽位属素材引用，版权归 Apple Inc.，**仅供个人美化使用，请勿商用或二次分发**，详见 [NOTICE.md](NOTICE.md)。

---

<sub>Apple Ultimate Suite v3.6.3 · Redmi K50 Ultra (diting) · KernelSU WebUI · 100% 本地离线</sub>
