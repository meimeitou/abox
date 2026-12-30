#!/bin/bash
set -euo pipefail
P="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$P"
id="${1:-iPhone 18 Pro}"
if [[ "$id" != --build-only ]]; then
  xcrun simctl bootstatus "$id" -b
  if [[ -d "$DEVELOPER_DIR/../Applications/DeviceHub.app" ]]; then
    open "$DEVELOPER_DIR/../Applications/DeviceHub.app"
  else
    open -a Simulator
  fi
fi
cargo build --locked --target aarch64-apple-ios-sim -p abox-ffi
cd "$P/apps/abox"
flutter build ios --simulator --debug --dart-define="ABOX_RELAY_HOST=${ABOX_RELAY_HOST:-}" --dart-define=ABOX_LIB=@executable_path/Frameworks/libabox_ffi.dylib
app="$PWD/build/ios/iphonesimulator/Runner.app"
lib="$app/Frameworks/libabox_ffi.dylib"
install -m 755 "$P/target/aarch64-apple-ios-sim/debug/libabox_ffi.dylib" "$lib"
codesign -f -s - "$lib"
codesign -f -s - --preserve-metadata=entitlements,identifier,flags "$app"
if [[ "$id" == --build-only ]]; then exit 0; fi
xcrun simctl install "$id" "$app"
xcrun simctl launch --terminate-running-process "$id" com.example.abox
