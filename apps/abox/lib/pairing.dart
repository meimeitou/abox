part of 'devices.dart';

class _Pairing extends StatefulWidget {
  const _Pairing(this.host, this.step, this.done, {super.key});
  final _DevicesState host;
  final int step;
  final ValueChanged<String?> done;
  @override
  State<_Pairing> createState() => _PairingState();
}

enum _Stage { nearby, relay, offer, join, review, verify, success }

class _PairingState extends State<_Pairing> {
  _DevicesState get host => widget.host;
  late _Stage stage = widget.step == 1 ? _Stage.relay : _Stage.nearby;
  late final address = TextEditingController(text: host.relayAddress);
  bool direct = false, savingPort = false;
  final routes = TextEditingController(), port = TextEditingController();
  final input = TextEditingController();
  late bool on = host.internet;
  bool get ready =>
      host.internet && host.usePrivate && host.data?.relayReady == true;
  bool scanning = false,
      waiting = false,
      confirmed = false,
      returnToPair = false;
  String? note, selected;
  PairInvite? invite;
  Lan? service;
  int remaining = 0;
  Timer? clock;
  DateTime? deadline;
  List<Peer> get peers => host.data?.peers ?? [];
  Peer? get target => peers.where((p) => p.id == selected).firstOrNull;
  bool get working => host.testingRelay || host.starting;
  @override
  void initState() {
    super.initState();
    clock = Timer.periodic(const Duration(milliseconds: 500), (_) => tick());
  }

  void discard() {
    if (service != null && service == host.lan) {
      service!.ticket('cancel');
      if (confirmed &&
          selected != null &&
          target?.connected != true &&
          stage != _Stage.success) {
        service!.trust(selected!, false);
      }
    }
    service = null;
    waiting = false;
    confirmed = false;
    selected = null;
    invite = null;
    deadline = null;
  }

  @override
  void dispose() {
    clock?.cancel();
    discard();
    address.dispose();
    routes.dispose();
    port.dispose();
    input.dispose();
    super.dispose();
  }

  void chooseMode(int index) {
    direct = index == 1;
    if (direct) {
      final data = host.lan?.read();
      port.text = data?.listenPort == 0
          ? ''
          : data?.listenPort.toString() ?? '';
      routes.text = data?.bound.take(4).join('\n') ?? '';
    }
    change(index == 0 ? _Stage.nearby : _Stage.offer);
  }

