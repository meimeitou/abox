import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart' show MobileScanner;
import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'lan.dart';
import 'share_inbox.dart';
import 'storage_center.dart';
import 'conversations.dart';
import 'tool_registry.dart';
import 'tool_approval.dart';
import 'receive_center.dart';
import 'receipt_versions.dart';
import 'relay_port.dart';
import 'workspace.dart';
import 'clipboard.dart';
import 'connection_runtime.dart';
import 'directories.dart' show DirectoryService;

part 'pairing.dart';

class Devices extends StatefulWidget {
  const Devices({
    super.key,
    required this.runtime,
    required this.enabled,
    required this.coreStatus,
    required this.onTheme,
  });
  final ConnectionRuntime runtime;
  final String coreStatus;
  final ValueChanged<bool> onTheme;
  final bool enabled;
  @override
  State<Devices> createState() => _DevicesState();
}

class _DevicesState extends State<Devices> with WidgetsBindingObserver {
  Conversations get book => runtime.book;
  late final inbox = ShareInbox(
    () => runtime.files,
    message,
    onQueued: () {
      if (mounted && lan != null) refresh();
    },
  );
  late final sync = ClipSync(book);
  Timer? maintenance;
  ConnectionRuntime get runtime => widget.runtime;
  Lan? get lan => runtime.lan;
  ClipboardController? get clips => runtime.clipboard;
  bool get syncSupported =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
  LanState? data;
  String? error;
  bool starting = false;
  bool internet = false;
  static const configuredRelay = String.fromEnvironment('ABOX_RELAY_HOST');
  bool usePrivate = configuredRelay.isNotEmpty;
  String relayAddress = configuredRelay;
  bool testingRelay = false;
  String get relayStatus => !internet
      ? '仅局域网'
      : data?.relayReady == true
      ? '中继器已连接'
      : '中继器连接中';
  bool picking = false;

  bool get busy =>
      (widget.enabled && inbox.sending) ||
      picking ||
      (data?.transfers.any((t) => t.active) ?? false);

  @override
  void initState() {
    super.initState();
    if (widget.enabled) {
      WidgetsBinding.instance.addObserver(this);
      inbox.start();
      inbox.addListener(redrawInbox);
      unawaited(restore());
      maintenance = Timer.periodic(
        const Duration(hours: 6),
        (_) => unawaited(TransferStorage.automatic()),
      );
    }
  }

  void redrawInbox() {
    if (mounted) setState(() {});
  }

  bool ready = false, enabled = false;
  File? settingsFile;
  final names = <String, String>{};
  Future<void> restore() async {
    await book.load();
    unawaited(TransferStorage.automatic());
    if (!mounted) return;
    if (usePrivate) {
      try {
        relayAddress = normalizeRelay(configuredRelay);
      } catch (_) {
        relayAddress = '';
        usePrivate = false;
      }
    }
    try {
      final file = File('${await Lan.dataDirectory()}/connections.json');
      settingsFile = file;
      if (await file.exists()) {
        final prefs = jsonDecode(await file.readAsString()) as Map;
        names.addAll(Map<String, String>.from(prefs['names'] ?? {}));
        DeviceNames.models.addAll(
          Map<String, String>.from(prefs['deviceModels'] ?? {}),
        );
        final timestamps = prefs['lastReports'];
        if (timestamps is Map) {
          for (final e in timestamps.entries) {
            if (e.key is String &&
                e.value is int &&
                e.value > 0 &&
                e.value <= DateTime.now().millisecondsSinceEpoch) {
              DeviceNames.lastReports[e.key] = e.value;
            }
          }
        }
        DeviceNames.update('', const [], names);
        final private = prefs['private'] == true;
        if (prefs['relay'] is String && prefs['relay'] != '') {
          relayAddress = normalizeRelay(prefs['relay']);
        }
        usePrivate = private && relayAddress.isNotEmpty;
        internet = prefs['internet'] == true && (!private || usePrivate);
        enabled = prefs['enabled'] == true;
      }
    } catch (_) {
      error = '无法恢复连接设置，请手动开启';
      enabled = internet = false;
    }
    if (!mounted) return;
    setState(() => ready = true);
    if (enabled) await toggle(true, restoreOnly: true);
    await inbox.scan();
  }

