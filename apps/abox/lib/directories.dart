import 'dart:async';

import 'receipt_versions.dart';

import 'dart:isolate';

import 'package:html/parser.dart' as html;
import 'package:html/dom.dart' as dom;

import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqflite/sqflite.dart' as sql;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show MethodChannel;
import 'package:material_ui/material_ui.dart';

import 'conversations.dart';
import 'space_index.dart';
import 'sensitive.dart';
import 'assist_router.dart'
    show
        FileInstruction,
        classifyAsk,
        AskKind,
        choosePeers,
        asksForDeviceList,
        forbidsAction;
import 'sync_history.dart';
import 'lan.dart';
import 'request_broker.dart';
import 'task_lane.dart';
import 'background_grant.dart';
import 'tool_approval.dart';
import 'tool_registry.dart';

part 'folder_sync.dart';
part 'workspace_files.dart';
part 'file_tasks.dart';
part 'direct_task.dart';
part 'folder_direct.dart';
part 'task_endpoint.dart';
part 'task_batch.dart';
part 'task_text.dart';
part 'continuity.dart';
part 'collaboration.dart';
part 'automation.dart';
part 'workflow.dart';
part 'skills.dart';
part 'orchestration.dart';
part 'skill_sync.dart';
part 'recovery.dart';
part 'flow_pool.dart';
part 'dispatch.dart';
part 'library_sync.dart';
part 'sync_center.dart';
part 'execution_tools.dart';
part 'open_tools.dart';
part 'service_reader.dart';

typedef Entry = Map<String, dynamic>;
const folders = MethodChannel('abox/lan');
Future<List<Entry>> folderRows([Entry? args]) async =>
    (await folders.invokeListMethod<dynamic>(
      args == null ? 'folderRoots' : 'folderList',
      args,
    ))!.map((v) => Entry.from(v)).toList();

bool visibleName(String name) =>
    name.trim().isNotEmpty &&
    !name.startsWith('.') &&
    utf8.encode(name).length <= 240 &&
    !RegExp(r'[/\\:\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]')
        .hasMatch(name);

Future<Entry> enumerate(Entry q, bool Function() valid) async {
  final searching = q['action'] == 'search';
  final term = (q['query'] as String? ?? '').toLowerCase();
  final queue = [List<String>.from(q['path'])];
  final rows = <Entry>[];
  int skip = q['offset'] ?? 0, bytes = 0;
  bool truncated = false;
  for (int i = 0; i < queue.length; i++) {
    if (!valid()) throw '请求失效';
    final path = queue[i];
    final entries = await folderRows({'root': q['root'], 'path': path});
    entries.sort(
      (a, b) => a['dir'] == b['dir']
          ? (a['name'] as String).compareTo(b['name'])
          : a['dir']
          ? -1
          : 1,
    );
    for (final item in entries) {
      final String name = item['name'];
      if (!visibleName(name)) continue;
      if (path.length >= 32) {
        truncated = true;
        continue;
      }
      final next = [...path, name];
      if (searching && item['dir']) {
        if (queue.length < 200 && next.length < 32) {
          queue.add(next);
        } else {
          truncated = true;
        }
      }
      if (searching && !name.toLowerCase().contains(term)) continue;
      if (skip-- > 0) continue;
      final row = {...item, 'path': next};
      bytes += utf8.encode(jsonEncode(row)).length;
      if (rows.length >= 50 || bytes > 300000) {
        return {'rows': rows, 'more': true};
      }
      rows.add(row);
    }
  }
  return {'rows': rows, 'truncated': truncated};
}

Future<Entry> previewFile(File file, String name) async {
  final ext = name.split('.').last.toLowerCase();
  if ({
    'txt',
    'md',
    'json',
    'csv',
    'log',
    'yaml',
    'yml',
    'xml',
    'html',
    'dart',
    'rs',
    'js',
    'py',
    'toml',
    'css',
    'kt',
    'swift',
  }.contains(ext)) {
    final input = await file.open();
    try {
      final data = await input.read(32768);
      if (data.contains(0)) throw '无法预览二进制内容';
      return {
        'text': utf8.decode(data, allowMalformed: true),
        'truncated': await input.length() > data.length,
      };
    } finally {
      await input.close();
    }
  }
  if (!{'png', 'jpg', 'jpeg', 'webp', 'gif'}.contains(ext)) {
    throw '暂不支持此格式，请下载后查看';
  }
  return previewImage(await file.readAsBytes());
}

