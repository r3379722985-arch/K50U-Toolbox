#!/system/bin/sh
ui_print "*************************************************"
ui_print "  iOS 极客一体中心 · K50U 终极深度优化套件 v3.7.2"
ui_print "  控充旁路 + 合一自愈 + 0 ZRAM 优化 + 原声试听   "
ui_print "*************************************************"

CONF_DIR="/data/adb/apple_k50u_toolbox"
CONF_FILE="$CONF_DIR/config.conf"
CUSTOM_SOUNDS="$CONF_DIR/custom_sounds"
CUSTOM_EMOJI_FILE="$CONF_DIR/custom_emoji/NotoColorEmoji.ttf"
CUSTOM_HOSTS_FILE="$CONF_DIR/custom_hosts"
BOOTFIX_TASKS="$CONF_DIR/bootfix_tasks.conf"
PERSIST_GXML="$CONF_DIR/google.xml"
GAME_PKGS_FILE="$CONF_DIR/game_pkgs.list"
ART_PKGS_FILE="$CONF_DIR/art_pkgs.list"
mkdir -p "$CUSTOM_SOUNDS" "$CONF_DIR/custom_emoji"

DEFAULTS="BOOTANIM_ENABLE=1 CHARGE_LIMIT=0 CHARGE_BACKEND=auto THERMAL_GUARD=0 THERMAL_BYPASS_TEMP=0 GAME_BYPASS=0 BYPASS_FORCE=0 BYPASS_NOTIFY=0 SLOW_CHARGE_MA=0 OVERRIDE_FULL=0 ACTION_MODE=lock LOW_BAT_GUARD=0 BOOTFIX_ENABLE=1 REFRESH_MODE=keep ANIM_SCALE=keep HAPTIC_MODE=keep IOS_SOUND=1 CUSTOM_EMOJI=0 HYPER_BLUR=0 TCP_CC=keep TCP_TUNE=0 IO_SCHED=keep WIFI_NOSLEEP=0 DNS_MODE=keep DOZE_MODE=keep LOGD_SILENCE=0 WQ_POWER_EFF=0 TELEMETRY_KILL=0 GMS_DOZE=0 ADBLOCK_HOSTS=0 STEP_THERMAL_LIMIT=0 THERMAL_TARGET_TEMP=0 SLEEP_CHARGE_WIN=off"

DEV_CODE=$(getprop ro.product.device 2>/dev/null)
[ -z "$DEV_CODE" ] && DEV_CODE=$(getprop ro.product.vendor.device 2>/dev/null)
IS_DITING=0
case "$DEV_CODE" in
  diting|ditingp) IS_DITING=1 ;;
esac

if [ ! -f "$CONF_FILE" ]; then
  : > "$CONF_FILE"
  for kv in $DEFAULTS; do
    if [ "$IS_DITING" = "0" ] && [ "$kv" = "BOOTANIM_ENABLE=1" ]; then
      echo "BOOTANIM_ENABLE=0" >> "$CONF_FILE"
    else
      echo "$kv" >> "$CONF_FILE"
    fi
  done
  if [ "$IS_DITING" = "0" ]; then
    ui_print "⚠️ 检测到当前设备为 ${DEV_CODE:-unknown}（非 K50U diting）"
    ui_print "- 为防 1220×2712 开机动画比例异常，已自动关闭内置动画挂载（可在 WebUI 手动开启）"
  fi
  ui_print "- 已初始化 v3.7.2 零侵入默认配置（不动 ZRAM/视觉档位/Hosts）"
else
  _had_tt=0
  grep -q "^THERMAL_TARGET_TEMP=" "$CONF_FILE" && _had_tt=1
  for kv in $DEFAULTS; do
    key="${kv%%=*}"
    grep -q "^${key}=" "$CONF_FILE" || echo "$kv" >> "$CONF_FILE"
  done
  if [ "$_had_tt" = "0" ] && grep -q "^STEP_THERMAL_LIMIT=1$" "$CONF_FILE"; then
    _ctmp="${CONF_FILE}.tmp.$$"
    sed 's/^THERMAL_TARGET_TEMP=.*/THERMAL_TARGET_TEMP=38/; s/^STEP_THERMAL_LIMIT=.*/STEP_THERMAL_LIMIT=0/' "$CONF_FILE" > "$_ctmp" 2>/dev/null
    if [ -s "$_ctmp" ]; then
      mv -f "$_ctmp" "$CONF_FILE" 2>/dev/null
      ui_print "- 已将旧版三档阶梯温控平滑迁移为 PI 38℃ 恒温闭环控流"
    else
      rm -f "$_ctmp" 2>/dev/null
    fi
  fi
  ui_print "- 已保留现有配置并平滑升级至 v3.7.2"
