# Linux 无界面客户端

适用于有 systemd 用户会话的 Linux，也可以直接在终端运行。使用普通用户安装。主程序同时提供 CLI 和后台服务，命令经用户私有目录内的 Unix socket 交给同一个服务。无需桌面环境或额外的 Web 管理端口。

## v0.3.0 快速安装

首次安装请使用普通用户，在有 systemd 用户会话、curl、tar 和 sha256sum 的 Linux 终端运行。

```sh
curl -fsSL https://github.com/meimeitou/abox/releases/latest/download/get.sh -o get.sh && sh get.sh
export PATH="$HOME/.local/bin:$PATH"
abox
```

脚本按架构下载官方发布包并检查 SHA-256。也可先下载并审阅脚本，运行 `sh get.sh v0.3.0` 指定版本。首次运行时核对设备名称，并在菜单中扫码配对。默认监听 UDP 17890，端口占用时请编辑 `~/.config/abox/client.toml` 的 `listen_port`，再执行安装。

```sh
abox doctor
abox check-update
abox update
abox update v0.3.0
abox rollback
abox uninstall
```

上面的命令按需单独执行。升级成功后保留上一个不同版本的可执行文件。回退只替换程序，旧程序需能读取现有配置。安装脚本和服务文件会覆盖当前版本，卸载保留身份、目录授权与文件。Docker 部署请替换镜像升级。

## Docker Compose

解压 Linux 正式包，在包含 `compose.yaml` 的目录中运行。

```sh
mkdir -p data shared
chmod 700 data
export ABOX_UID=$(id -u) ABOX_GID=$(id -g)
docker compose build
docker compose run --rm abox init --name HomeNAS
docker compose up -d
docker compose exec abox /abox
```

在宿主机的 `shared` 内放入公开样本，通过菜单共享容器内的 `/shared`。默认只读挂载，确实需要写入时再将挂载改为读写。首次配置后不要重复 init。可用 `docker compose exec abox /abox pair --address 宿主机IP:17890` 指定地址。

## 文件管理

```sh
abox share add 设备ID docs /srv/docs
abox share access 设备ID docs write
abox share access 设备ID docs manage
abox share access 设备ID docs read
```

每条 access 命令单独生效。默认 read 可浏览、搜索、预览和下载。write 还可上传、新建文件夹和复制。manage 增加移动、重命名、回收、恢复和让 Linux 直接发给另一台已配对在线设备的权限。请只给可信设备 manage。远程管理面板分配新目录时只授予读取。授予目录前需确保其不包含配置、私有状态或敏感文件。

- 在文件管理器内打开共享目录，搜索框支持名称片段、`type=pdf`、`size>=1048576`、`since=1704067200`（Unix 秒）。单次扫描最多 10 万个条目，每页最多 100 条。
- 目录菜单可查看空间占用和重复文件。先按大小分组，再按 SHA-256 比对内容。单次最多读取 512 MiB，未检查完会标明部分结果，不自动删除。
- 图片预览上限 16 MiB，文本预览 32 KiB。PDF 在用户确认后下载并用系统阅读器打开。上传先送达收件箱，再复制到指定目录。同名时保留原文件。
- 回收站按请求设备隔离，位于共享根目录下的隐藏目录中。恢复到原位置，不覆盖现有文件。回收站仍占磁盘空间。

## Linux 智能体

在 Linux 服务用户的 `state_dir` 内创建 `agent.toml`，只能由该用户读写。默认位置是 `~/.config/abox/state/agent.toml`。用 `umask 077` 创建或用 `chmod 600` 修正权限。密钥是本地明文，切勿放入共享目录或提交到仓库。

```toml
name = "Linux 文件助手"
tools = true
system = "回答简洁。查询本机文件时使用已授权目录。"
[model]
protocol = "chat"
name = "替换为模型 ID"
url = "https://api.example.com/v1"
window = 262144
key = "替换为服务凭据"
```

支持 chat、responses 和 anthropic。也可以直接选用已通过 ABox 分享的远程模型服务。下例是另一份完整的 agent.toml，provider 和 service 是共享端完整设备 ID 和模型服务 ID。该模式需要供应设备在线，只提供对话。

