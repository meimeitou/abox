#!/bin/bash
set -eu
cd "$(dirname "$0")"
export PATH="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}/platform-tools:$PATH"
serial=$(adb -d get-serialno) || { echo '请用 USB 连接一台 Android 手机，开启 USB 调试并在手机上允许调试。' >&2; exit 1; }
phone() { adb -s "$serial" "$@"; }
phone shell getprop ro.product.cpu.abilist | grep -q arm64-v8a || { echo '需要 ARM64 Android 手机'; exit 1; }
test -x target/debug/abox-lan-probe && test -f target/android-control || { echo '缺少 Mac 或 Android 探针'; exit 1; }
logs=$(mktemp -d target/phone.XXXXXXXX)
remote=/data/local/tmp/abox-probe-${logs##*.}
phone push target/android-control "$remote"
trap 'phone shell rm -f "$remote" || true' EXIT
phone shell chmod 700 "$remote"
echo "正在测试自动发现和双向通信，限时 45 秒。日志目录 $logs"
target/debug/abox-lan-probe >"$logs/mac" 2>&1 &
pid=$!
status=0
phone shell "$remote" >"$logs/phone" 2>&1 || status=1
wait "$pid" || status=1
for side in mac phone; do echo "[$side]"; cat "$logs/$side"; done
matches() {
    id=$(sed -n 's/^local=\([^ ]*\) .*/\1/p' "$logs/$1")
    test -n "$id" && grep -Fxq "discovered=$id" "$logs/$2" && grep -q '^PASS ' "$logs/$2"
}
if [ "$status" = 0 ] && matches mac phone && matches phone mac; then
    echo '通过：手机和 Mac 互相发现，双向通信成功。'
else
    echo '未通过，请查看上方两端日志。'
    exit 1
fi