fi

if [ ! -f "$GAME_PKGS_FILE" ]; then
  printf '%s\n' com.miHoYo.Yuanshen com.miHoYo.hkrpg com.miHoYo.Nap com.kurogame.mingchao com.tencent.tmgp.sgame com.tencent.tmgp.pubgmhd com.tencent.lolm com.Hypergryph.Arknights > "$GAME_PKGS_FILE"
fi
if [ ! -f "$ART_PKGS_FILE" ]; then
  printf '%s\n' com.tencent.mm com.tencent.mobileqq tv.danmaku.bili com.coolapk.market com.eg.android.AlipayGphone com.taobao.taobao com.ss.android.ugc.aweme com.android.systemui > "$ART_PKGS_FILE"
fi

# 1. Absorb zz_bootfix tasks.conf
if [ -f "/data/adb/modules/zz_bootfix/tasks.conf" ] && [ ! -f "$BOOTFIX_TASKS" ]; then
  cp -f "/data/adb/modules/zz_bootfix/tasks.conf" "$BOOTFIX_TASKS" 2>/dev/null
  ui_print "- 已无损迁移 zz_bootfix 开机自愈任务"
elif [ -f "$BOOTFIX_TASKS" ]; then
  ui_print "- 已继承持久化开机自愈任务 ($BOOTFIX_TASKS)"
fi

# 2. Absorb & persist zz_doze_unwl google.xml
for xml_src in /data/adb/modules/zz_doze_unwl/system/product/etc/sysconfig/google.xml /data/adb/modules/zz_doze_unwl/product/etc/sysconfig/google.xml; do
  if [ -f "$xml_src" ]; then
    cp -f "$xml_src" "$PERSIST_GXML" 2>/dev/null
    ui_print "- 已无损吸收并持久化 zz_doze_unwl 静态 GMS Doze 剥离配置"
    break
  fi
done
. "$CONF_FILE"
: "${BOOTANIM_ENABLE:=1}" "${IOS_SOUND:=1}" "${CUSTOM_EMOJI:=0}" "${HYPER_BLUR:=0}" "${ADBLOCK_HOSTS:=0}" "${GMS_DOZE:=0}"

if [ "$GMS_DOZE" = "1" ] && [ -f "$PERSIST_GXML" ]; then
  if [ -d "/data/adb/modules/Frosty" ] && [ ! -f "/data/adb/modules/Frosty/disable" ] && [ ! -f "/data/adb/modules/Frosty/remove" ]; then
    rm -f "$MODPATH/system/product/etc/sysconfig/google.xml" 2>/dev/null
    ui_print "- 检测到 Frosty 启用中，跳过 /product/etc/sysconfig/google.xml 挂载"
  else
    mkdir -p "$MODPATH/system/product/etc/sysconfig"
    cp -f "$PERSIST_GXML" "$MODPATH/system/product/etc/sysconfig/google.xml" 2>/dev/null
    ui_print "- 已按 GMS_DOZE=1 挂载 /product/etc/sysconfig/google.xml"
  fi
else
  rm -f "$MODPATH/system/product/etc/sysconfig/google.xml" 2>/dev/null
  [ -f "$PERSIST_GXML" ] && ui_print "- GMS_DOZE=0：已保留 google.xml 持久化备份，遵循零侵入未挂载覆盖"
fi

# 3. Bootanimation (strictly system/product/media)
if [ "$BOOTANIM_ENABLE" = "1" ] && [ -f "$MODPATH/assets/bootanimation.zip" ]; then
  mkdir -p "$MODPATH/system/product/media"
  mv -f "$MODPATH/assets/bootanimation.zip" "$MODPATH/system/product/media/bootanimation.zip"
  ui_print "- 将挂载白苹果开机动画至 /product/media/bootanimation.zip"