Future<Entry> previewImage(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width * descriptor.height > 32000000) throw '图片尺寸过大';
      final scale = min(1.0, 240 / max(descriptor.width, descriptor.height));
      final codec = await descriptor.instantiateCodec(
        targetWidth: max(1, (descriptor.width * scale).round()),
        targetHeight: max(1, (descriptor.height * scale).round()),
      );
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          return {'image': base64Encode(bytes!.buffer.asUint8List())};
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

// Only render well-formed metadata. A filename must refer to the exact row
// the user saw, even when the paired device runs a different protocol version.
bool validListing(Entry query, Entry result) {
  final rows = result['rows'];
  if (rows is! List) return false;
  final parent = query['path'] as List;
  final seen = <String>{};
  for (final row in rows) {
    if (row is! Entry || row['name'] is! String) return false;
    if (query['action'] == 'roots') {
      final id = row['id'];
      if (id is! String ||
          !RegExp(r'^[a-zA-Z0-9-]{1,64}$').hasMatch(id) ||
          !seen.add(id)) {
        return false;
      }
      continue;
    }
    final path = row['path'];
    if (row['size'] is! int ||
        row['dir'] is! bool ||
        path is! List ||
        path.length <= parent.length ||
        path.length > 32 ||
        path.last != row['name'] ||
        path.any((p) => p is! String || !visibleName(p)) ||
        !seen.add(path.join('/'))) {
      return false;
    }
    for (var i = 0; i < parent.length; i++) {
      if (path[i] != parent[i]) return false;
    }
  }
  return true;
}

class DirectoryService {
  DirectoryService(this.lan, this.book, this.context) {
    book.agents.mesh.reviewSync = _reviewConfig;
    book.execution.tools = executeTools;
    book.execution.dispatchOpen = dispatchOpen;
    book.execution.recoverFile = recoverFile;
    book.services.read = readPublished;
  }

  Future<bool> _reviewConfig(String peer, bool Function() valid) async {
    final timer = Stopwatch()..start();
    bool live() =>
        !closed &&
        context.mounted &&
        valid() &&
        timer.elapsed.inSeconds < 60 &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (asking || !live()) return false;
    asking = true;
    try {
      final answer = await reviewTool(
        context,
        peer,
        live,
        agentSyncNotice,
        null,
        null,
        '开启同步',
        false,
        false,
        '同步智能体与模型？',
      );
      return answer == Access.ask && live();
    } finally {
      asking = false;
    }
  }

  final Lan lan;
  final Conversations book;
  final BuildContext context;
  int get inFlight => pending.length;
  late final pending = RequestBroker(lan, book.tools.fileRevision);
  late final tasks = FileTasks(this);
  final directJobs = <Entry>[];
  late final workspace = WorkspaceFiles(this);
  late final sync = FolderSync(this);
  late final library = LibrarySync(this);
  bool closed = false, asking = false;
  List<Peer> get online => closed
      ? []
      : lan.read().peers.where((p) => p.connected && p.trusted).toList();
  void dispose() {
    closed = true;
    tasks.stop();
    workspace.stop();
    library.stop();
    book.agents.mesh.reviewSync = null;
    book.execution.dispatchOpen = null;
    book.execution.recoverFile = null;
    book.services.read = null;
    book.execution.tools = null;
    book.agents.mesh.stop();
    sync.stop();
    pending.close();
  }

  Future<Entry> Function(String, String, Entry, bool Function())?
  onClipboardWrite;
  void Function(Peer, DeviceInfo)? onReport;
  final _requested = <String, String>{};
  void exchangeInfo(List<Peer> peers) {
    final active = {
      for (final p in peers)
        if (p.trusted && p.connected && p.session.isNotEmpty) p.id: p.session,
    };
    _requested.removeWhere((id, session) => active[id] != session);
    lan.deviceInfo.removeWhere((id, info) => active[id] != info.$1);
    for (final p in peers) {
      if (active[p.id] != p.session || _requested[p.id] == p.session) continue;
      _requested[p.id] = p.session;
      unawaited(_fetchInfo(p));
    }
  }

