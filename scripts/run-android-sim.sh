#!/bin/bash
set -euo pipefail
P="$(cd "$(dirname "$0")/.." && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
cd "$P"
avd=ABox_Pixel_8_API_36
serial_for_avd() {
  for dev in $(adb devices | awk '/^emulator-.*device$/{print $1}'); do
    if [[ "$(adb -s "$dev" emu avd name | head -1 | tr -d '\r')" == "$avd" ]]; then
      echo "$dev"; return
    fi
  done
}
serial=$(serial_for_avd)
if [[ -z "$serial" ]]; then
  mkdir -p "$P/target"
  nohup emulator -avd "$avd" -no-audio -no-metrics -no-snapshot > "$P/target/avd.log" 2>&1 </dev/null &
fi
for ((i=0;i<120;i++)); do
  serial=$(serial_for_avd)
  if [[ -n "$serial" && "$(adb -s "$serial" shell getprop sys.boot_completed | tr -d '\r')" == 1 ]]; then break; fi
  sleep 2
done
if [[ -z "$serial" || $i -ge 120 ]]; then echo 'AVD not ready' >&2; exit 1; fi
bash "$P/scripts/build-android.sh"
cd "$P/apps/abox"
adb -s "$serial" install -r "$PWD/build/app/outputs/flutter-apk/app-debug.apk"
adb -s "$serial" shell am start -n com.example.abox/.MainActivity