```toml
name = "共享模型助手"
provider = "替换为共享设备完整 ID"
service = "替换为模型服务 ID"
```

配对后在 Linux 执行 `abox admin enable-agent 设备ID`。在对方的新对话选择 Linux 为执行设备，再选助手。撤权用 `abox admin disable-agent 设备ID`。管理授权和执行授权彼此独立。执行权限允许消耗配置的模型额度。启用工具后，查询会把本机负载或请求方有权访问的匹配文件名和大小交给模型。工具仅可查状态和按名称搜索，文件修改通过文件管理器操作。

发起设备断开后，已接收的请求继续在 Linux 运行。进程内保留最多 256 条请求记录，24 小时后过期。同一请求标识的重试复用结果。重启服务会清除这些对话执行记录。请勿在对话进行中手动升级。

## 从 Actions 安装开发版

在 GitHub Actions 的 Build ABox 产物中下载与 `uname -m` 对应的 Linux 压缩包和同名校验文件。解压 Actions 的外层 ZIP 后执行以下命令。

```sh
pkg=abox-linux-$(uname -m)
sha256sum -c "$pkg.tar.gz.sha256"
tar -xzf "$pkg.tar.gz"
cd "$pkg"
./install.sh --setup
```

安装到 `~/.local/bin/abox`。只在首次安装时询问设备名，启动后直接进入菜单。日常运行 `abox` 即可，输入数字并回车，输入 0 退出菜单。通过 SSH 使用时无需桌面或鼠标。

- **升级** 下载并解压新包，再运行 `./install.sh`。保留身份、配置和队列，更新时服务会短暂重启。脚本先校验包和配置，启动检查失败会恢复旧程序和服务文件。
- **开机运行** 默认启用用户服务。可选 `./install.sh --linger` 让用户服务在没有登录会话时也运行。系统可能要求管理员确认，该选项影响此用户的所有服务。
- **卸载** 在安装包目录运行 `./uninstall.sh`，保留配置和数据。卸载不会自动关闭用户级 linger。

## 远程管理

1. 按下文完成配对。打开手机或电脑的设备详情，选择 **远程管理**。首次进入会显示包含当前设备完整 ID 的授权命令。
2. 在 Linux 执行 `abox devices` 核对已配对设备，再执行面板给出的 `abox admin grant 设备ID`。也可在终端菜单进入 **设备与权限** 操作。授权与完整设备身份绑定，重新连接后仍然有效。
3. 在管理面板点刷新即可查看系统负载、传输任务和最近服务日志。可以修改设备名称、自动接收策略、单台设备的文件接收权限、暂停或恢复待发队列。Linux 的本地备注可用 `abox alias 设备ID 备注` 设置。
4. 在 Linux 终端用 `abox admin publish photos /srv/photos` 发布可分配的目录。在管理面板展开目标设备，打开相应的目录开关。发布本身不会赋予任何设备访问权限。

管理设备可以给任一已配对设备分配已发布目录的读取权限。面板不提供任意路径访问、远程命令执行或授予管理权的接口。仅给受信任的设备授予管理权限，授权时需提供至少 8 位唯一 ID 前缀。Linux 可随时执行 `abox admin revoke 设备ID` 撤销管理权，已分配的文件读取权限需分别撤销。`abox admin unpublish photos` 会撤销该目录的所有设备授权。

中继修改先写入配置。通过直连管理时可点击 **重启服务并应用**，服务会等待当前传输完成。通过中继管理时请在 Linux 侧执行 `systemctl --user restart abox`。多端同时修改时，较旧页面的修改会被拒绝，请刷新后再操作。

```sh
abox admin list
abox diagnose
abox logs
abox receive false
abox pause true
abox pause false
abox network --relay relay.example.org:18443 --port 17890
systemctl --user restart abox
```

## 从源码编译

在仓库根目录执行，使用 Rust stable 和本机 C 编译工具链。

```sh
cargo build --locked --release -p abox-cli
deploy/linux/install.sh target/release/abox
export PATH="$HOME/.local/bin:$PATH"
abox status
systemctl --user status abox
journalctl --user -u abox -f
```

安装脚本将程序放在 `~/.local/bin/abox`，创建并启动用户服务，保留已有的 `~/.config/abox/client.toml`。需要退出登录后仍运行时，可由管理者为该用户配置 `loginctl enable-linger 用户名`。

