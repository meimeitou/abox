# ABox 局域网探针

只在可信测试网络运行。探针使用临时身份，自动选择首个带 IP 地址的同类节点。请确保网络内只有两个探针。它核对连接身份与发现的 ID，但没有配对或可信设备列表。请勿用于传输业务数据。

## 本机双进程

在本目录执行以下命令。

```sh
cargo build --locked
sh smoke.sh
```

脚本使用默认的本地 target 目录，启动两个独立进程，并核对双方打印的 ID 和 PASS。每端等待最多 45 秒。本机成功只能证明本机组播回送和 QUIC 通信可用。

## 两台设备

在同一局域网的两台设备各启动一次探针，不传 IP 或设备 ID。桌面端可在本目录执行 `cargo run --locked`。Android ARM64 可用以下命令从 Mac 构建并在一台已授权的调试设备上运行，另开终端启动桌面端。

```sh
export ANDROID_HOME="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/ndk/28.2.13676358/toolchains/llvm/prebuilt/darwin-x86_64/bin:$PATH"
export CC_aarch64_linux_android=aarch64-linux-android24-clang
export AR_aarch64_linux_android=llvm-ar
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
cargo build --locked --target aarch64-linux-android
adb push target/aarch64-linux-android/debug/abox-lan-probe /data/local/tmp/abox-lan-probe
adb shell chmod 700 /data/local/tmp/abox-lan-probe
adb shell /data/local/tmp/abox-lan-probe
```

两端的 `discovered` 应等于对端的 `local`，`direct` 应指向对端局域网地址。一端打印 `PASS sent ping, received pong`，另一端打印 `PASS received ping, sent pong`，且均正常退出。Android shell 测试无法验证应用权限或后台行为。

## 边界与排查

- 使用 [iroh-mdns-address-lookup](https://docs.rs/iroh-mdns-address-lookup/0.6.1/iroh_mdns_address_lookup/) 的 swarm-discovery 变体，服务名为 `_abox-probe._udp.local`。未验证与原生 Bonjour / NSD 的互操作性。
- Iroh Minimal 配置关闭中继，未添加公网地址发现服务。没有发现事件时检查 UDP 5353 组播、系统本地网络权限及 Wi-Fi 客户端隔离。已发现却连接超时时检查防火墙是否允许对端访问动态 UDP 端口。
- iOS 真机直接收发组播需要配置本地网络用途说明和组播授权，详见 [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。模拟器编译检查不覆盖真机授权。

## Android 模拟器与 Mac 的对照测试

Pixel 8 API 36（Emulator 37.3.10）和 Mac 各运行一个无参数探针时，Mac 发现了模拟器，模拟器在 45 秒内没有发现 Mac。两端未自动连通。为区分发现问题与传输问题，可保留 Mac 的 mDNS 发现，让模拟器通过宿主机别名主动连接。

在 Mac 运行 `target/debug/abox-lan-probe --accept`，等待输出 `local` 和 `udp`。在另一终端将下面的 ID 和 PORT 替换为对应值，使用上文部署的新版探针。

```sh
adb -e shell /data/local/tmp/abox-lan-probe --connect ID 10.0.2.2:PORT
```

Mac 的 `discovered` 必须匹配模拟器的 `local`，模拟器的 `explicit` 必须匹配 Mac 的 `local`。本次对照测试两端都打印 PASS。模拟器通过显式参数获得宿主机信息，这项测试只验证单向发现和双向通信。

通过 adb shell 启动时，netdev 检测 Android 上下文可能输出 `android context was not initialized`。本次该异常由依赖捕获，程序继续运行。需结合后续日志及退出码判断结果。
