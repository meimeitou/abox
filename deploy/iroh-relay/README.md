# ABox 国内自建 Iroh Relay 部署与提速方案

适用 Android ARM64 和 macOS，基于仓库 Cargo.lock 的 iroh / iroh-relay 1.7.0。已在北京 ECS 用临时 IP 证书完成 R1 / R2 真机联调。下方模板供正式域名部署，实际临时配置和白名单不进仓库。

## 1. 先选网络，再买长期带宽

首批仅接入已配对的两台设备。先试一台独享公网 IPv4 的 Linux 主机，建议 Ubuntu 24.04、2 vCPU、4 GiB、20 GiB 磁盘，公网出站峰值 50–100 Mbps，有流量告警和费用上限。编译可放在同架构 Linux 构建机。无需文件盘、数据库、对象存储或公网管理面板。

- 按实际城市和运营商初选两处多线 BGP 机房，如华东上海/杭州、华南广州/深圳、华北北京。先短租逐个测试，避免用管理控制台的地域名称推定线路质量。向厂商确认 443 长连接、7842/UDP、带宽保证、流量包、转发用途和超额规则。按接入商要求确认内地服务的域名、备案和适用的 App 手续后再开放。参考[阿里云备案服务器说明](https://help.aliyun.com/zh/icp-filing/basic-icp-service/user-guide/icp-filing-server-access-information-check)。
- 最终按手机 5G、Mac en0 和 en7 各自到候选节点的晚高峰表现选址。单中继端到端 RTT 可粗估为两端各自到该机房的 RTT 之和，再加排队与处理。最终看应用层实测。目标取 p50 ≤ 80 ms、p95 ≤ 150 ms，无长时间停顿。它们是验收目标。
- 传 1 GiB 单向文件约产生 1 GiB 服务端入站和 1 GiB 出站，另计协议、确认、重传。双向各 1 GiB 约 2 GiB 出站。估算账单用主机费 + 公网固定费 + 计费流量 × 当地单价，按厂商计费规则去掉重复项。100 Mbps 出站理论合计约 11.92 MiB/s，5 Mbps 仅约 0.60 MiB/s。两路同时传输共享出站容量。

## 2. 数据路径和边界

同网用 mDNS 枚举局域网地址。跨网首版采用双方预置同一 Relay URL + 本地已信任的完整 EndpointId。中继辅助握手、转发端到端加密数据，Iroh 仍可自动尝试 UDP 直连。不要等待打洞失败才连接中继。中继可见设备标识、IP、时间和流量，不保存文件内容。沿用应用的配对授权、接收确认、私有收件箱与 BLAKE3 校验。中继白名单不替代设备信任。

| 入口 | 监听 | 用途 |
|---|---|---|
| TCP 443 | 公网 | HTTPS、WebSocket 升级与加密中继 |
| UDP 7842 | 公网 | QUIC 地址发现 QAD，辅助打洞。不能用 TCP 健康检查替代 |
| TCP 8080 | 127.0.0.1 | 内置 HTTP 辅助监听 |
| TCP 9090 | 127.0.0.1 | 指标采集 |
| SSH | 运维来源 | 限管理 IP 或私网 |

云安全组与主机防火墙都按上表放通，保留现有管理入口。示例仅监听 IPv4。给 relay-cn1.example.com 换成真实域名，A 记录指向此机公网 IPv4，先用 300 秒 TTL。仅 DNS 解析，避免普通 CDN 或把一个域名随机分发给多台独立 Relay。暂不发布 AAAA。Iroh 直接终止 TLS，避免反向代理缓冲或空闲超时。443 如已占用，优先单独主机。使用可自动续签的公网可信证书，建议 DNS-01，模板不需要公网 80。不要把证书私钥提交到仓库。

## 3. 准备设备标识与程序

在设备连接界面点“复制完整设备 ID”。当前显示的前十位是简称。两端分别开启本地设备连接，复制并线下核对完整 64 位十六进制公钥。服务器只收公钥，禁止上传 identity.toml、secret 或完整应用目录。先准备本地入口再启用云端，避免白名单引导死锁。测试身份要单独登记，用完移除。

在 Linux 构建环境准备 Rust 1.91 或更高兼容稳定版、Cargo、C/C++ 工具链、CMake、pkg-config、Perl 和 CA 证书。用普通用户构建并记录哈希。以下命令在本目录执行，示例假定构建机与运行机相同。

```sh
cargo install iroh-relay --version '=1.7.0' --locked --features server \
  --bin iroh-relay --root "$PWD/build-1.7.0"
./build-1.7.0/bin/iroh-relay --version
sha256sum ./build-1.7.0/bin/iroh-relay
sudo install -m 0755 ./build-1.7.0/bin/iroh-relay /usr/local/bin/iroh-relay
getent passwd abox-relay >/dev/null || sudo useradd --system --user-group \
  --home-dir /nonexistent --shell /usr/sbin/nologin abox-relay
sudo install -d -o root -g abox-relay -m 0750 /etc/abox-relay
sudo install -o root -g abox-relay -m 0640 relay.toml.example /etc/abox-relay/relay.toml
sudoedit /etc/abox-relay/relay.toml
```

首次安装才复制模板。替换两个域名位置和两项完整设备 ID。保留 access.allowlist、relay_urls 与最低协议 v3。不要设置 IROH_RELAY_ACCESS_TOKEN，不用 --dev。模板使用 Manual 证书模式。下列路径指向已签发的完整 PEM 证书链与对应的未加密私钥，按实际位置调整。

```sh
CERT_DIR=/etc/letsencrypt/live/relay-cn1.example.com
sudo install -o root -g abox-relay -m 0640 "$CERT_DIR/fullchain.pem" /etc/abox-relay/fullchain.pem
sudo install -o root -g abox-relay -m 0640 "$CERT_DIR/privkey.pem" /etc/abox-relay/privkey.pem
sudo install -m 0644 abox-relay.service /etc/systemd/system/abox-relay.service
sudo systemd-analyze verify /etc/systemd/system/abox-relay.service
sudo systemctl daemon-reload
sudo systemctl enable --now abox-relay
sudo systemctl status abox-relay --no-pager
sudo journalctl -u abox-relay -n 50 --no-pager
sudo ss -lntup | grep -E ':(443|7842|8080|9090)\b'
curl -fsS http://127.0.0.1:9090/ | head
curl -fsS https://relay-cn1.example.com/healthz
```

外网再测一次 /healthz 和证书主机名，不能跳过 TLS 校验。检查公网无法访问 8080、9090。客户端检查 QAD 的 udp_v4/global_v4 和实际选中路径，未授权的第三个测试身份应无法进入中继转发。QAD 是独立的公开探测服务，单独监控异常流量。检查配置文件存在且非空，避免版本默认访问策略。证书续期后自动校验证书、私钥匹配及有效期，重复两个 install，再重启服务并验证健康。单节点重启会中断传输，避开任务执行期。

## 4. 接入 ABox

两端共用 crates/core/src/lan.rs。Mode::private 采用 Minimal、指定的自建 Relay 和最低协议 v3，给已信任公钥附加同一个 Relay URL 与已知局域网候选。无需先向 n0 发布公钥。本地和公共中继使用 abox_start，自建中继使用 abox_start_private_v1。域名校验失败不会退回公共服务。参考 [client.rs](client.rs)，以实际核心代码为准。

在项目根目录为两端构建同一节点。正式域名用公网证书，主机名不带方案、路径或端口。未设置 ABOX_RELAY_HOST 的构建保留原有公共模式入口。

```sh
unset ABOX_TEST_RELAY_IP ABOX_TEST_CA_HEX ABOX_RELAY_CA_HEX
export ABOX_RELAY_HOST=relay-cn1.example.com
bash scripts/build-android.sh
bash scripts/run-macos.sh
```

仅用于临时 IP 调试时，在构建前改用以下环境。CA 文件是通过已核验的 SSH 连接取得的公开 DER 证书，不能通过未认证 HTTP 获取。全程不会修改系统信任库。

```sh
export ABOX_TEST_RELAY_IP='<已核对的公网 IPv4>'
export ABOX_RELAY_HOST="$ABOX_TEST_RELAY_IP"
export ABOX_TEST_CA_HEX="$(xxd -p target/abox-temp-ca.der | tr -d '\n')"
bash scripts/build-android.sh
bash scripts/run-macos.sh
```

两端保持「使用自建中继」开启，按需在开启互联网连接之前设置「仅中继测试」。日常关闭该测试开关，开启「允许互联网连接」和「设备连接」。按设备条目中的实际路径、主机地址和 RTT 验收。停用互联网后才可手动选择公共服务。冷启动后仍需手动开启联网。

### 自签根证书和域名模式

下文使用示例地址。请替换为自己的中继域名和服务器 IP，证书的 SAN 应覆盖实际使用的名称。通过已核验的管理通道取得公开根证书，保存到本机 `target/abox-domain-ca.pem` 并独立核对 SHA-256 指纹。私钥仅保存在签发端。每台客户端的公钥都需要在中继白名单中单独核验。

从仓库根目录执行下方命令，分别记录公网 HTTPS 诊断和实际应用测试结果。脚本将 IP 作为对照，域名失败时退出码非零。应用验收需要确认私有 CA、Iroh 认证、蜂窝网络下的实际路径以及收发内容。

```sh
unset ABOX_TEST_RELAY_IP ABOX_TEST_CA_HEX
export ABOX_RELAY_HOST=relay-cn1.example.com:18443
openssl x509 -in target/abox-domain-ca.pem -noout -fingerprint -sha256
openssl x509 -in target/abox-domain-ca.pem -outform DER -out target/abox-domain-ca.der
export ABOX_RELAY_CA_HEX="$(xxd -p target/abox-domain-ca.der | tr -d '\n')"
python3 scripts/check-relay-tls.py --host "$ABOX_RELAY_HOST" --compare-ip 192.0.2.10
```

三端调试构建沿用上面的环境变量。程序使用原私有 CA 验证服务器证书，未开启公共中继回退。

```sh
bash scripts/build-android.sh &&
  bash scripts/run-macos.sh &&
  bash scripts/run-ios-sim.sh
```

上述信任仅作用于编译时指定的自建中继域名。切换到公网 CA 时须清除 ABOX_RELAY_CA_HEX 并重建。如未配置自动续签，建议提前 30 天用同一私有 CA 和新密钥签发下一张证书，核对 SAN、私钥匹配和有效期，备份原配置后更新 /etc/abox-relay 下的 fullchain.pem 和 privkey.pem，属主 root:abox-relay、权限 0640。重启 abox-relay，复核健康接口和两端实际连接。根 CA 与地址不变时仅替换服务证书即可。轮换根 CA 需要同步更新两端。

### 使用自定义 HTTPS 端口

三端在「设备 → 连接设置」中开启「使用自建中继」，先关闭「允许互联网连接」，然后点击「中继端口」。可选范围为 1 到 65535。保存后重新开启互联网连接，配对设备使用相同的中继地址。端口保存在各端的应用数据目录，修改构建时的中继目标后不沿用旧设置。「恢复默认」使用构建时的端口，未指定时为 443。

对于已经具备域名接入条件的节点，以 TCP 8443 为例，将下列字段放入服务端配置的对应位置，保留其他字段和设备白名单。

```toml
# 顶层字段
relay_urls = ["https://relay-cn1.example.com:8443/"]

[tls]
hostname = "relay-cn1.example.com"
https_bind_addr = "0.0.0.0:8443"
```

确认服务器和安全组允许该 TCP 端口。证书中的主机名不含端口。若前面有反向代理，`relay_urls` 和客户端应使用外部 HTTPS 地址，监听端口按实际拓扑设置。UDP 7842 仍用于地址发现。仅修改客户端端口不会改变服务器监听。

构建默认值示例（其余 CA 环境变量同上）。

```sh
export ABOX_RELAY_HOST=relay-cn1.example.com:8443
python3 scripts/check-relay-tls.py --host "$ABOX_RELAY_HOST"
```

变更后查看设备详情显示的实际路径和端口。对非默认端口，应显示形如 `加密中继 · relay-cn1.example.com:8443` 的地址。健康检查不包含 Iroh 白名单认证，仍要用已授权设备验证传输。

### 同时保留 443 和 18443

已有实例监听 IPv4 的 443 时，可以用本目录的 `abox-relay-18443.socket` 和 `abox-relay-18443.service` 增加第二个 TCP 入口。systemd 按需启动代理，最多转发 128 条连接到 `127.0.0.1:443`。TLS 握手和设备认证由同一个 Iroh 进程完成，两个入口共用证书和白名单。Iroh 看到的转发来源是回环地址，需要按来源 IP 限制访问时应在安全组或主机防火墙上配置。

1. 确认 18443 空闲、原服务能从回环地址访问，且服务器安装了单元文件中指定的 `systemd-socket-proxyd`。备份配置，在顶层 `relay_urls` 里追加 `"https://relay-cn1.example.com:18443/"`，保留所有原地址、白名单及 443 和 UDP 7842 的绑定。示例域名应替换为证书覆盖的实际名称。
2. 将两个单元放在 `/etc/systemd/system/`，用 `systemd-analyze verify` 校验。在维护窗口执行以下命令，重启会断开当前的中继会话。

```sh
systemctl daemon-reload
systemctl restart abox-relay.service
systemctl enable --now abox-relay-18443.socket
curl --noproxy '*' --fail --cacert "$CA_PEM" \
  --resolve relay-cn1.example.com:18443:127.0.0.1 \
  https://relay-cn1.example.com:18443/healthz
```

3. `CA_PEM` 指向私有根证书 PEM 文件。回环验证通过后，按接入要求放行 TCP 18443。客户端使用 `ABOX_RELAY_HOST=relay-cn1.example.com:18443`。从外网执行上述域名检查，再在两端开启「仅中继测试」和「允许互联网连接」，核对双方显示的中继域名和端口，测试双向文件和剪贴板。
4. 回退时先让客户端使用原入口。撤销新增的入站规则，执行 `systemctl disable --now abox-relay-18443.socket` 和 `systemctl stop abox-relay-18443.service`。仅从 `relay_urls` 中移除新增的地址，保留后续的白名单变更，再重启原服务并复测。

## 5. 文件协议优化

普通文件使用 ABF3。发送端预读计算整文件和分块摘要，接收端验证本地已有块，返回可续传位置。临时拉取从零开始。

ABF3 在同一条双向 QUIC 流上并发发送数据和读取累计确认。接收端每写入 128 KiB、写入时距上次确认达到 50 ms 或到达末尾时报告累计字节。初始在途上限为 1 MiB，按估算吞吐量和 RTT 的乘积的两倍调整，范围为 256 KiB 到 4 MiB。文件流优先级低于控制流。仍需通过 BLAKE3 校验、同步落盘和最终回执才能完成。

发送端按对方确认的字节、接收端按本地写入字节显示近期速度。完成后显示全程平均速度。接收端计时从接受传输到文件校验和同步落盘，发送端从收到接受响应到收到完成回执。文件选择、预哈希、等待用户确认和另存耗时不计入测速。

### R3 真机测速

Android 5G 与 Mac（en7）分别启用仅中继测试，经自建中继 顺序传输随机文件，再将手机收到的文件回传。每项一次，按接收端记录的实际文件字节数 × 8 / 耗时计算有效 Mbps。四份收件箱文件均已独立比对原件 SHA-256，全部一致。

| 方向 | 大小 | 接收耗时 | 平均 KiB/s | 有效 Mbps |
| --- | ---: | ---: | ---: | ---: |
| Mac → Android | 1 MiB | 2.055 s | 498.3 | 4.08 |
| Mac → Android | 10 MiB | 27.510 s | 372.2 | 3.05 |
| Android → Mac | 1 MiB | 2.188 s | 468.0 | 3.83 |
| Android → Mac | 10 MiB | 28.217 s | 362.9 | 2.97 |

3 Mbps 对应 366.2 KiB/s。两次 10 MiB 的有效速度都接近该值。服务端约每 0.53 秒采样一次，按中继发送字节计数定位传输段，去掉首尾各三个采样间隔后，两次中段分别约 3.03 和 3.01 Mbps。网卡总出站还包含其他流量和协议开销。1 MiB 仅持续约两秒，受短时突发影响，不能推断长期带宽。手机回传 10 MiB 时 Mac 曾显示 2065 ms 和 0 B/s，之后自行恢复。后续应在持续负载下跟踪心跳延迟和发送队列。此次未测并发双向或长时间稳定性。

## 6. 验收、运营和回滚

| 组别 | 两端策略 | 用途 |
|---|---|---|
| A | 公共 RelayTest，ABF3 | 同时段基线 |
| B | private_test，ABF3 | 只改节点 |
| C | private 自动路径，ABF3 | 记录直连与中继切换 |

先用 0 B、1 B、256 KiB 合成文件做双向收发、拒绝和校验，筛去异常节点。慢速基线设测试时限，标注未完成。经确认流量预算后再用 10 MiB、100 MiB，每个方向至少三次，覆盖早晚高峰和手机不同信号。1 GiB 压测优先用非计量网络。测单向与并发双向，记录最慢值、中位数，RTT 至少采样 100 次再算 p95。独立比较导出件和原件，强制中继时全程核查实际 Relay URL 和服务端字节增量。再测 Wi-Fi 切 5G、锁屏唤醒、服务重启、无权限设备和撤销。当前无断点续传，中断后需重新发送。

目标为校验错误 0、无心跳误断、无未授权转发。若独立链路持续上下行和服务器出站均可达 50 Mbps，优化后的单向目标先定 3 MiB/s，接近 25 Mbps。达不到时先看 ACK 等待、两段网络丢包及 CPU，再看出口上限；高丢包时增加窗口也可能放大排队。节点替换与协议升级分批放量。

只在本机抓取指标，监控出站流量与费用、连接数、CPU、内存、丢包、授权失败、证书剩余天数。建议带宽连续 5 分钟超过 80%、月流量达到 70% 和 90%、证书不足 14 天告警。日志避免记录文件名、公钥全文、令牌和 IP 长期明细。

第二个地域使用独立域名和相同白名单。首版按设备组统一选择同一主节点，备用节点须双端协调切换，不能假定独立 Relay 自动互联。保留上一版二进制、配置和证书，变更前先在备用节点验证。回滚时将两端一起切回上一个健康私有节点；用户明确同意后才能切回原公共模式，否则只用局域网。

## 版本依据

本地核对 iroh-relay 1.7.0 的 src/main.rs、src/server.rs、src/relay_map.rs，以及 iroh 1.7.0 的 endpoint 和 presets。升级前重新核对配置字段、协议最低版本、端口、证书加载、访问控制和健康检查。参阅 [Iroh Relay 源码](https://docs.rs/crate/iroh-relay/1.7.0/source/src/main.rs)、[RelayMode](https://docs.rs/iroh/latest/iroh/endpoint/enum.RelayMode.html)、[默认参数](https://docs.rs/crate/iroh/latest/source/src/defaults.rs)。
