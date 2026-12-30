part of 'directories.dart';

// Index requests carry no local file path. A receipt download always goes
// through a second authorization check on the same authenticated connection.
class LibrarySync {
  LibrarySync(this.service);
  final DirectoryService service;
  Conversations get book => service.book;
  PersonalLibrary get library => book.info.library;
  final _offers =
      <String, ({String version, int generation, List<Json> rows})>{};
  final _busy = <String>{};
  final _next = <String, DateTime>{};
  final _sessions = <String, String>{};
  final _retries = <String, int>{};
  final _abort = <String, VoidCallback>{};
  final _active = <String, String>{};
  // Small files and directories use a single source. Block downloads can share a queue.
  final _claims = <String, int>{};
  final _cooldown = <String, DateTime>{};
  bool cooling(String peer) => _cooldown[peer]?.isAfter(DateTime.now()) == true;
  String? active(String peer) => _active[peer];
  void cancel(String peer) {
    _offers.remove(peer);
    _retries.remove(peer);
    _cooldown.remove(peer);
    _abort.remove(peer)?.call();
    _next.remove(peer);
  }

  void stop() {
    for (final id in _abort.keys.toList()) {
      cancel(id);
    }
    library.cancel = null;
    _offers.clear();
    _sessions.clear();
    for (final link in library.links.values) {
      link.status = '';
    }
  }

  Entry reply(String peer, Entry q) {
    if (book.loading || book.storageUnavailable) throw '资料库暂不可用';
    final link = library.links[peer];
    if (link == null || !library.allowed(peer)) return {'denied': true};
    switch (q['action']) {
      case 'library_blocks':
      case 'library_file':
      case 'library_tree':
        return library.canServe(peer, q)
            ? {'approved': true}
            : {'error': '文件已移除或权限已撤销'};
      case 'library_index':
        var offer = _offers[peer];
        if (offer == null || offer.generation != book.info.generation) {
          final rows = library.projection(link).take(10001).toList();
          if (rows.length > 10000) throw '资料库超过一万项，请缩小共享范围';
          offer = (
            version: _nonce(),
            generation: book.info.generation,
            rows: rows,
          );
          _offers[peer] = offer;
        }
        final int offset = q['offset'] ?? 0;
        final flags = {
          'revision': offer.version,
          'fetch': link.allowFiles && library.filesAllowed(peer),
        };
        if (offset == 0 && q['root'] == offer.version) {
          return {...flags, 'same': true};
        }
        if (offset > 0 &&
            (q['root'] != offer.version || offset >= offer.rows.length)) {
          throw '索引已更新，稍后重试';
        }
        final rows = <Json>[];
        int bytes = 0;
        for (final r in offer.rows.skip(offset)) {
          bytes += utf8.encode(jsonEncode(r)).length;
          if (rows.length >= 30 || bytes > 300000) break;
          rows.add(r);
        }
        return {
          ...flags,
          'rows': rows,
          'more': offset + rows.length < offer.rows.length,
        };
      default:
        throw '不支持此资料库请求';
    }
  }