  // Small, infrequent writes. Never persist connection grants.
  void remember() {
    if (testingRelay) return;
    try {
      final file = settingsFile!;
      file.parent.createSync(recursive: true);
      final temp = File('${file.path}.tmp');
      temp.writeAsStringSync(
        jsonEncode({
          'names': names,
          'deviceModels': DeviceNames.models,
          'lastReports': DeviceNames.lastReports,
          'enabled': enabled,
          'internet': internet,
          'private': usePrivate,
          'relay': relayAddress,
        }),
        flush: true,
      );
      temp.renameSync(file.path);
    } catch (_) {
      message('连接偏好保存失败，请检查存储空间');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.inactive) {
      runtime.background(state != AppLifecycleState.resumed);
    }
    if (state == AppLifecycleState.paused && ready) inbox.background();
    if (state == AppLifecycleState.resumed && ready) {
      runtime.files?.sync.resume();
      inbox.resume();
      unawaited(TransferStorage.automatic());
      unawaited(inbox.scan());
    }
    if (state == AppLifecycleState.resumed && ready && enabled && !starting) {
      if (lan == null) {
        unawaited(toggle(true, restoreOnly: true));
      } else {
        runtime.networkChanged();
        refresh();
      }
    }
  }

  void rename(Peer peer, String name) {
    peer.alias = name.isEmpty ? null : name;
    if (name.isEmpty) {
      names.remove(peer.id);
    } else {
      names[peer.id] = name;
    }
    remember();
    if (lan != null) refresh();
  }

