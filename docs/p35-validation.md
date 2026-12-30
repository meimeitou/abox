# P35 重构与验证记录

[目标架构](target-architecture.md) 的 P35.0～P35.6 分阶段验证。采用进程内运行，系统终止进程后，下次启动按已有任务记录恢复。未加入独立守护进程。

## 模块边界

| 模块 | 本轮职责 | 重要约束 |
| --- | --- | --- |
| [ConnectionRuntime](../apps/abox/lib/connection_runtime.dart) | 管理连接句柄、事件监听、设备快照和任务时钟。目录服务独立于可选剪贴板控制器 | 启动合并，停止使未完成的启动失效。先更新会话授权，再推进任务。页面仍提供审批上下文和刷新回调 |
| [Rust LAN](../crates/core/src/lan.rs) 与 [Dart Lan](../apps/abox/lib/lan.dart) | 目录写入排他、身份初始化、Iroh 会话和传输 | Rust 工作线程持有目录文件锁，最多等待旧实例退出 5 秒。Dart 异步等候第一份带身份的快照，最长 20 秒。锁由操作系统释放，不能根据锁文件存在与否判断占用 |
| [RequestBroker](../apps/abox/lib/request_broker.dart) | 管理经 DirectoryService 发起的请求、超时、取消、授权版本和会话核验 | 每个句柄最多登记 64 个请求。Rust 保留 4 个浏览槽位。只有明确繁忙才在总时限内退避。受理只表示本机入队，超时不自动重发 |
| [原生受理入口](../crates/ffi/include/abox.h) | ABI v3 新增 abox_request_submit | 0 已受理，1 繁忙，2 无效，3 重复，4 连接结束。重复检测针对进行中的请求 ID。一次请求的受理状态不能替代跨重启的业务回执 |
| [BackgroundGrant](../apps/abox/lib/background_grant.dart) 与 [ShareInbox](../apps/abox/lib/share_inbox.dart) | 区分申请中、运行、拒绝、到期、空闲，忽略已经过期的宿主确认 | 拒绝后抑制连续申请，回到前台允许相同进度重新申请。后台受限时停止新批次派发，工作流恢复时复核网络、电源、授权和目录条件 |

Android 的 PeerService 在前台服务真正启动后确认。macOS 关窗判断包括活跃传输和文件夹同步。iOS 分别申请同步和传输时间。手动拉取剪贴板也绑定发起时的会话，同一设备重新连接后丢弃旧回复。文件块、模型流和系统剪贴板继续使用各自的专用路径。

## 第一轮验证（P35.0～P35.3）

| 测试 | 实际范围 |
| --- | --- |
| 变更前基线 | 本地源码归档，Flutter 282 项通过，4 项条件跳过。未取得同条件的三端性能基线 |
| 首轮 Flutter | 静态分析通过，普通测试 290 项通过，5 项条件跳过。含 100 次模拟启停、并发启动、失败重试、会话替换、权限变化、队列繁忙、取消、后台拒绝和到期 |
| Rust | 工作区 37 项通过，5 项默认忽略。单独运行发现、配对、重启、删除配对测试通过。未运行其余 4 项外部依赖测试 |
| 真实 Iroh | 在 Mac 进程内启动隔离端点，单独启用 5 项条件测试。验证三方直传、授权及回执、无剪贴板控制器的配置同步、并发打开同一目录被拒、连续 10 次原生重启保留身份、文件和目录收发、剪贴板协议双向各 30 次。剪贴板载荷来自测试内存 |
| 三端隔离宿主 | Android 模拟器、iPhone 模拟器、Mac 加载 ABI 3，未挂载剪贴板控制器，重开后身份一致。模拟一项 42% 的接收进度，三端均确认运行并回到空闲。Android 按 Home 后系统显示 PeerService 在前台运行，任务结束后服务消失。Mac 调用关窗后窗口隐藏且进程继续。iOS 验证申请和主动释放 |

一次配置同步联调在配对后等待会话超时。已统一四组测试的配对准备流程，避免向已双向发现的设备重复发邀请，核对配对码并等候双方信任生效，按应用逻辑检查附近连接。调整后重复运行通过。真实宿主测试使用单独包名，未覆盖常规版。宿主进度由测试注入，与端点文件传输测试分开计数。

