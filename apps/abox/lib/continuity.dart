part of 'directories.dart';

// Share plain conversation pairs only. Task arguments, tool output and profile
// credentials never cross this boundary. The receiving device owns its IDs.
List<List<String>> conversationPairs(Topic topic) {
  final pairs = topic.history(limit: 20);
  return pairs.where((p) => !p.any(sensitiveText)).toList();
}

int commonPairs(List<List<String>> a, List<List<String>> b) {
  var i = 0;
  while (i < a.length &&
      i < b.length &&
      a[i][0] == b[i][0] &&
      a[i][1] == b[i][1]) {
    i++;
  }
  return i;
}

extension Continuity on FileTasks {
  Future<Entry> chatRpc(String id, Entry payload) async {
    final p = live(id);
    if (p == null ||
        !enabled(id) ||
        book.tools.access(ToolSpec.notes, id) == Access.deny) {
      throw '设备离线或接续权限关闭';
    }
    final data = jsonEncode(payload);
    if (utf8.encode(data).length > 128 * 1024) throw '对话过长，请缩短后再发送';
    final r = await service.request(p, {
      'action': 'task_rpc',
      'root': '',
      'path': <String>[],
      'query': data,
    });
    if (closed || live(id)?.session != p.session || !enabled(id)) {
      throw '连接或权限已改变';
    }
    return r;
  }

  Entry? latestJob(Topic t) {
    final id = t.messages.reversed
        .where((m) => m.result?['job'] != null)
        .firstOrNull
        ?.result?['job'];
    return jobs.where((j) => j['id'] == id).firstOrNull;
  }

  Future<void> handoff(
    Topic t,
    String peer,
    List<List<String>> pairs,
    Entry? job,
  ) async {
    final thread = t.sharedThread ??= _nonce();
    final key = job == null ? null : 'scope/${job["id"]}/watch/-/$peer';
    final prior = key != null && book.tools.permits(key);
    if (key != null && !prior) book.tools.remember(key, false);
    try {
      final r = await chatRpc(peer, {
        'op': 'handoff',
        'id': thread,
        'messages': pairs,
        if (job != null)
          'watch': {
            'id': job['id'],
            'label': TaskPlan.parse(job['plan']).label,
            'state': job['state'],
          },
      });
      if (r['done'] != true) throw '对端未确认';
      book.audit(ToolSpec.notes, peer, '发送接续对话 · ${pairs.length} 轮');
      await book.save();
    } catch (_) {
      if (key != null && !prior) book.tools.forgetScope(key);
      rethrow;
    }
  }

  Future<Entry> handleConversation(
    String peer,
    Entry q,
    bool Function() pending,
  ) async {
    final rev = book.tools.fileRevision(peer);
    bool valid() =>
        pending() &&
        book.tools.fileRevision(peer) == rev &&
        book.tools.access(ToolSpec.notes, peer) != Access.deny;
    if (!valid()) throw '已关闭接续';
    final String id = q['id'];
    if (q['op'] != 'handoff') {
      final key = 'scope/$id/watch/-/$peer';
      final j = jobs.where((j) => j['id'] == id).firstOrNull;
      bool shared() =>
          book.tools.permits(key) ||
          collaboration.allowed(peer) && q['link'] == book.replica.peers[peer];
      if (!shared() || j == null) throw '查看权限已失效，请重新接续';
      if (q['op'] == 'control') {
        final String command = q['command'];
        final verb = const {
          'pause': '暂停',
          'resume': '继续',
          'cancel': '取消',
          'undo': '撤销',
        }[command];
        if (verb == null) throw '操作无效';
        await host.review(
          peer,
          '请求$verb本机任务 · ${TaskPlan.parse(j["plan"]).label}\n共 ${j["rows"].length} 项 · ${DeviceNames.text(id)}。文件更改需要来源端授权。',
          () => valid() && shared(),
          once: true,
        );
        if (command == 'resume' &&
            !busy &&
            ['已暂停', '需复核', '等待重连'].contains(j['state'])) {
          unawaited(execute(j));
        } else if (command == 'undo' &&
            !busy &&
            j['state'] == '已完成' &&
            TaskPlan.parse(j['plan']).writes) {
          unawaited(
            undoJob(j).catchError((Object e) {
              j['error'] = taskProblem(e);
              changed();
            }),
          );
        } else if (command == 'pause' && active == id) {
          pause();
        } else if (command == 'cancel' &&
            active != id &&
            ['等待重连', '已暂停', '需复核'].contains(j['state'])) {
          await cancel(j);
        } else {
          throw '状态已改变，请先暂停运行中的任务';
        }
      }
      return {
        'state': j['state'],
        'index': j['index'],
        'total': j['actions'].length,
        'progress': j['progress'],
      };
    }
    final pairs = (q['messages'] as List)
        .map((v) => List<String>.from(v))
        .toList();
    final Entry? watch = q['watch'];
    if (book.active != null ||
        pairs.isEmpty && watch == null ||
        pairs.length > 20 ||
        pairs.any(
          (p) =>
              p.length != 2 ||
              p.any((v) => sensitiveText(v) || v.trim().isEmpty),
        ) ||
        watch != null &&
            (!_taskId.hasMatch(watch['id']) ||
                (watch['label'] as String).length > 120 ||
                (watch['state'] as String).length > 24)) {
      throw '接续内容无效或本机正忙';
    }
    final current = book.current;
    final route = current.route;
    final profile = current.profileId;
    await host.review(
      peer,
      '接续 ${pairs.length} 轮普通对话${watch == null ? "" : "和任务状态"}？\n打开后继续提问时，历史将提供给本机选择的模型（${book.selected?.label ?? "待选择"}）。不会执行对方的任务。',
      () =>
          valid() &&
          book.active == null &&
          current == book.current &&
          current.route == route &&
          current.profileId == profile,
      once: true,
    );
    Topic? dest;
    var start = 0;
    for (final t in book.topics.where((v) => v.sharedThread == id)) {
      final existing = conversationPairs(t);
      final n = commonPairs(existing, pairs);
      if (n == existing.length || n == pairs.length) {
        dest = t;
        start = n;
        break;
      }
    }
    if (dest == null) {
      dest = Topic(profileId: profile)
        ..sharedThread = id
        ..route = route == null ? null : Map.of(route);
      book.topics.insert(0, dest);
    }
    for (final p in pairs.skip(start)) {
      dest.append(
        Turn(p[0], '')
          ..answer = p[1]
          ..status = 'complete',
      );
    }
    if (watch != null &&
        !dest.messages.any(
          (v) =>
              v.result?['watch'] == watch['id'] && v.result?['owner'] == peer,
        )) {
      dest.append(
        Turn('接续任务 · ${watch["label"]}', '')
          ..status = 'complete'
          ..tool = 'complete'
          ..toolName = ToolSpec.tasks.id
          ..result = {
            'watch': watch['id'],
            'owner': peer,
            'state': watch['state'],
          },
      );
    }
    book.current = dest;
    book.audit(ToolSpec.notes, peer, '接续对话 · ${pairs.length} 轮');
    await book.save();
    if (book.warning != null) throw '接续未保存';
    return {'done': true};
  }
}