  Future<void> applyPort() async {
    final n = port.text.trim().isEmpty ? 0 : parseRelayPort(port.text.trim());
    final lan = host.lan;
    if (n == null || lan == null || host.busy || working) {
      setState(() => note = n == null ? '端口范围为 1 至 65535' : '请在连接就绪且传输结束后再试');
      return;
    }
    discard();
    setState(() => savingPort = true);
    try {
      if (!lan.direct({'op': 'port', 'port': n})) throw '无法保存端口';
      for (
        var i = 0;
        i < 40 && mounted && host.lan == lan && lan.read().listenPort != n;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (!mounted || host.lan != lan) return;
      if (lan.read().listenPort != n) throw '无法保存端口';
      host.stop();
      await host.toggle(true, restoreOnly: true);
      if (!mounted) return;
      final data = host.lan?.read();
      routes.text = data?.bound.take(4).join('\n') ?? '';
      note = data == null
          ? '连接未启动'
          : n != 0 && !data.bound.any((a) => a.endsWith(':$n'))
          ? '端口不可用，当前使用自动端口'
          : '监听端口已更新';
    } catch (e) {
      note = e.toString();
    } finally {
      if (mounted) setState(() => savingPort = false);
    }
  }

  void change(_Stage next) {
    discard();
    setState(() {
      stage = next;
      scanning = false;
      note = null;
    });
    if (next == _Stage.offer && !direct && ready) issue();
  }

  void issue() {
    final lan = host.lan;
    if (lan == null || (!direct && !ready)) return;
    try {
      final v = PairInvite.issue(
        lan.read().id,
        direct ? routes.text : host.relayAddress,
        direct: direct,
      );
      if (!(direct
          ? lan.direct({'op': 'offer', 'token': v.token})
          : lan.ticket('offer:${v.token}'))) {
        throw const FormatException('生成失败，请重试');
      }
      setState(() {
        service = lan;
        invite = v;
        remaining = 300;
        note = null;
      });
    } on FormatException catch (e) {
      setState(() => note = e.message);
    }
  }

  void tick() {
    if (!mounted || service == null) return;
    if (service != host.lan) {
      change(_Stage.nearby);
      setState(() => note = '连接已变化，请重新配对');
      return;
    }
    final state = service!.read();
    if (stage == _Stage.verify) {
      if (confirmed &&
          state.peers.any(
            (p) => p.id == selected && p.trusted && p.connected,
          )) {
        setState(() {
          stage = _Stage.success;
          note = null;
          confirmed = false;
        });
        return;
      }
      if (deadline!.isBefore(DateTime.now())) {
        change(_Stage.nearby);
        setState(() => note = '配对超时，请重新发起');
      }
      return;
    }
    if (stage == _Stage.success) return;
    if ((waiting || stage == _Stage.offer) &&
        state.pairingPeer != null &&
        (!waiting || state.pairingPeer == invite?.id)) {
      final p = state.peers
          .where((p) => p.id == state.pairingPeer && !p.trusted)
          .firstOrNull;
      if (p != null) {
        verify(p);
        return;
      }
    }
    if (waiting && state.pairingFailed) {
      change(_Stage.join);
      setState(() => note = '未能使用邀请，请检查网络或让对方重新生成');
      return;
    }
    if (invite != null) {
      final seconds =
          (invite!.expires.difference(DateTime.now()).inMilliseconds / 1000)
              .ceil();
      if (seconds <= 0) {
        discard();
        setState(() => note = '邀请已过期，请重新生成');
      } else if (seconds != remaining) {
        setState(() => remaining = seconds);
      }
    }
  }

  void verify(Peer p) {
    if (p.trusted) return;
    setState(() {
      service = host.lan;
      selected = p.id;
      stage = _Stage.verify;
      scanning = false;
      deadline = DateTime.now().add(PairInvite.ttl);
      note = null;
    });
  }

  void connectDirect() {
    try {
      final v = invite!;
      if (!v.expires.isAfter(DateTime.now())) {
        throw const FormatException('邀请已过期，请让对方重新生成');
      }
      final addresses = directAddresses(routes.text);
      final lan = host.lan;
      if (addresses.isEmpty ||
          lan == null ||
          !lan.direct({
            'op': 'join',
            'peer': v.id,
            'token': v.token,
            'route': {'direction': 'auto', 'addresses': addresses},
          })) {
        throw const FormatException('请检查地址和连接状态');
      }
      setState(() {
        service = lan;
        stage = _Stage.join;
        waiting = true;
        note = null;
      });
    } on FormatException catch (e) {
      setState(() => note = e.message);
    }
  }

  void join([String? raw]) {
    if (waiting || working) return;
    try {
      final v = PairInvite.read(raw ?? input.text, host.data?.id ?? '');
      if (peers.any((p) => p.trusted && p.id == v.id)) {
        throw const FormatException('设备已配对，可直接返回设备查看');
      }
      setState(() {
        invite = v;
        scanning = false;
        note = null;
      });
      direct = v.direct;
      if (direct) {
        routes.text = v.addresses.join('\n');
        setState(() => stage = _Stage.review);
        return;
      }
      if (!ready || v.relay != host.relayAddress) {
        setState(() => stage = _Stage.review);
        return;
      }
      final lan = host.lan;
      if (lan == null || !lan.ticket('${v.id}:${v.token}')) {
        throw const FormatException('连接未就绪');
      }
      setState(() {
        service = lan;
        stage = _Stage.join;
        waiting = true;
      });
    } on FormatException catch (e) {
      setState(() {
        note = e.message;
        scanning = false;
      });
    }
  }

  Future<void> save({bool useInvitation = false}) async {
    if (working) return;
    setState(() => note = null);
    try {
      final next = useInvitation
          ? invite!.relay
          : on
          ? normalizeRelay(address.text)
          : null;
      if (!ready || host.relayAddress != next) await host.setRelay(next);
      if (!mounted) return;
      address.text = host.relayAddress;
      if (useInvitation) {
        join(invite!.code);
        return;
      }
      if (next != null && returnToPair) {
        change(_Stage.offer);
        return;
      }
      setState(() => note = next == null ? '已关闭跨网连接，仍可在局域网使用' : '已连接到中继器');
    } catch (e) {
      if (mounted) {
        setState(
          () => note = e is FormatException
              ? e.message
              : e is String
              ? e
              : '中继连接失败',
        );
      }
    }
  }

  Widget title(String s) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(s, style: Theme.of(context).textTheme.titleMedium),
  );
  Widget buttons(List<Widget> children) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: Wrap(
      spacing: 10,
      runSpacing: 10,
      alignment: WrapAlignment.end,
      children: children,
    ),
  );
  Widget nav(List<String> labels, int n, ValueChanged<int> select) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(
      children: [
        for (final (i, label) in labels.indexed)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: TextButton(
                style: TextButton.styleFrom(
                  backgroundColor: n == i
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : Theme.of(context).colorScheme.surfaceContainerLow,
                ),
                onPressed: working || i == n ? null : () => select(i),
                child: Text(
                  label,
                  style: TextStyle(
                    color: n == i
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
  List<Widget> relay() => [
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('允许跨网连接'),
      subtitle: const Text('优先直连，需要时通过中继器传输。'),
      value: on,
      onChanged: working
          ? null
          : (v) => setState(() {
              on = v;
              note = null;
            }),
    ),
    if (on) ...[
      const SizedBox(height: 18),
      TextField(
        controller: address,
        enabled: !working,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(
          labelText: '中继器地址',
          hintText: 'relay.example.com:18443',
          helperText: '支持域名或 IPv4，省略端口时使用 443',
          helperMaxLines: 2,
        ),
        onChanged: (_) => setState(() => note = null),
      ),
      const SizedBox(height: 14),
      if (ready && address.text == host.relayAddress)
        const ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.check_circle_outline),
          title: Text('中继器已连接'),
        ),
      const Text('仅使用 HTTPS。修改后设备会短暂重连，检测失败将恢复原设置。'),
    ] else
      const Text('关闭后仍可通过局域网配对和传输。'),
    buttons([
      OutlinedButton(
        onPressed: working ? null : () => widget.done(null),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: working ? null : () => save(),
        child: Text(on ? '检测并保存' : '保存'),
      ),
    ]),
    if (ready && on)
      TextButton.icon(
        icon: const Icon(Icons.qr_code),
        onPressed: () => change(_Stage.offer),
        label: const Text('跨网配对'),
      ),
  ];
  List<Widget> nearby() => [
    title('附近可配对的设备'),
    if (!host.enabled)
      FilledButton(
        onPressed: () => host.toggle(true),
        child: const Text('开启设备连接'),
      ),
    for (final p in peers.where((p) => !p.trusted && p.nearby))
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.devices),
        title: Text(p.cardName),
        subtitle: const Text('同一局域网'),
        trailing: OutlinedButton(
          onPressed: () {
            if (host.lan?.invite(p.id) == true) verify(p);
          },
          child: const Text('配对'),
        ),
      ),
    if (!peers.any((p) => !p.trusted && p.nearby))
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 25),
        child: Text('暂无更多附近设备。请在另一台设备上打开 ABox，并连接同一 Wi-Fi。'),
      ),
    TextButton.icon(
      onPressed: () {
        host.lan?.retry();
        setState(() => note = '正在搜索附近设备…');
      },
      icon: const Icon(Icons.refresh),
      label: const Text('重新搜索'),
    ),
    const Divider(height: 32),
    ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('设备不在同一网络？'),
      subtitle: const Text('通过中继器跨网配对'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => chooseMode(2),
    ),
  ];
  List<Widget> cross() => [
    if (!direct && ready)
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.public),
        title: const Text('中继器已连接'),
        subtitle: Text(host.relayAddress),
        trailing: TextButton(
          onPressed: () {
            returnToPair = true;
            on = true;
            change(_Stage.relay);
          },
          child: const Text('修改'),
        ),
      ),
    nav(
      ['我的邀请', '接收邀请'],
      stage == _Stage.offer ? 0 : 1,
      (i) => change(i == 0 ? _Stage.offer : _Stage.join),
    ),
    if (stage == _Stage.offer) ...[
      if (direct && host.lan == null) ...[
        FilledButton(
          onPressed: working
              ? null
              : () => host.toggle(true).then((_) {
                  if (mounted) chooseMode(1);
                }),
          child: const Text('开启设备连接'),
        ),
      ] else if (!direct && !ready) ...[
        title('先设置跨网连接'),
        const Text('先设置中继器地址，或直接接收对方的邀请。'),
        buttons([
          FilledButton(
            onPressed: () {
              returnToPair = true;
              on = true;
              change(_Stage.relay);
            },
            child: const Text('设置中继器'),
          ),
        ]),
      ] else ...[
        if (direct) ...[
          if (invite == null) ...[
            title('本机直连地址'),
            TextField(
              controller: routes,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(
                hintText: '192.168.1.8:17890',
                helperText: '每行一个地址。可填写对方能访问的域名或映射地址。',
                helperMaxLines: 2,
              ),
            ),
            ExpansionTile(
              title: const Text('固定 UDP 端口'),
              subtitle: const Text('需要重启后按原地址连接时，请固定端口。'),
              children: [
                TextField(
                  controller: port,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '本机监听端口',
                    hintText: '留空自动分配',
                  ),
                ),
                TextButton(
                  onPressed: savingPort ? null : applyPort,
                  child: const Text('保存并重新连接'),
                ),
              ],
            ),
          ] else
            Text(invite!.addresses.join('\n'), textAlign: TextAlign.center),
        ],
        if (invite != null) ...[
          Center(
            child: QrImageView(
              data: invite!.code,
              size: direct ? 286 : 238,
              backgroundColor: Colors.white,
              padding: const EdgeInsets.all(18),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '用另一台设备扫码 · ${remaining ~/ 60}:${(remaining % 60).toString().padLeft(2, "0")} 内有效，仅限一次',
            textAlign: TextAlign.center,
          ),
          Text(
            direct
                ? '打开「设备 → 添加设备 → 地址直连 → 接收邀请」'
                : '打开「设备 → 添加设备 → 跨网配对 → 接收邀请」',
            textAlign: TextAlign.center,
          ),
        ],
        buttons([
          if (direct && invite != null)
            TextButton(
              onPressed: () => change(_Stage.offer),
              child: const Text('修改地址'),
            ),
          TextButton(
            onPressed: savingPort ? null : issue,
            child: Text(invite == null ? '生成邀请' : '重新生成'),
          ),
          if (invite != null)
            FilledButton.icon(
              onPressed: () => copyWithNotice(
                context,
                invite!.code,
                success: '邀请已复制，请仅发给认识的设备',
              ),
              icon: const Icon(Icons.copy),
              label: const Text('复制邀请'),
            ),
        ]),
      ],
    ] else if (waiting) ...[
      const LinearProgressIndicator(),
      title('正在验证邀请…'),
      TextButton(onPressed: () => change(_Stage.join), child: const Text('取消')),
    ] else ...[
      title(Platform.isWindows ? '粘贴对方发来的邀请' : '扫描对方二维码，或粘贴邀请'),
      if (scanning)
        SizedBox(
          height: 230,
          child: MobileScanner(
            errorBuilder: (context, error) =>
                const Center(child: Text('相机不可用，请检查相机权限或粘贴邀请')),
            onDetect: (capture) {
              if (mounted && scanning && capture.barcodes.isNotEmpty) {
                final code = capture.barcodes.first.rawValue;
                if (code != null) join(code);
              }
            },
          ),
        ),
      if (!Platform.isWindows)
        OutlinedButton.icon(
          onPressed: () => setState(() => scanning = !scanning),
          icon: const Icon(Icons.qr_code_scanner),
          label: Text(scanning ? '关闭相机' : '扫码配对'),
        ),
      const SizedBox(height: 18),
      TextField(
        controller: input,
        autocorrect: false,
        enableSuggestions: false,
        maxLines: 3,
        decoration: const InputDecoration(
          labelText: '粘贴对方发来的邀请',
          hintText: '在此粘贴 ABox 配对邀请',
        ),
      ),
      buttons([
        FilledButton(onPressed: () => join(), child: const Text('下一步')),
      ]),
      const Text('仅接受来自你认识的设备的邀请。'),
    ],
  ];
  List<Widget> verifyPage() {
    final p = target;
    if (p == null) {
      return [
        const Text('正在等待设备…'),
        TextButton(
          onPressed: () => change(_Stage.nearby),
          child: const Text('返回设备'),
        ),
      ];
    }
    if (stage == _Stage.success) {
      return [
        const Icon(Icons.check_circle_outline, size: 60),
        title('配对成功'),
        Text('已添加 ${p.cardName}。默认开启「全部允许」，可在设备权限中关闭。'),
        buttons([
          FilledButton(
            onPressed: () => widget.done(p.id),
            child: const Text('设备权限'),
          ),
        ]),
      ];
    }
    final code = RegExp('.{4}').allMatches(p.code).map((m) => m[0]!).toList();
    return [
      title('确认两端配对码一致'),
      Text('请与 ${p.cardName} 上显示的六组字符逐一核对。'),
      const SizedBox(height: 24),
      Text(
        '${code.take(3).join("  ")}\n${code.skip(3).join("  ")}',
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontFamily: 'monospace',
          fontSize: 23,
          fontWeight: FontWeight.bold,
          height: 1.6,
        ),
      ),
      const SizedBox(height: 20),
      Text(confirmed ? '本机已确认，正在等待对方确认' : '双方确认后才会建立连接。默认开启「全部允许」，可在设备权限中关闭。'),
      buttons([
        OutlinedButton(
          onPressed: () => change(_Stage.nearby),
          child: Text(confirmed ? '取消配对' : '不一致'),
        ),
        if (!confirmed)
          FilledButton(
            onPressed: () {
              if (host.lan == service && service?.trust(p.id, true) == true) {
                setState(() => confirmed = true);
              }
            },
            child: const Text('一致，确认配对'),
          ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [_Stage.nearby, _Stage.offer, _Stage.join].contains(stage);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: ListView(
          key: ValueKey(stage),
          padding: const EdgeInsets.fromLTRB(20, 17, 20, 32),
          children: [
            if (tabs)
              nav(
                ['附近设备', '地址直连', '跨网配对'],
                stage == _Stage.nearby
                    ? 0
                    : direct
                    ? 1
                    : 2,
                chooseMode,
              ),
            if (stage == _Stage.relay && widget.step != 1) title('跨网连接'),
            ...switch (stage) {
              _Stage.nearby => nearby(),
              _Stage.relay => relay(),
              _Stage.offer || _Stage.join => cross(),
              _Stage.review when direct => [
                title('核对对方的直连地址'),
                TextField(
                  controller: routes,
                  minLines: 1,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    labelText: '对方地址',
                    helperText: '每行一个，仅连接你信任的设备。',
                  ),
                ),
                buttons([
                  OutlinedButton(
                    onPressed: () => change(_Stage.join),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: connectDirect,
                    child: const Text('连接设备'),
                  ),
                ]),
              ],
              _Stage.review => [
                title('邀请使用了其他中继器'),
                const Text('请与邀请方核对地址，确认后再检测连接。'),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('邀请中的地址'),
                  subtitle: Text(invite!.relay),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('当前地址'),
                  subtitle: Text(
                    host.relayAddress.isEmpty ? '未设置' : host.relayAddress,
                  ),
                ),
                buttons([
                  OutlinedButton(
                    onPressed: working ? null : () => change(_Stage.join),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: working ? null : () => save(useInvitation: true),
                    child: const Text('检测并使用'),
                  ),
                ]),
              ],
              _Stage.verify || _Stage.success => verifyPage(),
            },
            if (working) const LinearProgressIndicator(),
            if (note != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(note!, textAlign: TextAlign.center),
              ),
          ],
        ),
      ),
    );
  }
}