## P35.3 大文件专项

三端均使用隔离包和新身份，运行 Flutter Debug 的任务页面。测试驱动在副本中调用应用的实际入队入口，通过 Iroh 传输非稀疏文件，记录任务状态并截取应用画面。通过系统命令切换前后台、终止指定测试进程。没有逐个点击文件选择器。本次覆盖模拟器和 Mac 间的本地网络，不含公网中继。各项按独立文件名核对最终回执、物理文件数量、字节数与 SHA-256。

| 路径与样本 | 实测结果 |
| --- | --- |
| Android → Mac（本地 `output/p35/A1.bin-a.png`） A1，1 GiB | Home 后 Activity 暂停，系统确认 PeerService 处于前台服务状态，发送在后台完成 |
| Mac → iPhone（本地 `output/p35/M1.bin-m.png`） M1，1 GiB | 关闭窗口后保持隐藏，传输完成。期间 Mac 也接收了 A1 |
| iPhone → Mac（本地 `output/p35/I1.bin-i.png`） I1，1 GiB | 切入系统设置后传输继续，回前台完成 |
| Android → Mac A2，320 MiB | 强停后重新启动，复用 44 MiB。再关闭模拟器移动数据和 Wi-Fi，观察到会话断开。恢复网络后自动复用 48 MiB |
| iPhone → Mac I2，512 MiB | 终止后复用 140 MiB。收到成功确认后，在发送批次更新前再次终止。重启重提时识别重复，复用 512 MiB |
| Mac → iPhone M2，400 MiB | 强制结束发送进程，重新启动后复用 88 MiB |
| Android → Mac（本地 `output/p35/denied-a.png`） A3，320 MiB | 测试宿主注入前台服务拒绝，Home 后暂停，未假报运行。回前台再次申请成功，复用 24 MiB |
| iPhone → Mac I3，512 MiB | 在系统设置前台时注入宿主到期回调，确认当前发送已停止。返回后复用 276 MiB |
| Mac → Android（本地 `output/p35/paused-m.png`） M3，400 MiB | 主动暂停后杀进程，重启仍暂停。明确继续后复用 32 MiB |

首轮九项摘要（本地 `output/p35/hashes.txt`） 中每行依次是接收端、样本、大小、接收回执的复用字节数和 SHA-256。同内容不同文件名是独立发送。重提同一项只留一份数据。失败尝试和重复确认可以出现在事件列表中，不能据此统计文件份数。

修复了毫秒时间戳被套用文件长度上限而导致的队列恢复失败，保留无法解析的分享清单供核对。宿主后台授权失效时同时阻止新派发和中断当前批次。Rust 在提交文件前预写待确认回执，下次打开时对完整的普通文件重新校验摘要。没有提交的载荷保留续传数据。目录以已校验后的原子改名为提交点。遇到待恢复记录与实体不符时拒绝打开该收件存储，需保留现场并核对，不能直接删除待确认记录。

## P35.4～P35.6

- [FileBatch](../apps/abox/lib/file_batch.dart) 用独立 batch.json 记录顺序、当前项、累计进度和状态。已有批次优先读日志，系统导入仍读 manifest.json。写入失败停止派发，保留上一次已提交记录。回退到只认识旧清单的版本前，应先完成或核对所有未完成批次，避免把已接管的导入当成新任务。
- [TaskLane](../apps/abox/lib/task_lane.dart) 统一文件任务执行权。预览和确认之间、保存后派发之前复查会话与授权版本。来源端串行处理同一原任务的竞争接管，并用一笔 SQLite 事务同时保存旧授权失效、任务迁移和新检查点。两备用设备竞争、重启保留唯一归属、撤权后再授权、日志写失败和首项轮转都有回归用例。
- [会话存储](../apps/abox/lib/conversation_store.dart) 在纯消息追加时复用未修改的已提交表。若同时请求全量保存或上次保存失败，则执行完整核对。未修改 SQLite 表结构。新增触发器故障测试验证事务回滚、重试及工具记录保留。
- [任务与自动化页面](../apps/abox/lib/task_pages.dart) 单独依赖业务服务。编排保存由业务层执行。设备事件只在 ConnectionRuntime 绑定一次，保留剪贴板变化检查、设备状态刷新与存储清理各自的定时器。[依赖检查](../apps/abox/tool/check_runtime.dart) 扫描业务代码的界面依赖、监听入口和隔离版驱动标识。