  Future<bool> refreshInfo(Peer peer) async {
    if (closed ||
        !peer.trusted ||
        !peer.connected ||
        peer.session.isEmpty ||
        !online.any((p) => p.id == peer.id && p.session == peer.session)) {
      return false;
    }
    _requested[peer.id] = peer.session;
    return _fetchInfo(peer, 2);
  }

  Future<bool> _fetchInfo(Peer peer, [int attempt = 0]) async {
    try {
      final result = await request(peer, {
        'action': 'device_info',
        'root': '',
        'path': [],
      });
      final info = DeviceInfo.parse(result);
      if (!closed && info != null && _requested[peer.id] == peer.session) {
        lan.deviceInfo[peer.id] = (peer.session, info);
        onReport?.call(peer, info);
        return true;
      }
    } catch (_) {
      // Initial directory requests may race a reconnect or a busy peer.
      if (attempt < 2) {
        await Future<void>.delayed(Duration(seconds: 2 << attempt));
        if (!closed && _requested[peer.id] == peer.session) {
          return _fetchInfo(peer, attempt + 1);
        }
      }
    }
    return false;
  }

  void listed(String id, Entry result) => pending.receive(id, result);
  Future<Entry> request(
    Peer p,
    Entry q, {
    void Function(void Function())? onCancel,
  }) async {
    final result = await pending.send(p, q, onCancel: onCancel);
    if (q['action'].startsWith('task_') ||
        q['action'].startsWith('workspace_') ||
        q['action'] == 'agent_rpc' ||
        q['action'] == 'device_info' ||
        q['action'] == 'linux_admin' ||
        q['action'] == 'linux_files' ||
        q['action'].startsWith('library_') ||
        q['action'].startsWith('sync_')) {
      return result;
    }
    if (q['action'] == 'space') {
      if (!validSpacePage(result)) throw '对方返回了无效的信息';
    } else if (q['action'] == 'space_file' || q['action'] == 'space_tree') {
      final t = Transfer(result['transfer']);
      if (!t.incoming ||
          t.peer != p.id ||
          t.status != 'complete' ||
          t.size.toString() != q['query'] ||
          t.directory != (q['action'] == 'space_tree')) {
        throw '文件接收未完成';
      }
      book.info.transfers([t]);
    } else if (q['action'] == 'preview') {
      if (result['image'] is String) {
        final bytes = base64Decode(result['image']);
        if (bytes.length < 24 ||
            bytes[0] != 137 ||
            bytes[1] != 80 ||
            bytes[2] != 78 ||
            bytes[3] != 71 ||
            bytes.buffer.asByteData().getUint32(16) > 240 ||
            bytes.buffer.asByteData().getUint32(20) > 240) {
          throw '无效的缩略图';
        }
      } else if (result['text'] is! String || result['image'] != null) {
        throw '无效的预览';
      }
    } else if (q['action'] != 'note' &&
        q['action'] != 'download' &&
        !validListing(q, result)) {
      throw '对方返回了无效目录';
    }
    return result;
  }

  Future<void> sendNote(Peer peer, String text) async {
    if (text.trim().isEmpty || utf8.encode(text).length > 65536) {
      throw '文本不能为空或超过 64 KiB';
    }
    final r = await request(peer, {
      'action': 'note',
      'path': [],
      'root': '',
      'query': text,
    });
    if (r['received'] != true) throw '对方未确认接收';
    if (!closed) book.info.add(text, peer: peer.id, outgoing: true);
  }