  final _wifiChecks = <String>{};
  Future<bool> _wifi() async {
    try {
      return (await const MethodChannel('abox/sync')
              .invokeMapMethod<String, dynamic>('conditions'))?['wifi'] ==
          true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _monitorWifi(String peer, LibraryCopy copy) async {
    if (!_wifiChecks.add(peer)) return;
    try {
      if (await _wifi()) return;
      final link = library.links[peer];
      if (link != null &&
          link.entries[copy.id] == copy &&
          link.policy(copy) == 'wifi' &&
          _active[peer] == copy.id) {
        _abort[peer]?.call();
        link.status = '等待 Wi-Fi';
      }
    } finally {
      _wifiChecks.remove(peer);
    }
  }

  void connections(List<Peer> peers) {
    library.cancel = cancel;
    final online = {
      for (final p in peers)
        if (p.connected && p.trusted && p.session.isNotEmpty) p.id: p,
    };
    for (final id in _sessions.keys.toList()) {
      if (_sessions[id] != online[id]?.session ||
          !library.links.containsKey(id)) {
        _sessions.remove(id);
        cancel(id);
        library.links[id]?.status = '';
      }
    }
    for (final link in library.links.values) {
      final p = online[link.peer];
      if (p == null || !library.allowed(p.id)) continue;
      if (_sessions[p.id] != p.session) {
        _sessions[p.id] = p.session;
        // Let the peer install its session handler before the first index poll.
        continue;
      }
      final active = link.entries[_active[p.id]];
      if (active != null && link.policy(active) == 'wifi') {
        unawaited(_monitorWifi(p.id, active));
      }
      if (_busy.length >= 2 ||
          _busy.contains(p.id) ||
          _next[p.id]?.isAfter(DateTime.now()) == true) {
        continue;
      }
      unawaited(_pull(p, link));
    }
  }

  void refresh(String peer) => _next.remove(peer);

  Future<void> _pull(Peer p, LibraryLink link) async {
    final id = p.id;
    _busy.add(id);
    bool valid() =>
        !service.closed &&
        library.links[id] == link &&
        _sessions[id] == p.session &&
        library.allowed(id) &&
        service.online.any((v) => v.id == id && v.session == p.session);
    Future<Entry> ask(
      String action, {
      String root = '',
      List<String> path = const [],
      String query = '',
      int offset = 0,
    }) async {
      if (!valid()) throw '连接已变化';
      final r = await service.request(p, {
        'action': action,
        'root': root,
        'path': path,
        'query': query,
        'offset': offset,
      }, onCancel: (f) => _abort[id] = f);
      if (!valid()) throw '连接已变化';
      return r;
    }

    var interval = 4;
    try {
      final incoming = <Json>[];
      String revision = link.revision;
      int offset = 0;
      while (true) {
        final response = await ask(
          'library_index',
          root: revision,
          offset: offset,
        );
        if (response['denied'] == true) {
          if (link.revision.isNotEmpty || link.entries.isNotEmpty) {
            link.clear();
            await book.save();
          }
          link.status = '对端未开启或已撤销';
          return;
        }
        if (response['revision'] is! String ||
            !_taskId.hasMatch(response['revision']) ||
            response['fetch'] is! bool) {
          throw '索引响应无效';
        }
        if (response['same'] == true) {
          if (offset != 0 || revision != response['revision']) throw '版本不一致';
          break;
        }
        if (offset != 0 && revision != response['revision']) throw '索引已变化';
        revision = response['revision'];
        if (!validLibraryPage(response)) throw '索引数据无效';
        final rows = (response['rows'] as List).cast<Json>();
        offset += rows.length;
        if (offset > 10000) throw '索引过大';
        if (library.filesAllowed(id)) incoming.addAll(rows);
        if (response['more'] == false) {
          link.merge(
            revision,
            incoming,
            fetch: response['fetch'] && library.filesAllowed(id),
          );
          await book.save();
          break;
        }
      }
      if (!valid()) return;
      link.status = '已同步';
      if (!link.canFetch || !library.filesAllowed(id)) return;
      final pending = link.entries.values.where(
        (c) => ['queued', 'auto'].contains(c.job) && link.policy(c) != 'index',
      );
      if (pending.isEmpty) return;
      final wifi = link.policy(pending.first) != 'wifi' || await _wifi();
      if (!valid()) return;
      final copy = pending
          .where((c) => wifi || link.policy(c) != 'wifi')
          .firstOrNull;
      if (copy == null) {
        link.status = '等待 Wi-Fi';
        return;
      }
      final key = copy.content.isEmpty ? '$id/${copy.id}' : copy.content;
      final blocks =
          copy.content.isNotEmpty && copy.row['size'] >= 4 * 1024 * 1024;
      final claimed = _claims[key] ?? 0;
      if (claimed != 0 && (!blocks || claimed < 0 || claimed >= 2)) return;
      // Only consider live, independently granted sources with a pending request.
      final sources = library.alternatives(link, copy);
      final peers = {
        for (final s in sources)
          if (['auto', 'queued'].contains(s.copy.job) &&
              s.link.policy(s.copy) != 'index')
            s.link.peer,
      };
      final ranked =
          service.online
              .where(
                (v) =>
                    peers.contains(v.id) &&
                    !cooling(v.id) &&
                    v.trusted &&
                    v.connected &&
                    _sessions[v.id] == v.session &&
                    !_active.containsKey(v.id) &&
                    library.links[v.id]?.status == '已同步',
              )
              .toList()
            ..sort(compareSources);
      if (!blocks && ranked.isNotEmpty && ranked.first.id != id) {
        interval = 1;
        return;
      }
      _claims[key] = blocks ? claimed + 1 : -1;
      _active[id] = copy.id;
      link.status = '正在获取 ${copy.body}';
      try {
        // A committed, immutable inbox receipt is reusable across names and peers.
        for (final item in book.info.receipts.values.toList()) {
          final t = item.file!;
          if (copy.content.isEmpty || localIdentity(item) != copy.content) {
            continue;
          }
          final path = '${service.lan.path}/inbox/${t.id}.data';
          if (await FileSystemEntity.type(path, followLinks: false) !=
                  FileSystemEntityType.file ||
              await File(path).length() != t.size) {
            continue;
          }
          if (!valid() || !['queued', 'auto'].contains(copy.job)) return;
          _complete(link, copy, t.id);
          link.status = '已复用本机副本';
          await book.save();
          interval = 0;
          return;
        }
        if (!valid() ||
            !['queued', 'auto'].contains(copy.job) ||
            link.policy(copy) == 'index') {
          return;
        }
        final r = await ask(
          blocks
              ? 'library_blocks'
              : copy.row['tree']
              ? 'library_tree'
              : 'library_file',
          root: copy.id,
          path: [if (copy.content.isNotEmpty) copy.digest, copy.body],
          query: copy.row['size'].toString(),
        );
        if (copy.job == 'skip' || !library.filesAllowed(id)) return;
        final transfer = Transfer(r['transfer']);
        if (!transfer.incoming ||
            transfer.status != 'complete' ||
            (blocks
                ? (!transfer.blockPull ||
                      transfer.done != transfer.size ||
                      transfer.digest != copy.digest)
                : transfer.peer != id || transfer.name != copy.body) ||
            (copy.content.isNotEmpty && transfer.digest != copy.digest) ||
            transfer.size != copy.row['size'] ||
            transfer.directory != copy.row['tree'] ||
            !_objectId.hasMatch(transfer.id)) {
          throw '文件校验未通过';
        }
        _retries.remove(id);
        _complete(link, copy, transfer.id);
        link.status = '已保存到收件箱';
        book.info.transfers([transfer]);
        await book.save();
        interval = 0;
      } catch (error) {
        if (error == '已取消') return;
        if (valid() &&
            ['queued', 'auto'].contains(copy.job) &&
            library.filesAllowed(id)) {
          _cooldown[id] = DateTime.now().add(const Duration(seconds: 12));
          for (final source in sources) {
            if (source.link != link) refresh(source.link.peer);
          }
          final n = (_retries[id] ?? 0) + 1;
          if (n <= 3 && error != '文件校验未通过' && error != '文件已移除或权限已撤销') {
            _retries[id] = n;
            interval = n * 2;
          } else {
            _retries.remove(id);
            copy.job = 'failed';
            await book.save();
          }
        }
        rethrow;
      } finally {
        if ((_claims[key] ?? 0) > 1) {
          _claims[key] = _claims[key]! - 1;
        } else {
          _claims.remove(key);
        }
      }
    } catch (e) {
      if (e == '请求超时' || e == '连接尚未就绪') interval = 1;
      if (valid()) link.status = e is String ? e : '同步失败，稍后重试';
    } finally {
      _active.remove(id);
      _abort.remove(id);
      _busy.remove(id);
      if (!service.closed) {
        _next[id] = DateTime.now().add(Duration(seconds: interval));
      }
    }
  }

  void _complete(LibraryLink link, LibraryCopy copy, String receipt) {
    for (final s in library.alternatives(link, copy)) {
      if (s.copy.job == 'skip' || s.link.policy(s.copy) == 'index') continue;
      s.copy.receipt = receipt;
      s.copy.job = '';
      _retries.remove(s.link.peer);
    }
  }
}