### 拆分后再验

重新构建三端隔离版，保留上一轮测试身份与接收文件。I4 重复了 iPhone 的确认后中断，复用完整 512 MiB。M4（本地 `output/p35/active-M4.bin-m.png`） 复测了 Mac 手动暂停、重启和继续，复用 32 MiB。A4（本地 `output/p35/A4.bin-m.png`） 从 Android 发往 Mac，传输过程中强制终止接收端。Mac 重启后自动重连，复用 32 MiB 并完成 320 MiB 文件。

最终校验清单（本地 `output/p35/endhashes.txt`） 共 12 项、6,768 MiB。Mac 有 8 份，Android 和 iPhone 各 2 份，物理文件与完成回执一一对应。样本以每 MiB 一个块生成，偏移 i 的值为 (71 × i + ⌊i / 233⌋) mod 251，每块的前两字节改为从 0 开始的小端块序号。接收文件与按此规则独立生成的 SHA-256 全部相同。

Flutter 静态分析和运行时依赖检查通过。默认套件 294 项通过，默认跳过的 5 项在显式开启 Iroh 后全部通过。Rust 工作区通过 38 项，默认忽略 5 项，另跑 1 项发现与重启集成测试。三端常规 Debug 构建通过，检查 Mac ABI v3、iOS 请求入口和 Android arm64 动态库一致性，未覆盖安装常规版。专项使用的故障注入脚本和隔离包不在常规应用源码中。下面的命令覆盖自动测试与本地写入对照，不能单独重现三端进程故障。

### 本机写入对照

同一 Mac 和 Flutter 测试模式下创建 10,000 条本地信息，逐条同步追加 16 条消息，排除预热的第 1 条。耗时含合并和 SQLite 提交，不含网络和模型。每轮 15 个计时样本，最近秩 P95 相当于该轮最大值。单位为毫秒。

| 轮次 | 改前中位 | 改后中位 | 改前 P95 | 改后 P95 |
| --- | ---: | ---: | ---: | ---: |
| 1 | 22.412 | 1.692 | 51.362 | 3.367 |
| 2 | 17.615 | 0.948 | 26.539 | 3.913 |
| 3 | 20.173 | 1.012 | 28.346 | 3.179 |

## 复测

在 macOS 仓库根目录执行。局域网测试需要允许本机组播和 UDP 通信，测试只配对各自新建的临时身份。

```sh
cargo test --locked --workspace
cargo test --locked --workspace discovery_pair_restart_and_forget -- --ignored
cargo build --locked -p abox-ffi
cd apps/abox
dart tool/check_runtime.dart
flutter analyze --no-pub
flutter test --no-pub --dart-define=ABOX_APPEND_ITEMS=10000 test/p35_storage_test.dart
flutter test --no-pub
flutter test --no-pub -j 1 --dart-define=ABOX_TEST_LAN=true \
  --dart-define=ABOX_CLIP_BENCH=true \
  --dart-define=ABOX_LIB="$PWD/../../target/debug/libabox_ffi.dylib" \
  test/p32_iroh_test.dart test/config_sync_lan_test.dart \
  test/lan_ffi_test.dart test/clipboard_benchmark_test.dart
```

## 后续验收

1. 补测系统自然拒绝前台服务、iOS 自然到期、Mac 睡眠唤醒及同步和传输同时到期。本轮拒绝与到期信号由隔离宿主注入。
2. 另做中继、千文件、多端真实模型自动化和常规版配置摘要对照。补齐三端启动、交互、重连、内存、吞吐的同条件性能对照。此次专项结果不等同于目标架构第 9 节的全量发布验收。

回退时先停止新实例，再配套恢复同一版本的 Flutter、Rust 与原生宿主。保留现有业务记录，先核对未确认的操作，不自动重放。