  Future<void> setRelay(String? address) async {
    if (!ready || busy || testingRelay || starting) throw '请等当前传输或连接完成后再试';
    final old = (internet, usePrivate, relayAddress, enabled);
    final running = lan != null;
    setState(() => testingRelay = true);
    try {
      if (running) stop();
      internet = address != null;
      if (address != null) {
        usePrivate = true;
        relayAddress = address;
        enabled = true;
      }
      if (running || address != null) await toggle(true, restoreOnly: true);
      if (!mounted) return;
      if (address != null) {
        for (
          int i = 0;
          i < 40 && mounted && lan != null && data?.relayReady != true;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
        if (!mounted) return;
        if (data?.relayReady != true) throw '连接失败，请检查地址、证书及设备白名单。已恢复原设置。';
      }
      testingRelay = false;
      remember();
    } catch (_) {
      if (mounted) {
        stop();
        internet = old.$1;
        usePrivate = old.$2;
        relayAddress = old.$3;
        enabled = old.$4;
        if (running) await toggle(true, restoreOnly: true);
      }
      rethrow;
    } finally {
      if (mounted) setState(() => testingRelay = false);
    }
  }

  void message(String text) {
    if (mounted) {
      showAppNotice(context, text);
    }
  }

  Future<void> send(Peer peer, {String? method}) async {
    final service = lan;
    if (service == null || picking || inbox.sending) return;
    if (inbox.rows.isNotEmpty) {
      if (inbox.target != null && inbox.target != peer.id) {
        message('待分享内容已指定其他设备，请先处理或丢弃');
        return;
      }
      await inbox.choose(context, internet, only: peer.id);
      return;
    }
    setState(() => picking = true);
    final staged = <FileSystemEntity>[];
    try {
      // The Windows runner currently supports selecting files only.
      if (Platform.isWindows) method ??= 'pickFiles';
      final folder =
          method ??
          await showDialog<String>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: const Text('选择发送内容'),
              children: [
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, 'pickFiles'),
                  child: const ListTile(
                    leading: Icon(Icons.file_copy_outlined),
                    title: Text('选择文件'),
                    subtitle: Text('可多选，最多 100 项'),
                  ),
                ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, 'pickFolder'),
                  child: const ListTile(
                    leading: Icon(Icons.folder_outlined),
                    title: Text('选择文件夹'),
                    subtitle: Text('原样还原子目录、隐藏文件和空目录'),
                  ),
                ),
              ],
            ),
          );
      if (folder == null || !mounted || service != lan) return;
      final picked = await Lan.pickBatch(folder);
      for (final row in picked) {
        final path = '${service.path}/outbox/${row["token"]}';
        staged.add(row['tree'] == true ? Directory(path) : File(path));
      }
      if (picked.isEmpty || !mounted || service != lan) return;
      final selected = await checkNames(context, picked);
      if (selected == null || !mounted || service != lan) return;
      final name =
          selected
              .map(
                (e) => e['tree'] == true
                    ? '${e["name"]} · ${e["count"]} 个文件'
                    : e["name"],
              )
              .take(6)
              .join('\n') +
          (selected.length > 6 ? '\n…' : '');
      final size = selected.fold<int>(0, (sum, r) => sum + (r['size'] as int));
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('发送给 ${peer.cardName}？'),
          scrollable: true,
          content: Text(
            '${peer.cardName.contains(peer.label) ? "" : "设备编号 · ${peer.label}\n"}'
            '$name\n${selected.length} 项 · ${sizeText(size)}\n${peer.status}\n${internet ? "网络可能切换到中继或蜂窝网络，传输会消耗流量。" : "仅限局域网传输。"}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(peer.connected ? '发送' : '上线后发送'),
            ),
          ],
        ),
      );
      if (yes != true || !mounted || service != lan) return;
      await inbox.stageBatch(peer, [
        for (final row in selected)
          {
            ...row,
            'file':
                staged[picked.indexWhere((r) => r['token'] == row['token'])],
          },
      ], internet: internet);
    } catch (e) {
      message('选取文件失败：$e');
    } finally {
      for (final file in staged) {
        try {
          if (await file.exists()) await file.delete(recursive: true);
        } on FileSystemException {
          message('无法删除暂存副本');
        }
      }
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> save(Transfer t) async {
    try {
      if (await Lan.exportFile(t) == true) message('文件已另存');
    } catch (e) {
      message('另存失败，请选择新文件名或其他位置。$e');
    }
  }

  final replacements = <String, ({String old, String session})>{};
  bool reviewingReceipt = false;
  Future<void> reviewIncoming(Transfer t) async {
    final service = lan;
    if (service == null || reviewingReceipt || reviewing) return;
    bool live() =>
        mounted &&
        service == lan &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        service.read().transfers.any(
          (v) =>
              v.id == t.id &&
              v.incoming &&
              v.peer == t.peer &&
              v.session == t.session &&
              v.status == 'waiting',
        );
    bool grantable() =>
        t.session.isNotEmpty &&
        book.tools.access(ToolSpec.receive, t.peer) == Access.ask &&
        book.tools.access(ToolSpec.files, t.peer) != Access.deny;
    reviewingReceipt = true;
    try {
      if (!live()) return;
      final decision = await reviewReceipt(
        context,
        t,
        session: grantable(),
        internet: internet,
      );
      if (decision == null || !live()) return;
      if (decision == ReceiveDecision.reject) {
        service.answer(t.id, false);
        return;
      }
      Receipt? old;
      if (!t.directory) {
        final files = await receipts('${service.path}/inbox');
        if (!mounted || !live()) return;
        old = files
            .where(
              (r) =>
                  !r.t.directory &&
                  r.replacedBy == null &&
                  r.t.name == t.name &&
                  r.t.peer == t.peer &&
                  r.t.id != t.id,
            )
            .firstOrNull;
        if (old != null) {
          final choice = await compareReceipts(context, [
            (
              name: t.name,
              size: t.size,
              time: null,
              oldSize: old.t.size,
              oldTime: old.date.millisecondsSinceEpoch,
            ),
          ]);
          if (choice == null || !live()) return;
          if (choice == ConflictChoice.skip) {
            service.answer(t.id, false);
            return;
          }
          if (choice != ConflictChoice.replace) old = null;
        }
      }
      if (!live() ||
          book.tools.access(ToolSpec.receive, t.peer) == Access.deny) {
        return;
      }
      if (decision != ReceiveDecision.once && !grantable()) return;
      if (!service.answer(t.id, true)) return;
      if (old != null) replacements[t.id] = (old: old.t.id, session: t.session);
      accepting.add(t.id);
      if (decision == ReceiveDecision.session) {
        book.tools.grantSession(ToolSpec.receive, t.peer, t.session);
      } else if (decision == ReceiveDecision.all) {
        book.tools.grantAll(t.peer, t.session, true, once: true);
      }
      book.audit(ToolSpec.receive, t.peer, switch (decision) {
        ReceiveDecision.session => '本次连接允许自动接收',
        ReceiveDecision.all => '本次连接允许全部已开放操作',
        _ => '允许一次',
      });
      refresh();
    } catch (_) {
      if (mounted) message('本次请求已变化，请在任务中重新检查');
    } finally {
      reviewingReceipt = false;
    }
  }

  Future<void> applyReplacement(String root, String old, String next) async {
    try {
      final pair = {old: next};
      await ReceiptVersions.replace(root, pair);
      if (!mounted) return;
      showAppNotice(
        context,
        '已替换同名文件，原件保存在历史版本',
        action: SnackBarAction(
          label: '撤销',
          onPressed: () async {
            try {
              await ReceiptVersions.replace(root, pair, undo: true);
              if (mounted) message('已恢复原文件');
            } catch (_) {
              if (mounted) message('请在收件箱查看历史版本');
            }
          },
        ),
      );
    } catch (_) {
      if (mounted) message('无法替换，已保留两份');
    }
  }

  Widget task(Transfer t) {
    final ask =
        t.status == 'waiting' && t.incoming && !accepting.contains(t.id);
    final saved = t.status == 'complete' && t.incoming;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.name, style: Theme.of(context).textTheme.titleMedium),
            Text(
              '${t.incoming ? "来自" : "发往"} ${DeviceNames.text(t.peer)} · ${sizeText(t.size)}',
            ),
            if (t.directory)
              Text('文件夹 · ${t.tree!["completed"]}/${t.tree!["count"]} 个文件'),
            Text(t.label),
            if (t.blockPull) ...[
              Text(t.blockSummary),
              for (final source in t.sources.entries)
                Text(
                  '${DeviceNames.text(source.key)} · ${sizeText(source.value)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
            if (ask && t.tree?['conflict'] == true) ...[
              const Text('收件箱中已有同名目录。默认保留两份，相同内容自动复用。'),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => lan?.resolveTree(t.id, replace: false),
                    child: const Text('跳过此目录'),
                  ),
                  TextButton(
                    onPressed: () async {
                      final svc = lan;
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('替换整个同名目录？'),
                          content: Text(
                            '新目录完整接收后将删除旧的「${t.name}」，旧目录中独有的文件也会删除。',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('确认替换'),
                            ),
                          ],
                        ),
                      );
                      if (mounted && ok == true && svc == lan) {
                        svc?.resolveTree(t.id, replace: true);
                      }
                    },
                    child: const Text('替换目录'),
                  ),
                ],
              ),
            ],
            if (t.status == 'transferring') ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: t.size > 0 ? t.done / t.size : 0),
              const SizedBox(height: 6),
              Text(
                '${sizeText(t.done)} / ${sizeText(t.size)} · ${t.size == 0 ? 0 : (100 * t.done / t.size).floor()}%',
              ),
            ],
            if (t.protocol > 0 &&
                (t.status == 'transferring' || t.status == 'complete'))
              Text(
                transferRate(t),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            if (ask) ...[
              if (internet) const Text('接收可能使用中继或蜂窝流量。'),
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => lan?.answer(t.id, false),
                    child: const Text('拒绝'),
                  ),
                  FilledButton(
                    onPressed: () => reviewIncoming(t),
                    child: Text(t.tree?['conflict'] == true ? '保留两份' : '接收选项'),
                  ),
                ],
              ),
            ],
            if (t.resumed > 0)
              Text(
                '已复用 ${sizeText(t.resumed)} · 本次传输 ${sizeText(t.done - t.resumed)}',
              ),
            if (saved && !t.directory)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => save(t),
                  child: const Text('另存为…'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void stop() {
    if (widget.enabled) inbox.syncSystem(const [], disconnected: true);
    accepting.clear();
    replacements.clear();
    runtime.stop();
    data = null;
  }

  @override
  void dispose() {
    stop();
    if (widget.enabled) inbox.dispose();
    WidgetsBinding.instance.removeObserver(this);
    maintenance?.cancel();
    DeviceNames.clear();
    sync.closed = true;
    super.dispose();
  }

  Future<void> toggle(bool on, {bool restoreOnly = false}) async {
    if (starting || !ready || !widget.enabled || (on && lan != null)) return;
    if (!restoreOnly) {
      enabled = on;
      remember();
    }
    if (!on) {
      setState(() {
        stop();
        error = null;
      });
      return;
    }
    setState(() {
      starting = true;
      error = null;
    });
    try {
      await runtime.start(
        open: () => Lan.open(
          onNetworkChange: runtime.networkChanged,
          internet: internet,
          relayHost: internet && usePrivate ? relayAddress : null,
        ),
        directories: (service) {
          service.aliases = names;
          return DirectoryService(service, book, context)
            ..onReport = (peer, info) {
              if (mounted && lan == service && peer.connected && peer.trusted) {
                DeviceNames.rememberReport(peer, info);
                DeviceNames.lastReports[peer.id] =
                    DateTime.now().millisecondsSinceEpoch;
                remember();
              }
            };
        },
        attachClipboard: (files) => ClipboardController.supported
            ? ClipboardController(files, context, redrawInbox, message, sync)
            : null,
        refresh: refresh,
        syncSupported: syncSupported,
      );
    } catch (e) {
      if (mounted) stop();
      if (mounted) setState(() => error = '无法启动设备连接：$e');
    } finally {
      if (mounted) setState(() => starting = false);
    }
  }

  // Rust may report 'waiting' for another snapshot after the command is queued.
  final accepting = <String>{};
  void refresh() {
    try {
      if (!mounted || runtime.files == null) return;
      final next = runtime.snapshot(syncSupported: syncSupported);
      if (DeviceNames.update(next.id, next.peers, names)) remember();
      if (!testingRelay && !book.loading && !book.storageUnavailable) {
        inbox.pump(next.peers, internet);
      }
      inbox.syncSystem(next.transfers);
      final service = lan!;
      data = next;
      if (!book.loading && !book.storageUnavailable) {
        book.info.transfers(next.transfers);
        for (final t in next.transfers) {
          if (t.active) continue;
          final previous = replacements.remove(t.id);
          if (previous != null &&
              t.incoming &&
              t.status == 'complete' &&
              previous.session == t.session) {
            unawaited(
              applyReplacement('${service.path}/inbox', previous.old, t.id),
            );
          }
        }
        accepting.retainAll(
          next.transfers.where((t) => t.status == 'waiting').map((t) => t.id),
        );
        for (final t in next.transfers) {
          if (inbox.suspended ||
              !t.incoming ||
              t.status != 'waiting' ||
              accepting.contains(t.id)) {
            continue;
          }
          final policy = book.tools.reception(
            t.peer,
            t.session,
            internet: internet,
          );
          if (policy == Access.ask ||
              policy.persistent && book.warning != null) {
            continue;
          }
          final allow = policy != Access.deny;
          if (service.answer(t.id, allow)) {
            accepting.add(t.id);
            book.audit(
              ToolSpec.receive,
              t.peer,
              policy == Access.session
                  ? '本次连接自动接收'
                  : allow
                  ? '${policy.label} · ${sizeText(t.size)}'
                  : '按策略拒绝接收',
            );
          }
        }
      }
      if (!book.loading && service.hasRig && !reviewing && !reviewingReceipt) {
        final pending = service.agentState()?['pending'];
        if (pending != null) unawaited(review(service, pending));
      }
      setState(() {
        data = next;
        error = next.error;
      });
    } catch (e) {
      setState(() {
        stop();
        error = '读取失败：$e';
      });
    }
  }

  bool reviewing = false;
  Future<void> review(Lan service, Map<String, dynamic> request) async {
    reviewing = true;
    final id = request['id'] as int;
    final peer = request['peer'] as String;
    final spec = ToolSpec.byId(request['name']);
    bool valid() =>
        mounted &&
        lan == service &&
        service.agentState()?['pending']?['id'] == id;
    bool connected() =>
        data?.peers.any(
          (p) =>
              p.trusted &&
              p.connected &&
              p.id == peer &&
              p.session == request["session"],
        ) ==
        true;
    try {
      var access = spec?.isRemote == true && !book.storageUnavailable
          ? book.tools.access(spec!, peer)
          : Access.deny;
      bool allow = false;
      if (access == Access.ask) {
        if (WidgetsBinding.instance.lifecycleState !=
            AppLifecycleState.resumed) {
          return;
        }
        final choice = await reviewTool(
          context,
          peer,
          valid,
          request['detail'] ?? '',
          spec,
        );
        allow = choice != null;
        if (choice == Access.session &&
            valid() &&
            connected() &&
            book.tools.grantSession(spec!, peer, request['session'])) {
          access = Access.session;
        } else if (choice == Access.session) {
          allow = false;
        }
      } else if (access == Access.session) {
        allow = connected();
      }
      if (!mounted) return;
      final live = valid();
      allow =
          allow &&
          live &&
          connected() &&
          book.tools.access(spec!, peer) == access &&
          (access == Access.session ||
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed);
      final ok =
          live && service.agent({'action': 'answer', 'id': id, 'allow': allow});
      final label = !ok
          ? '请求已撤回或过期'
          : allow
          ? (access == Access.session ? '本次连接已批准' : '已允许一次')
          : access == Access.deny
          ? '策略已拒绝'
          : '已拒绝';
      if (spec != null) book.audit(spec, peer, label);
    } finally {
      reviewing = false;
    }
  }

  Future<void> confirm(Peer peer) async {
    final service = lan;
    if (!peer.trusted) service?.invite(peer.id);
    var name = peer.alias ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => PairDialog(peer: peer, onName: (v) => name = v.trim()),
    );
    if (!mounted || service == null || service != lan || ok != true) return;
    if (!service.trust(peer.id, !peer.trusted)) {
      setState(() => error = '操作失败，请重新开启局域网发现');
      return;
    }
    if (peer.trusted) {
      book.info.library.revoke(peer.id);
      runtime.files?.sync.unpair(peer.id);
      book.agents.revoke(peer.id);
      book.replica.unlink(peer.id);
      runtime.files?.tasks.automation.forgetPeer(peer.id);
      book.tools.revokeDevice(peer.id);
      book.audit(ToolSpec.receive, peer.id, '删除设备 · 撤销配对和授权');
      await book.save();
      if (!mounted || service != lan) return;
      names.remove(peer.id);
      DeviceNames.models.remove(peer.id);
      DeviceNames.lastReports.remove(peer.id);
      service.deviceInfo.remove(peer.id);
      remember();
      for (final job
          in inbox.jobs
              .where((j) => j.target == peer.id && j.state == 'queued')
              .toList()) {
        await inbox.change(job, 'paused');
      }
    } else if (name.isNotEmpty) {
      rename(peer, name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = data;
    final peers = state?.peers ?? <Peer>[];
    final active = lan != null;
    final quick = widget.enabled && inbox.rows.isNotEmpty && !inbox.sending
        ? book.info
              .ranked(
                peers.where(
                  (p) =>
                      p.connected &&
                      p.trusted &&
                      (inbox.target == null || inbox.target == p.id),
                ),
              )
              .firstOrNull
        : null;
    return Workspace(
      inbox: widget.enabled ? inbox : null,
      shareBanner: widget.enabled && inbox.rows.isNotEmpty
          ? Material(
              color: Theme.of(context).colorScheme.secondaryContainer,
              child: ListTile(
                leading: const Icon(Icons.ios_share),
                title: Text(
                  inbox.sending
                      ? '正在分享 · 剩余 ${inbox.rows.length} 项'
                      : inbox.retry
                      ? '待重试 · ${inbox.rows.length} 项'
                      : '待分享 · ${inbox.rows.length} 项',
                ),
                subtitle: Text(
                  inbox.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: inbox.sending
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : quick == null || inbox.rows.length > 1 || internet
                    ? const Icon(Icons.chevron_right)
                    : TextButton(
                        key: ValueKey('quick-share-${quick.id}'),
                        onPressed: () =>
                            inbox.deliver(quick, internet: internet),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 130),
                          child: Text(
                            '${inbox.retry ? "重试" : "发送"} · ${quick.cardName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                onTap: inbox.sending
                    ? null
                    : () => inbox.choose(context, internet),
              ),
            )
          : null,
      onRename: rename,
      onEnable: ready && !starting && !active ? () => toggle(true) : null,
      pairing: (step, done) => _Pairing(this, step, done, key: ValueKey(step)),
      relayStatus: relayStatus,
      connectionError: error,
      coreStatus: widget.coreStatus,
      onTheme: widget.onTheme,
      peers: peers,
      running: active,
      busy: picking || (widget.enabled && inbox.sending),
      localId: state?.id ?? '',
      clips: clips,
      directories: runtime.files,
      onSend: send,
      onReview: reviewIncoming,
      onPickFiles: (p) => send(p, method: 'pickFiles'),
      onPickMedia: (p, method) => send(p, method: method),
      onPair: confirm,
      lan: lan,
      conversations: book,
      transfers: state?.transfers ?? const [],
      transferTile: task,
      connectionSettings: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('设备连接'),
          subtitle: Text(
            !widget.enabled
                ? '请先加载 Rust 内核'
                : !active
                ? '开启后自动重连，附近设备可见本机标识和局域网地址'
                : state == null || state.id.isEmpty
                ? '正在启动…'
                : '已开启 · 启动时自动连接',
          ),
          value: active,
          onChanged: ready && !starting && !busy && !testingRelay
              ? toggle
              : null,
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.public),
          title: const Text('跨网连接'),
          subtitle: Text('请在「设备」中设置 · $relayStatus'),
        ),
        if (active && internet && !busy)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => lan?.retry(),
              icon: const Icon(Icons.refresh),
              label: const Text("重新检查网络"),
            ),
          ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (active && peers.isEmpty && error == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              state?.interfaces == 0
                  ? '等待可用的局域网地址'
                  : '正在查找附近设备…\n请在同一 Wi-Fi 下的另一台设备上开启发现。',
              textAlign: TextAlign.center,
            ),
          ),
        if (picking) const LinearProgressIndicator(),
      ],
    );
  }
}

