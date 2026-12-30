#!/bin/bash
# Local debug builds only. Distribution needs its own signing workflow.
set -euo pipefail
P="$(cd "$(dirname "$0")/.." && pwd)"
A="$P/apps/abox"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$P"
cargo build --locked -p abox-ffi
cd "$A"
flutter build macos --debug --dart-define="ABOX_RELAY_HOST=${ABOX_RELAY_HOST:-}" --dart-define=ABOX_LIB=@executable_path/../Frameworks/libabox_ffi.dylib
app="$A/build/macos/Build/Products/Debug/abox.app"
lib="$app/Contents/Frameworks/libabox_ffi.dylib"
install -m 755 "$P/target/debug/libabox_ffi.dylib" "$lib"
codesign --force --sign - "$lib"
codesign --force --sign - --preserve-metadata=entitlements,identifier,flags "$app"
codesign --verify --deep --strict "$app"
if [[ "${1:-}" != --build-only ]]; then
  open "$app"
fi
