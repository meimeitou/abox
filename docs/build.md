# 从源码编译 ABox

以下脚本在 **Apple 芯片 Mac** 上运行，生成本地调试版。先安装 Git、Rust（rustup 稳定版）、Flutter（Dart 3.14 起），再根据目标平台准备工具。

```sh
git clone https://github.com/meimeitou/abox.git
cd abox
flutter doctor -v
(cd apps/abox && flutter pub get)
```

## macOS

安装完整的 Xcode，首次打开完成组件安装。退出已运行的 ABox，再从仓库根目录运行以下脚本。

```sh
bash scripts/run-macos.sh
```

脚本编译 Flutter 客户端和 Rust 动态库，完成本地签名并启动。之后可直接打开 `apps/abox/build/macos/Build/Products/Debug/abox.app`。

## Android

准备 JDK 17、Android SDK、Platform Tools 和 NDK `28.2.13676358`。将 `ANDROID_HOME` 和 `JAVA_HOME` 指向本机安装目录。如有 SDK 许可提示，运行 `flutter doctor --android-licenses` 逐项查看。用 USB 连接一台已开启调试且授权的 ARM64 手机，再从仓库根目录构建并安装。

```sh
rustup target add aarch64-linux-android
bash scripts/build-android.sh
"$ANDROID_HOME/platform-tools/adb" -d install -r apps/abox/build/app/outputs/flutter-apk/app-debug.apk
```

安装后在手机打开 ABox。若使用模拟器，在 Android Studio 创建名为 `ABox_Pixel_8_API_36` 的 ARM64 虚拟设备，添加上述 Rust 目标后直接运行 `bash scripts/run-android-sim.sh`。

## iOS 模拟器

在 Xcode 安装 iOS 模拟器运行时。把最后一行的设备名换成列表中已有的 iPhone 名称或 UDID。

```sh
rustup target add aarch64-apple-ios-sim
xcrun simctl list devices available
bash scripts/run-ios-sim.sh "iPhone 18 Pro"
```

脚本会启动模拟器并安装、打开 ABox。iPhone 真机需要另行配置签名，当前脚本仅适用于模拟器。

## Windows

在 Windows 上安装 Flutter 3.50.1、Rust stable（MSVC）、Visual Studio 的 C++ 桌面开发组件和 Windows SDK。使用与系统架构一致的工具链，在仓库根目录运行 PowerShell 命令。

```powershell
cargo build --locked -p abox-ffi
cd apps/abox
flutter pub get
flutter build windows --release --dart-define=ABOX_LIB=abox_ffi.dll
# Windows ARM64 将 x64 改为 arm64
$dir = "build/windows/x64/runner/Release"
Copy-Item ../../target/debug/abox_ffi.dll $dir
& "$dir/abox.exe"
```

分发便携版时请保留整个 Release 目录。各平台的自动构建步骤见 [GitHub Actions](../.github/workflows/build.yml)。