  Future<void> serve(Entry e) async {
    final String peer = e['peer'], id = e['id'];
    final Entry q = e['request'];
    final action = q['action'];
    final path = List<String>.from(q['path']);
    if (action == 'task_rpc' || action == 'task_fetch') {
      await tasks.host.serve(e);
      return;
    }
    if (action.startsWith('workspace_')) {
      await workspace.serve(e);
      return;
    }
    if (action == 'linux_admin' || action == 'linux_files') {
      lan.clip({
        'op': 'serve',
        'id': id,
        'result': {'error': '仅支持 Linux 无界面客户端'},
      });
      return;
    }
    if (action == 'agent_rpc') {
      if (closed || !lan.clip({'op': 'pending', 'id': id})) return;
      Entry reply;
      try {
        if (!online.any((p) => p.id == peer && p.session == e['session'])) {
          throw '会话已断开';
        }
        final Entry request = jsonDecode(q['query']);
        if (const {'clipPrepare', 'clipCommit'}.contains(request['op'])) {
          final handler = onClipboardWrite;
          if (handler == null) throw '对端不支持剪贴板写入';
          reply = await handler(
            peer,
            e['session'],
            request,
            () => !closed && lan.clip({'op': 'pending', 'id': id}),
          );
        } else {
          reply = {
            'v': 1,
            ...await book.agents.mesh.reply(peer, e['session'], request),
          };
        }
      } catch (error) {
        reply = {'error': error is String ? error : '智能体请求无效'};
      }
      if (!closed &&
          online.any((p) => p.id == peer && p.session == e['session'])) {
        lan.clip({'op': 'serve', 'id': id, 'result': reply});
      }
      return;
    }
    if (action == 'device_info') {
      bool active() =>
          !closed &&
          online.any((p) => p.id == peer && p.session == e['session']);
      if (closed) return;
      // On first pairing the other side may send its request just before
      // the session becomes visible. Reply immediately so it can retry.
      if (!active()) {
        lan.clip({
          'op': 'serve',
          'id': id,
          'result': {'error': '连接尚未就绪'},
        });
        return;
      }
      bool permitted() =>
          book.tools.access(ToolSpec.remote, peer) != Access.deny;
      Entry? info;
      try {
        if (permitted()) {
          if (Platform.isWindows) {
            // The Windows runner has no mobile folder plugin. Only advertise
            // platform data, never the account or the machine's network name.
            info = {
              'platform': 'Windows',
              'model': DeviceNames.localName,
              'system':
                  RegExp(r'\d+(?:\.\d+)+')
                      .firstMatch(Platform.operatingSystemVersion)?[0] ??
                  '桌面版',
              'app': const String.fromEnvironment(
                'FLUTTER_APP_VERSION',
                defaultValue: '桌面版',
              ),
            };
          } else {
            info = await folders.invokeMapMethod<String, dynamic>('deviceInfo');
          }
        }
      } catch (_) {
        /* Unavailable on old native hosts. */
      }
      if (active()) {
        lan.clip({
          'op': 'serve',
          'id': id,
          'result': permitted() && info != null ? info : {'error': '设备信息不可用'},
        });
      }
      return;
    }
    if (action.startsWith('library_')) {
      // The incoming stream can precede local publication of a new session.
      // Reply without data so the peer can retry instead of holding the slot.
      if (!closed && lan.clip({'op': 'pending', 'id': id})) {
        Entry reply;
        try {
          if (!online.any((p) => p.id == peer && p.session == e['session'])) {
            throw '连接尚未就绪';
          }
          reply = library.reply(peer, q);
        } catch (error) {
          reply = {'error': error is String ? error : '资料库请求无效'};
        }
        lan.clip({'op': 'serve', 'id': id, 'result': reply});
      }
      return;
    }
    if (action.startsWith('sync_')) {
      if (!closed &&
          online.any((p) => p.id == peer && p.session == e['session'])) {
        Entry reply;
        try {
          reply = sync.reply(peer, q);
        } catch (_) {
          reply = {'error': '同步任务不可用'};
        }
        lan.clip({'op': 'serve', 'id': id, 'result': reply});
      }
      return;
    }
    final note = action == 'note';
    final space = action == 'space';
    final retrieve = action == 'space_file' || action == 'space_tree';
    final spec = space
        ? ToolSpec.space
        : retrieve
        ? ToolSpec.retrieve
        : note
        ? ToolSpec.notes
        : ToolSpec.folders;
    final tools = book.tools;
    final description = const {
      'space': '搜索信息空间',
      'space_file': '获取已收文件',
      'space_tree': '获取已收文件夹',
      'note': '发送文本到本机信息空间',
      'roots': '列出授权目录',
      'list': '浏览目录',
      'search': '搜索文件',
      'preview': '预览文件',
      'download': '下载文件',
    }[action]!;
    final clock = Stopwatch()..start();
    bool valid() =>
        !closed &&
        online.any((p) => p.id == peer && p.session == e['session']) &&
        lan.clip({'op': 'pending', 'id': id});
    bool granted() => tools.authorized(spec, peer, e['session']);
    bool once = false;
    bool authorized() =>
        valid() && (once ? tools.access(spec, peer) == Access.ask : granted());
    File? staged;
    Entry reply = {};
    try {
      if (!valid() || tools.access(spec, peer) == Access.deny) throw '访问已拒绝';
      if ((space || retrieve) && (book.loading || book.storageUnavailable)) {
        throw '信息空间暂不可用';
      }
      bool maySend() =>
          tools.access(ToolSpec.files, peer) != Access.deny &&
          tools.access(ToolSpec.space, peer) != Access.deny &&
          canRetrieve(book.info, q);
      if (retrieve && !maySend()) throw '文件不存在或访问被拒绝';
      final roots = note || space || retrieve ? <Entry>[] : await folderRows();
      final root = roots.where((r) => r['id'] == q['root']).firstOrNull;
      if (!note && !space && !retrieve && action != 'roots' && root == null) {
        throw '目录已撤销';
      }
      if (!granted()) {
        bool reviewable() =>
            valid() &&
            tools.access(spec, peer) == Access.ask &&
            clock.elapsed.inSeconds < 60;
        if (asking || !context.mounted || !reviewable()) throw '对方忙或请求已失效';
        asking = true;
        try {
          final choice = await reviewTool(
            context,
            peer,
            reviewable,
            space
                ? '$description · ${spaceKinds.entries.singleWhere((v) => v.value == q["root"]).key} · ${q["query"] == "" ? "此类全部内容" : q["query"]}\n匹配项会向对方显示全文、分类及收藏状态，剪贴板只包含已收藏内容。'
                : retrieve
                ? '$description「${path.single}」 · ${sizeText(int.parse(q["query"]))}，允许后将发送完整内容。'
                : note
                ? '$description（${utf8.encode(q["query"]).length} 字节）'
                : '$description\n${[if (root != null) root["name"], ...path].join("/")}\n${q["query"] ?? ""}',
            spec,
          );
          once = choice == Access.ask;
          if (choice == Access.session &&
              reviewable() &&
              tools.grantSession(spec, peer, e['session'])) {
            book.audit(spec, peer, '本次连接允许');
          }
        } finally {
          asking = false;
        }
        if (!once && !granted()) throw '访问已拒绝';
      }
      if (!authorized()) throw '授权已失效';
      if (space) {
        final source = online.firstWhere(
          (p) => p.id == peer && p.session == e['session'],
        );
        reply = spacePage(
          book.info,
          q,
          clips:
              source.clipboard != 'block' &&
              tools.access(ToolSpec.clipboard, peer) != Access.deny,
        );
      } else if (retrieve) {
        if (!maySend()) throw '已撤销或收件已变更';
        reply = {'approved': true};
      } else if (note) {
        if (book.loading || book.storageUnavailable) throw '本机存储不可用';
        book.info.add(q['query'], peer: peer);
        reply = {'received': true};
      } else if (action == 'roots') {
        reply = {'rows': await folderRows()};
      } else if (action == 'list' || action == 'search') {
        reply = await enumerate(q, authorized);
      } else {
        final preview = action == 'preview';
        final token = await folders.invokeMethod<String>('folderStage', {
          ...q,
          'limit': preview ? 16 << 20 : 16 << 30,
        });
        staged = File('${lan.path}/outbox/$token');
        reply = preview
            ? await previewFile(staged, path.last)
            : {'token': token};
      }
      if (root != null &&
          !(await folderRows()).any((r) => r['id'] == root['id'])) {
        throw '目录已撤销';
      }
      if (!authorized()) throw '授权已失效';
    } catch (error) {
      reply = {'error': error is String ? error : '读取失败，请检查目录权限、文件大小或可用空间'};
    } finally {
      final accepted =
          !closed && lan.clip({'op': 'serve', 'id': id, 'result': reply});
      if (staged != null && (!accepted || reply['token'] == null)) {
        try {
          await staged.delete();
        } on FileSystemException {
          /* Already removed. */
        }
      }
      if (!closed) {
        book.audit(
          spec,
          peer,
          '$description · ${!accepted ? "请求失效" : reply["error"] ?? (once ? "允许一次" : "连接授权")}',
        );
      }
    }
  }
}