class PairDialog extends StatelessWidget {
  const PairDialog({super.key, required this.peer, this.onName});
  final ValueChanged<String>? onName;
  final Peer peer;

  @override
  Widget build(BuildContext context) {
    final groups = RegExp('.{4}')
        .allMatches(peer.code)
        .map((m) => m[0]!)
        .toList();
    return AlertDialog(
      title: Text(peer.trusted ? '删除设备「${peer.displayName}」？' : '核对配对码'),
      content: peer.trusted
          ? const Text(
              '将断开连接，删除本机的配对、备注和相关授权，不再自动重连。已收文件和历史记录会保留。附近设备仍可能被发现，需重新配对。',
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('请在 ${peer.cardName} 上也点「配对」。两端的六组字符完全一致时，再分别确认。'),
                const SizedBox(height: 16),
                Text(
                  '${groups.take(3).join(" ")}\n${groups.skip(3).join(" ")}',
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 21,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (onName != null)
                  TextFormField(
                    initialValue: peer.alias,
                    maxLength: 24,
                    onChanged: onName,
                    decoration: const InputDecoration(
                      labelText: '设备备注（可选）',
                      hintText: '例如 工作电脑',
                    ),
                  ),
              ],
            ),
      scrollable: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('返回'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          style: peer.trusted
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                )
              : null,
          child: Text(peer.trusted ? '删除设备' : '一致，信任此设备'),
        ),
      ],
    );
  }
}
