<div align="center">
  <img src="apps/abox/assets/logo.png" width="72" alt="">
  <h1>ABox</h1>
  <p><strong>在 Mac、Android 和 iPhone 之间传文件、共享剪贴板，让 AI 助手跨设备找资料。</strong></p>
  <p><a href="#使用场景">使用场景</a> · <a href="#编译与安装">编译与安装</a> · <a href="#连接第一台设备">连接第一台设备</a> · <a href="#文档">文档</a></p>
</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/macos-dark.png">
  <img src="docs/screenshots/macos-light.png" width="100%" alt="Mac 助手工作台，左侧是对话，中间可发送文件和查找资料，右侧显示在线设备和最近收件">
</picture>

## 使用场景

| 想做什么 | 在 ABox 里怎么做 |
| --- | --- |
| 把旅行照片传到电脑 | 在手机上通过系统分享菜单选择 ABox，或在 Mac 上把文件夹拖到设备卡片。支持批量传输、保留目录结构和断点续传。 |
| 接着看手机上的网页 | 在手机复制链接，打开 ABox 并保持前台。在 Mac 点「获取剪贴板」，选中手机后粘贴到浏览器。 |
| 出门后找电脑里的文件 | 在手机浏览在线 Mac 已共享的目录，搜索、预览并下载。也可以问助手「在 Mac 上找文件名包含周报的 PDF」，再说「把第二份发到手机」。 |
| 定期备份工作资料 | 为指定文件夹设置单向备份或双向同步。文件变更后按块增量更新，可查看冲突和历史版本。 |
| 让助手替你整理文件 | 用自然语言描述筛选和整理规则，检查执行计划后再运行。需要重复执行的操作可以设为工作流，在「任务」查看进度。 |

<p align="center">
  <img src="docs/screenshots/android-devices.png" width="32%" alt="Android 模拟器的设备页，显示在线的 Mac 和 iPhone、发送入口及收件箱">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/screenshots/ios-transfers.png" width="32%" alt="iPhone 模拟器的任务中心，同时接收 5 GiB 文件和发送 1 GiB 文件">
  <br>
  <sub>Android · 设备列表　　｜　　iPhone · 双向传输</sub>
</p>

桌面截图使用示例数据，手机截图来自模拟器联调。**局域网传输和剪贴板共享无需配置 AI 模型。**

## 编译与安装

当前提供开发版源码，尚未发布预编译安装包。以下脚本在 **Apple 芯片 Mac** 上运行，生成本地调试版。先安装 Git、Rust（rustup 稳定版）、Flutter（Dart 3.14 起），再根据目标平台准备工具。

```sh
git clone https://github.com/meimeitou/abox.git
cd abox
flutter doctor -v
(cd apps/abox && flutter pub get)
```

### macOS

安装完整的 Xcode，首次打开完成组件安装。退出已运行的 ABox，再从仓库根目录运行以下脚本。

```sh
bash scripts/run-macos.sh
```

脚本编译 Flutter 客户端和 Rust 动态库，完成本地签名并启动。之后可直接打开 `apps/abox/build/macos/Build/Products/Debug/abox.app`。

### Android

准备 JDK 17、Android SDK、Platform Tools 和 NDK `28.2.13676358`。将 `ANDROID_HOME` 和 `JAVA_HOME` 指向本机安装目录。如有 SDK 许可提示，运行 `flutter doctor --android-licenses` 逐项查看。用 USB 连接一台已开启调试且授权的 ARM64 手机，再从仓库根目录构建并安装。

```sh
rustup target add aarch64-linux-android
bash scripts/build-android.sh
"$ANDROID_HOME/platform-tools/adb" -d install -r apps/abox/build/app/outputs/flutter-apk/app-debug.apk
```

安装后在手机打开 ABox。若使用模拟器，在 Android Studio 创建名为 `ABox_Pixel_8_API_36` 的 ARM64 虚拟设备，添加上述 Rust 目标后直接运行 `bash scripts/run-android-sim.sh`。

### iOS 模拟器

在 Xcode 安装 iOS 模拟器运行时。把最后一行的设备名换成列表中已有的 iPhone 名称或 UDID。

```sh
rustup target add aarch64-apple-ios-sim
xcrun simctl list devices available
bash scripts/run-ios-sim.sh "iPhone 18 Pro"
```

脚本会启动模拟器并安装、打开 ABox。iPhone 真机需要另行配置签名，当前脚本仅适用于模拟器。

## 连接第一台设备

1. 让两台设备接入同一局域网，打开 ABox 的「设备」页，点「开启设备连接」，按系统提示允许本地网络访问。
2. 点「添加设备」，在附近设备中选择对方并点「配对」。逐组核对两端显示的六组字符，完全相同后在两端点「一致，确认配对」。
3. 在在线设备旁点发送图标，先传一个小文件。在「任务」查看进度，在接收端的「设备 → 收件箱」打开文件。

**不在同一网络？** 在「设备 → 跨网连接」配置双方可访问的 [Iroh 中继器](deploy/iroh-relay/README.md)，地址格式为 `域名:端口`。首次配对可通过「添加设备」发起邀请或扫码。ABox 优先直连，需要时走加密中继。

**想用 AI 助手？** 在「设置 → 模型服务 → 新增供应商」配置服务地址和 API 密钥，拉取模型列表或手动添加模型。支持 OpenAI 兼容、OpenAI Responses 和 Anthropic Messages。先在来源设备授权共享目录，再在对话中用 `@` 选择设备。

> [!IMPORTANT]
> 只配对可信设备。配对后默认开启「全部允许」，可在设备详情关闭并逐项设置权限。模型 API 密钥以明文保存在本机 SQLite 中，开启配置同步后会随供应商配置发送给对端。关闭同步不会撤销对方已收到的密钥。

## 文档

- [文件夹同步](docs/folder-sync.md) · [跨设备剪贴板](docs/clipboard.md) · [智能体与模型](docs/rig-lab.md)
- [应用架构](docs/target-architecture.md) · [连接与传输](docs/connectivity-and-file-transfer.md) · [三端验证与测试命令](docs/p36-validation.md) · [早期功能与开发记录](https://github.com/meimeitou/abox/blob/b14dd643a37b8c506fe004df22f09828e30398ef/README.md)
- [Apache License 2.0](LICENSE) · [供应商图标许可](apps/abox/assets/providers/LICENSE.txt)