不用 systemd 时，先执行 `abox init --name HomeNAS`，再执行 `abox run`。在另一终端中管理。自定义配置用 `ABOX_CONFIG=/绝对路径/client.toml` 或 `--config`，所有命令使用同一配置。可以用 `abox check` 检查配置。

## 连接

- 局域网下执行 `abox pair`，终端会显示五分钟有效的二维码和邀请链接。另一台 ABox 设备在添加设备时扫码或粘贴链接。终端过窄时可放大窗口，浅色终端可切换深色背景。
- 指定 UDP 地址时使用 `abox pair --address 192.168.1.10:17890`。可重复指定最多 8 个地址。NAT 映射的端口要指向这台 Linux 的 UDP 监听端口。
- 跨网可在双方配置同一个 HTTPS 中继，例如在 TOML 中填写 `relay = "relay.example.org:18443"`，重启后检查 `abox status` 的 `relay_ready`，再执行 `abox pair --relay`。需有效证书和中继访问权限。默认优先尝试直连，需要强制中继时才开启 `relay_only = true`。
- Linux 加入对方的邀请时执行 `abox pair join`，粘贴完整链接后回车。邀请包含一次性凭据，避免放进命令历史和日志。
- 等对端连接后执行 `abox pair pending`，在两端核对设备和完整配对码，确认一致后执行 `abox pair confirm 对方ID 配对码`，另一端也确认。取消用 `abox pair cancel`。

```sh
abox devices
abox device address add abcd 192.168.1.12:17890
abox device mode abcd dial
abox device mode abcd auto
abox device address remove abcd 192.168.1.12:17890
```

示例中 `abcd` 表示唯一的已配对设备 ID 前缀，至少四位。单向网络可将可主动出站的一端设为 `dial` 并填写对端地址，另一端设为 `listen`。连接建立后双向复用，断线时按退避时间重新连接。删除设备用 `abox device remove abcd`。

## 文件与授权

```sh
abox send abcd ./report.pdf
abox tasks
abox share add abcd docs /srv/abox-docs
abox share list
abox share remove abcd docs
abox ls abcd
abox ls abcd photos
abox ls abcd photos trips --offset 100
abox get abcd photos trips/pic.jpg
```

- `share add` 仅授予指定设备读取该目录的权限，目录 ID 使用英文字母、数字和短横线。对端可浏览、预览文本和下载。隐藏项、符号链接、多硬链接文件、应用私有目录不共享。撤销后拒绝新请求，已经发出的内容无法收回。
- `ls` 查看对方授权的目录或分页文件列表，`get` 的路径相对于目录根。拉取中断后重新执行相同命令，接收端会复核已有块。
- `send` 将文件快照写入本地队列，离线时保留，服务重启后继续。准备好额外的可用空间。用 `abox cancel 队列ID` 取消待发重试。单文件上限 16 GiB。
- `receive = true` 自动接收已配对设备推送的文件。已验证的文件保存在 `state_dir/inbox/收据ID/文件名`。同名文件按收据隔离，内部收据与可见文件使用硬链接。请先复制到工作目录再修改。
- `abox tasks` 查看队列、传输进度、已续传字节数和收件目录。加 `--json` 方便脚本解析。

## 配置与维护

参考 [示例配置](../config/client.example.toml)。手动修改配置前先停止服务，修改后用 `abox check` 校验并重新启动。CLI 修改授权会写回 TOML。服务私有目录应归当前用户所有，权限为 0700，包含设备私钥、配对、路由、队列和收据。请勿在多个节点间复制同一份身份。

```sh
systemctl --user stop abox
abox check
systemctl --user start abox
```

## 回归测试

在 Linux 上用 Python 3.9 或更高版本执行。测试使用两个临时身份、UDP 28770 和 28771，结束后自动清理。直连场景会生成 160 MiB 样本，强制终止测试发送进程，并在重启后核对续传偏移和 SHA-256。

```sh
python3 scripts/test-linux-peer.py target/release/abox
```

隔离中继可加 `--relay host:port` 测试强制中继配对、目录权限与文件双向传输。中继需接受临时身份，客户端必须信任其证书。
