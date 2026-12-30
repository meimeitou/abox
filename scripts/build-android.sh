#!/bin/bash
set -euo pipefail
P="$(cd "$(dirname "$0")/.." && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
cd "$P"
export PATH="$ANDROID_HOME/ndk/28.2.13676358/toolchains/llvm/prebuilt/$(uname -s | tr "[:upper:]" "[:lower:]")-x86_64/bin:$PATH"
export CC_aarch64_linux_android=aarch64-linux-android24-clang
export AR_aarch64_linux_android=llvm-ar
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
cargo build --locked --target aarch64-linux-android -p abox-ffi
cd "$P/apps/abox"
j="$PWD/android/app/src/debug/jniLibs/arm64-v8a"
mkdir -p "$j"
llvm-strip -o "$j/libabox_ffi.so" "$P/target/aarch64-linux-android/debug/libabox_ffi.so"
flutter build apk --debug --target-platform android-arm64 --dart-define="ABOX_RELAY_HOST=${ABOX_RELAY_HOST:-}" --dart-define=ABOX_LIB=libabox_ffi.so
