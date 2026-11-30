#!/bin/sh
# v3.7.2 回归测试：静态 musl 二进制的 TZ 导出（睡眠充电窗口时区误判）
# 背景：C 守护用 zig 交叉编译成 aarch64-linux-musl 静态二进制，Android 上没有 /etc/localtime，
#       musl 的 localtime() 会静默退化成 UTC，导致「睡眠充电窗口」在本地白天（07:00–14:30 CST）
#       误判命中，把充电电流压到 1A。service.sh 必须把系统时区导出成 POSIX TZ 串（如 UTC-8）。
set -u
cd "$(dirname "$0")/.." || exit 1

LIB="./scripts/charge_lib.sh"
[ -f "$LIB" ] || { echo "❌ 找不到 $LIB"; exit 1; }

TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT

fail=0

run_case() { # $1 = 假的 date +%z 输出   $2 = 期望的 TZ
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$1" > "$TMP/bin/date"
  chmod +x "$TMP/bin/date"
  got=$(env -u TZ PATH="$TMP/bin:$PATH" sh -c ". $LIB; k50u_export_tz; printf '%s' \"\${TZ:-}\"")
  if [ "$got" = "$2" ]; then
    echo "✅ %z=$1 → TZ=$got"
  else
    echo "❌ FAIL: %z=$1 → TZ='${got}'（期望 '$2'）"
    fail=1
  fi
}

run_case +0800 "UTC-8"
run_case -0500 "UTC+5"
run_case +0530 "UTC-5:30"
run_case +0000 "UTC+0"
run_case -0030 "UTC+0:30"

# 已显式设置 TZ 时必须原样保留（不覆盖系统/用户设置）
got=$(env TZ="Asia/Shanghai" PATH="$TMP/bin:$PATH" sh -c ". $LIB; k50u_export_tz; printf '%s' \"\${TZ:-}\"")
if [ "$got" = "Asia/Shanghai" ]; then
  echo "✅ 已有 TZ=Asia/Shanghai 未被覆盖"
else
  echo "❌ FAIL: 已有 TZ 被覆盖 → '$got'"
  fail=1
fi

# 无法解析 %z 时必须保持 TZ 未设置（不能瞎猜）
mkdir -p "$TMP/bin2"
printf '#!/bin/sh\nprintf "%%s\\n" "garbage"\n' > "$TMP/bin2/date"
chmod +x "$TMP/bin2/date"
got=$(env -u TZ PATH="$TMP/bin2:$PATH" sh -c ". $LIB; k50u_export_tz; printf '%s' \"\${TZ:-}\"")
if [ -z "$got" ]; then
  echo "✅ 非法 %z 时不设置 TZ"
else
  echo "❌ FAIL: 非法 %z 仍设置了 TZ='$got'"
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "🎉 TZ 导出回归全部通过"
else
  echo "❌ TZ 导出回归失败"
fi
exit "$fail"