fi

# 4. 18 iOS sounds + Xiaomi charging sound aliases + WebUI native <audio> preview
mkdir -p "$MODPATH/webroot/preview"
cp -f "$MODPATH/audio_pack"/*.ogg "$MODPATH/webroot/preview/" 2>/dev/null
if [ "$IOS_SOUND" = "1" ]; then
  mkdir -p "$MODPATH/system/product/media/audio/ui"
  cp -f "$MODPATH/audio_pack"/*.ogg "$MODPATH/system/product/media/audio/ui/" 2>/dev/null
  if [ -f "$MODPATH/system/product/media/audio/ui/ChargingStarted.ogg" ]; then
    for a in charger_connection.ogg charge_start.ogg charger_connect.ogg; do
      cp -f "$MODPATH/system/product/media/audio/ui/ChargingStarted.ogg" "$MODPATH/system/product/media/audio/ui/$a" 2>/dev/null
    done
  fi
  for cf in "$CUSTOM_SOUNDS"/*.ogg; do
    [ -f "$cf" ] && cp -f "$cf" "$MODPATH/system/product/media/audio/ui/" 2>/dev/null
    [ -f "$cf" ] && cp -f "$cf" "$MODPATH/webroot/preview/" 2>/dev/null
  done
  ui_print "- 将挂载 18 组 iOS 音效 + 小米充电音别名映射至 /product/media/audio/ui"
fi

# 5. Optional custom Emoji & Hosts & Blur (NEVER touches advanced_visual_release!)
if [ "$CUSTOM_EMOJI" = "1" ] && [ -f "$CUSTOM_EMOJI_FILE" ]; then
  mkdir -p "$MODPATH/system/fonts"
  cp -f "$CUSTOM_EMOJI_FILE" "$MODPATH/system/fonts/NotoColorEmoji.ttf" 2>/dev/null
fi
if [ "$ADBLOCK_HOSTS" = "1" ] && [ -f "$MODPATH/assets/hosts_adblock" ]; then
  if [ -d "/data/adb/modules/YH_hosts" ] && [ ! -f "/data/adb/modules/YH_hosts/disable" ] && [ ! -f "/data/adb/modules/YH_hosts/remove" ]; then
    ui_print "- 检测到 YH_hosts 启用中，自动避让跳过内置 Hosts 挂载"
  else
    mkdir -p "$MODPATH/system/etc"
    {
      printf '127.0.0.1 localhost\n::1 ip6-localhost\n\n'
      cat "$MODPATH/assets/hosts_adblock"
      [ -f "$CUSTOM_HOSTS_FILE" ] && { printf '\n# User Custom\n'; cat "$CUSTOM_HOSTS_FILE"; }
    } > "$MODPATH/system/etc/hosts"
  fi
fi
if [ "$HYPER_BLUR" = "1" ]; then
  cat << 'EOF' > "$MODPATH/system.prop"
persist.sys.background_blur_supported=true
persist.sys.background_blur_status_default=true
persist.sys.background_blur_mode=0
EOF
fi

for legacy in apple_ios_bootanim_k50u zz_bootanim zz_bootfix zz_doze_unwl; do
  if [ -d "/data/adb/modules/$legacy" ] && [ ! -f "/data/adb/modules/$legacy/disable" ]; then
    ui_print "⚠️ 提示：$legacy 仍启用，建议停用后再重启以防重复执行"
  fi
done

set_perm_recursive "$MODPATH" 0 0 0755 0644
chmod 0755 "$MODPATH/post-fs-data.sh" "$MODPATH/service.sh" "$MODPATH/action.sh" "$MODPATH/uninstall.sh" "$MODPATH/scripts/toolbox.sh" "$MODPATH/scripts/charge_lib.sh"
[ -f "$MODPATH/bin/k50u_chgd" ] && chmod 0755 "$MODPATH/bin/k50u_chgd"
[ -d "$MODPATH/system" ] && chcon -R u:object_r:system_file:s0 "$MODPATH/system" 2>/dev/null
ui_print "✅ v3.7.2 开源旗舰版安装完成！重启后生效。"
