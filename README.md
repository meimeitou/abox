<div align="center">
  <img src="apps/abox/assets/logo.png" width="72" alt="">
  <h1>ABox</h1>
  <p><strong>在电脑和手机之间传文件、共享剪贴板、同步文件夹。</strong><br>也可以让 AI 助手跨设备查找和整理资料。</p>
  <p><a href="https://github.com/meimeitou/abox/actions/workflows/build.yml">下载开发版</a> · <a href="#快速开始">快速开始</a> · <a href="docs/build.md">从源码编译</a> · <a href="docs/linux.md">Linux 安装与管理</a> · <a href="https://github.com/meimeitou/abox/releases/latest">Linux 正式版</a></p>
</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/macos-dark.png">
  <img src="docs/screenshots/macos-light.png" width="100%" alt="Mac 助手工作台，左侧是对话，中间可发送文件和查找资料，右侧显示在线设备和最近收件">
</picture>

- **传文件**　手机分享照片到电脑，或把整个文件夹拖到 Mac 的设备卡片。支持断点续传和增量备份。
- **接着用**　在手机复制链接，在电脑点「获取剪贴板」，选中手机即可粘贴。
- **让助手找文件**　「在 Mac 上找上周的 PDF」→「把第二份发到手机」。常用操作可保存为工作流。

<p align="center">
  <img src="docs/screenshots/android-devices.png" width="32%" alt="Android 模拟器的设备页，显示在线的 Mac 和 iPhone、发送入口及收件箱">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/screenshots/ios-transfers.png" width="32%" alt="iPhone 模拟器的任务中心，同时接收 5 GiB 文件和发送 1 GiB 文件">
  <br>
  <sub>Android · 设备列表　　｜　　iPhone · 双向传输</sub>
</p>

## 下载安装

登录 GitHub，打开 [Build ABox](https://github.com/meimeitou/abox/actions/workflows/build.yml)，选择最近一次成功的构建，在 **Artifacts** 下载对应平台的压缩包。开发版保留 14 天。

| 平台 | 解压后 |
| --- | --- |
| Windows x64 / ARM64 | 保留整个目录，运行 `abox.exe` |
| Linux x86_64 / ARM64 | [校验、解压并运行 `./install.sh --setup`](docs/linux.md)，在终端输入 `abox` 打开菜单 |
| macOS Apple 芯片 | 解压 `ABox.app.zip`，打开 `abox.app` |
| Android ARM64 | 在手机上安装 `ABox.apk` |
| iOS 模拟器 ARM64 | 解压 `ABox.app.zip`，将 `Runner.app` 拖入已启动的模拟器。仅限模拟器 |

## 快速开始

1. 两端接入同一局域网，在「设备」开启连接，选择「添加设备」。核对两端配对码后确认。跨网使用可配置 [Iroh 中继](deploy/iroh-relay/README.md)。
2. 选择在线设备发送文件，在「任务」查看进度，在「设备 → 收件箱」打开文件。**传文件和共享剪贴板无需配置模型。**
3. 可选：在「设置 → 模型服务」添加供应商和模型。在来源设备授权共享目录后，在对话里用 `@` 选择设备。

Linux 无需桌面。配对后在 Linux 上用 `abox admin grant 设备ID` 授权，即可从手机或电脑的「设备 → 远程管理」查看负载、暂停发送和分配共享目录。

> [!IMPORTANT]
> 只配对可信设备。配对后默认开启「全部允许」，可在设备详情关闭并逐项设置权限。模型 API 密钥以明文保存在本机 SQLite 中，开启配置同步后会随供应商配置发送给对端。关闭同步不会撤销对方已收到的密钥。

[文件夹同步](docs/folder-sync.md) · [剪贴板](docs/clipboard.md) · [智能体与模型](docs/rig-lab.md) · [应用架构](docs/target-architecture.md) · [Apache 2.0](LICENSE) · [图标许可](apps/abox/assets/providers/LICENSE.txt)
