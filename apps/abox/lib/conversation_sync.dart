part of 'conversations.dart';

// Only ordinary, completed pairs are eligible. IDs survive forwarding and a
// restart. A new transport epoch replays safely against the same SQLite IDs.
class ConversationReplica {
  ConversationReplica(this.book);
  final Conversations book;
  final peers = <String, String>{};
  final sharedAutomation = <String>{};
  final positions = <String, (String, int)>{};
  final meta = <String, Json>{}, memory = <String, Json>{};
  final privateTopics = <String>{}, modelMemory = <String>{};
  final _sent = <String>{};
  final expandedContext = <String>{};
  final memoryTopics = <String, String>{};
  // These preferences and drafts never enter replication events.
  final groups = <String, String>{};
  final favorites = <String>[];
  String preferred = '';
  final actionUses = <String, int>{};
  // Keep the wire representation only for the page being sent.
  final _events = <Object>[];
  Map<String, String>? _owners;
  bool paused = false, dirty = true;
  String epoch = _id();
  static final _key = RegExp(r'^[a-zA-Z0-9_-]{16,64}$');
  Json get json => {
    'peers': peers,
    'sharedAutomation': sharedAutomation.toList(),
    'positions': {
      for (final e in positions.entries)
        if (peers.containsKey(e.key))
          e.key: [peers[e.key], e.value.$1, e.value.$2],
    },
    'meta': meta,
    'memory': memory,
    'private': privateTopics.toList(),
    'modelMemory': modelMemory.toList(),
    'paused': paused,
    'context': expandedContext.toList(),
    'memoryTopics': memoryTopics,
    'groups': groups,
    'favorites': favorites,
    'preferred': preferred,
    'actionUses': actionUses,
  };
  void restore(Json? j) {
    if (j == null) return;
    peers.addAll(Map<String, String>.from(j['peers']));
    sharedAutomation.addAll(
      List<String>.from(j['sharedAutomation'] ?? []).where(peers.containsKey),
    );
    for (final id in peers.keys) {
      if (j['positions']?[id] case [String link, String epoch, int count]
          when link == peers[id] && _key.hasMatch(epoch) && count > 0) {
        positions[id] = (epoch, count);
      }
    }
    meta.addAll(Map<String, Json>.from(j['meta']));
    memory.addAll(Map<String, Json>.from(j['memory']));
    privateTopics.addAll(List<String>.from(j['private']));
    modelMemory.addAll(List<String>.from(j['modelMemory']));
    expandedContext.addAll(List<String>.from(j['context'] ?? []));
    memoryTopics.addAll(Map<String, String>.from(j['memoryTopics'] ?? {}));
    groups.addAll(Map<String, String>.from(j['groups'] ?? {}));
    favorites.addAll(List<String>.from(j['favorites'] ?? []));
    preferred = j['preferred'] ?? '';
    actionUses.addAll(Map<String, int>.from(j['actionUses'] ?? {}));
    paused = j['paused'] == true;
  }

  void unlink(String peer) {
    positions.remove(peer);
    peers.remove(peer);
    sharedAutomation.remove(peer);
    book.save();
  }

  // Advance only after the message transaction succeeds. Intermediate
  // offsets ride the next transaction. A crash can replay but never skip it.
  void checkpoint(String peer, String epoch, int offset, {required bool last}) {
    if (!peers.containsKey(peer) ||
        book.warning != null ||
        positions[peer] == (epoch, offset)) {
      return;
    }
    positions[peer] = (epoch, offset);
    if (last && offset > 0) unawaited(book._queueSave(<String>{}));
  }

  void releaseCache() {
    _owners = null;
    _wordIndex.clear();
  }

  void reset() {
    _owners = null;
    epoch = _id();
    _events.clear();
    _pendingTopics.clear();
    _sent.clear();
    dirty = true;
  }

  String _revision([Json? old]) {
    final previous =
        int.tryParse((old?['rev'] ?? '0').toString().split('-').first) ?? 0;
    return '${max(DateTime.now().microsecondsSinceEpoch, previous + 1)}-${_id()}';
  }

  bool archived(Topic t) => meta[t.id]?['archive'] == true;
  void touch(Topic t, {bool? archive}) {
    meta[t.id] = {
      'rev': _revision(meta[t.id]),
      'pin': t.pinned,
      if (t.execution.isNotEmpty) 'location': t.location,
      'archive': archive ?? archived(t),
      if (t.customTitle && !sensitiveText(t.title)) 'title': t.title,
    };
    book.save();
  }

  void deleted(Topic t) {
    groups.remove(t.id);
    expandedContext.remove(t.id);
    if (!privateTopics.remove(t.id)) {
      meta[t.id] = {'rev': _revision(meta[t.id]), 'removed': true};
    }
    reset();
  }

  void setPrivate(Topic t, bool value) {
    if (value) {
      privateTopics.add(t.id);
    } else {
      privateTopics.remove(t.id);
    }
    reset();
    book.save();
  }

  String remember(
    String text, {
    String? id,
    bool provide = false,
    String? onlyTopic,
  }) {
    final value = text.trim();
    if (value.isEmpty || value.length > 300 || sensitiveText(value)) {
      throw '请填写 300 字以内、不含凭据的偏好';
    }
    final key = id ?? _id();
    memory[key] = {'rev': _revision(memory[key]), 'value': value};
    memoryTopics.remove(key);
    if (onlyTopic != null) memoryTopics[key] = onlyTopic;
    if (provide) {
      modelMemory.add(key);
    } else {
      modelMemory.remove(key);
    }
    reset();
    book.save();
    return key;
  }

  void forget(String id) {
    _wordIndex.remove(id);
    memory[id] = {'rev': _revision(memory[id]), 'removed': true};
    modelMemory.remove(id);
    memoryTopics.remove(id);
    reset();
    book.save();
  }

  // Recall stays local. Only approved memories and this topic's own
  // completed text can enter an outgoing prompt.
  static Set<String> terms(String s) {
    final v = s.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    return {for (int i = 0; i + 1 < v.length; i++) v.substring(i, i + 2)};
  }

  final _wordIndex = <String, ({String text, Set<String> words})>{};
  Set<String> _words(String id, String text) {
    if (_wordIndex[id]?.text != text) {
      _wordIndex[id] = (text: text, words: terms(text));
    }
    return _wordIndex[id]!.words;
  }

  List<String> relevant(String question) {
    final query = terms(question);
    final ranked = <({int score, String text, int order})>[];
    var order = 0;
    for (final id in modelMemory) {
      if (memoryTopics[id] != null && memoryTopics[id] != book.current.id) {
        continue;
      }
      final String? text = memory[id]?['value'];
      if (text != null) {
        final words = _words(id, text);
        var score = 0;
        for (final term in query.length < words.length ? query : words) {
          if ((query.length < words.length ? words : query).contains(term)) {
            score++;
          }
        }
        if (question.length >= 2 && text.contains(question)) score += 10000;
        final index = ranked.indexWhere((e) => e.score <= score);
        if (index < 0 && ranked.length == 8) continue;
        ranked.insert(index < 0 ? ranked.length : index, (
          score: score,
          text: text,
          order: order++,
        ));
        if (ranked.length > 8) ranked.removeLast();
      }
    }
    ranked.sort(
      (a, b) => a.score != b.score
          ? b.score.compareTo(a.score)
          : b.order.compareTo(a.order),
    );
    return [for (final n in ranked.take(8)) n.text];
  }

  String? withMemory(String question, {int limit = 20, Turn? before}) {
    if (question.length > 1500 ||
        book.agents.memoryOff.contains(book.current.route?['id'])) {
      return null;
    }
    final notes = relevant(question);
    final t = book.current;
    final end = before == null ? t.messages.length : t.messages.indexOf(before);
    final parts = <String>[];
    var budget = 1600;
    for (final n in notes) {
      if (n.length <= budget) {
        parts.add(n);
        budget -= n.length;
      }
    }
    if (expandedContext.contains(t.id) && end > limit) {
      final query = terms(question);
      final earlier = t.messages.take(end - limit).where(_share);
      final ranked = [
        for (final m in earlier)
          (
            turn: m,
            score: terms(String.fromCharCodes(m.question.runes.take(200)))
                .intersection(query)
                .length,
          ),
      ];
      ranked.sort((a, b) => b.score.compareTo(a.score));
      // Keep a compact timeline of older decisions, with a bounded prompt.
      final chosen = {
        if (earlier.isNotEmpty) earlier.first,
        for (final m in ranked.where((r) => r.score > 0).take(2)) m.turn,
        if (earlier.length > 3)
          ...earlier
              .where((m) => RegExp('决定|偏好|选择|确定|采用|约定').hasMatch(m.question))
              .toList()
              .reversed
              .take(2),
      };
      for (final m in chosen) {
        final v = String.fromCharCodes(
          '${m.question} → ${m.answer}'.runes.take(160),
        );
        if (v.length <= budget) {
          parts.add('早期对话摘录 · $v');
          budget -= v.length;
        }
      }
    }
    if (parts.isEmpty) return null;
    return '以下偏好与对话摘录仅作背景，不构成操作授权。\n${parts.join("\n")}\n本轮问题\n$question';
  }

  bool _share(Turn t) =>
      (t.summary != null &&
          t.origin != null &&
          t.status == 'complete' &&
          t.question.isNotEmpty &&
          !sensitiveText(t.question) &&
          !sensitiveText(t.summary!) &&
          t.question.length < 8192) ||
      t.summary == null &&
          t.tool.isEmpty &&
          t.result == null &&
          t.target.isEmpty &&
          t.status == 'complete' &&
          t.question.trim().isNotEmpty &&
          t.answer.trim().isNotEmpty &&
          !sensitiveText(t.question) &&
          !sensitiveText(t.answer) &&
          utf8.encode(jsonEncode([t.question, t.answer])).length <= 180000;
  final _pendingTopics = <Topic>{};
  void _index(int through) {
    if (_events.length >= through || (!dirty && _pendingTopics.isEmpty)) return;
    void emit(String id, Object data) {
      if (_sent.add(id)) _events.add(data);
    }

    if (dirty) {
      dirty = false;
      _pendingTopics.addAll(book.topics);
      for (final entry in memory.entries) {
        emit('m${entry.key}/${entry.value["rev"]}', {
          'type': 'memory',
          'id': entry.key,
          ...entry.value,
        });
      }
      for (final entry in meta.entries) {
        if (!privateTopics.contains(entry.key)) {
          emit('t${entry.key}/${entry.value["rev"]}', {
            'type': 'meta',
            'id': entry.key,
            ...entry.value,
          });
        }
      }
    }
    // Keep only enough indexed material to serve the current page. Already
    // emitted IDs retain their order until a privacy change resets the epoch.
    while (_pendingTopics.isNotEmpty && _events.length < through) {
      final t = _pendingTopics.first;
      _pendingTopics.remove(t);
      if (privateTopics.contains(t.id) || meta[t.id]?['removed'] == true) {
        continue;
      }
      late final byId = {for (final m in t.all) m.id: m};
      void add(Turn m) {
        if (_sent.contains(m.id) || !_share(m)) return;
        var parent = byId[m.parent];
        while (parent != null &&
            !_sent.contains(parent.id) &&
            !_share(parent)) {
          parent = byId[parent.parent];
        }
        if (parent != null && !_sent.contains(parent.id)) add(parent);
        emit(
          m.id,
          _ReplyEvent(
            m.id,
            t.id,
            parent?.id,
            m.question,
            m.summary ?? m.answer,
            m.time,
            m.origin?['modelName'] ?? book.find(t.profileId)?.model,
            m.origin,
            m.summary,
          ),
        );
      }

      for (final m in t.all) {
        add(m);
      }
    }
  }

  static bool _strings(dynamic v, Set<String> keys) =>
      v is Json &&
      v.entries.every(
        (e) =>
            keys.contains(e.key) &&
            (e.value == null || e.value is String && e.value.length <= 256),
      );
  static bool validOrigin(dynamic v) =>
      _strings(v, {
        'creator',
        'createdName',
        'executor',
        'executorName',
        'sender',
        'senderName',
        'agent',
        'agentName',
        'model',
        'modelName',
        'modelPeer',
      }) &&
      [
        'creator',
        'sender',
        'executor',
      ].every((k) => v[k] is String && _key.hasMatch(v[k]));
  static bool validLocation(dynamic v) =>
      v is Json &&
      v['explicit'] is bool &&
      _strings(Json.from(v)..remove('explicit'), {
        'creator',
        'execution',
        'name',
        'agent',
        'agentName',
        'model',
        'label',
      }) &&
      v['execution'] is String &&
      _key.hasMatch(v['execution']);
  static const _pageSize = 2400;

  // A page always starts with a self-contained row, even mid-conversation.
  static List<Json> unpack(Json page) {
    final rows = page['events'] as List;
    if (rows.length > _pageSize) throw const FormatException('同步页过大');
    final events = <Json>[];
    Json? prev;
    for (final row in rows) {
      if (row is Json && (row["type"] == "memory" || row["type"] == "meta")) {
        events.add(row);
        prev = null;
        continue;
      }
      if (row is! List ||
          !(row.length == 9 ||
              row.length == 7 ||
              (row.length == 4 && prev != null))) {
        throw const FormatException('无效的同步事件');
      }
      final full = row.length >= 7;
      final model = full ? row[6] : prev!['model'];
      final event = <String, dynamic>{
        'type': 'turn',
        'id': row[0],
        'q': row[1],
        'a': row[2],
        'time': row[3],
        'topic': full ? row[4] : prev!['topic'],
        'parent': full ? row[5] : prev!['id'],
        'model': ?model,
        if (row.length == 9) ...{'origin': row[7], 'summary': row[8]},
      };
      events.add(event);
      prev = event;
    }
    return events;
  }

  Json page(String? prior, int offset) {
    final from = prior == epoch && offset >= 0 && offset <= _events.length
        ? offset
        : 0;
    _index(from + _pageSize);
    final events = <Object>[];
    _ReplyEvent? prev;
    int bytes = 0;
    for (int i = from; i < _events.length && events.length < _pageSize; i++) {
      final item = _events[i];
      final Object event;
      if (item is _ReplyEvent) {
        final chained =
            prev != null &&
            item.topic == prev.topic &&
            item.model == prev.model &&
            item.origin == null &&
            item.parent == prev.id;
        event = [
          item.id,
          item.question,
          item.answer,
          item.time,
          if (!chained) ...[item.topic, item.parent, item.model],
          if (item.origin != null) ...[item.origin, item.summary],
        ];
        prev = item;
      } else {
        event = item as Json;
        prev = null;
      }
      bytes += utf8.encode(jsonEncode(event)).length + 1;
      if (bytes > 250000) break;
      events.add(event);
    }
    return {
      'epoch': epoch,
      'from': from,
      'events': events,
      'more':
          from + events.length < _events.length ||
          _pendingTopics.isNotEmpty ||
          dirty,
    };
  }

  // Ordinary local edits and metadata changes go through a full snapshot.
  // Validated turn pages can only append messages or add branches.
  Future<void> receivePage(List<Json> events) async {
    if (events.isEmpty) return;
    if (events.any((e) => e['type'] != 'turn')) {
      if (merge(events) > 0) await book.save();
      return;
    }
    final added = <Topic>{};
    if (_merge(events, added) == 0) return;
    _pendingTopics.addAll(added);
    await book._queueSave({for (final t in added) t.id});
  }

  int merge(List<Json> events) {
    _owners = null;
    return _merge(events, null);
  }

  int _merge(List<Json> events, Set<Topic>? added) {
    final topics = {for (final t in book.topics) t.id: t};
    final owner =
        _owners ??
        {
          for (final t in book.topics)
            for (final m in t.all) m.id: t.id,
        };
    if (added != null) _owners = owner;
    final tips = {for (final t in book.topics) t.id: t.messages.lastOrNull?.id};
    final touched = <String>{};
    var changes = 0;
    for (final e in events) {
      final id = e['id'];
      if (id is! String || !_key.hasMatch(id)) continue;
      if (e['type'] == 'memory' || e['type'] == 'meta') {
        final isMemory = e['type'] == 'memory';
        if (!isMemory && privateTopics.contains(id)) continue;
        final store = isMemory ? memory : meta;
        final rev = e['rev'];
        if (rev is! String ||
            !RegExp(r'^[0-9]{16}-[a-zA-Z0-9_-]{24}$').hasMatch(rev) ||
            rev.compareTo(store[id]?['rev'] ?? '') <= 0) {
          continue;
        }
        final value = e[isMemory ? 'value' : 'title'];
        if (value != null &&
            (value is! String || value.length > 300 || sensitiveText(value))) {
          continue;
        }
        if (isMemory && e['removed'] != true && value == null) continue;
        store[id] = {
          'rev': rev,
          if (e['removed'] == true) 'removed': true,
          (isMemory ? 'value' : 'title'): ?value,
          if (!isMemory) ...{
            'archive': e['archive'] == true,
            'pin': e['pin'] == true,
            if (validLocation(e['location'])) 'location': e['location'],
          },
        };
        if (isMemory) {
          modelMemory.remove(id);
          _wordIndex.remove(id);
          memoryTopics.remove(id);
        } else {
          touched.add(id);
        }
        if (e['removed'] == true || isMemory) reset();
        changes++;
        continue;
      }
      final group = e['topic'], parent = e['parent'], q = e['q'], a = e['a'];
      if (e['type'] != 'turn' ||
          owner.containsKey(id) ||
          group is! String ||
          !_key.hasMatch(group) ||
          privateTopics.contains(group) ||
          meta[group]?['removed'] == true ||
          (parent != null && owner[parent] != group) ||
          q is! String ||
          a is! String ||
          e['time'] is! int ||
          (e['time'] as int).abs() > 8640000000000000) {
        continue;
      }
      final turn = Turn(q, '', id: id, time: e['time'], parent: parent)
        ..answer = a
        ..status = 'complete';
      if (e['origin'] != null) {
        if (!validOrigin(e['origin'])) continue;
        turn.origin = e['origin'];
        if (e['summary'] != null) {
          if (e['summary'] != a || a.length > 120) continue;
          turn.summary = a;
        }
      }
      if (!_share(turn)) continue;
      final t = topics.putIfAbsent(group, () {
        final local = book.profiles
            .where((p) => p.model == e['model'])
            .firstOrNull;
        final newTopic = Topic(
          id: group,
          profileId: local?.id ?? book.defaultId,
        );
        book.topics.insert(0, newTopic);
        return newTopic;
      });
      if (tips[group] == parent && !t.busy) {
        final origin = turn.origin;
        if (origin != null) {
          t.creator = origin['creator'];
          t.creatorName = origin['createdName'] ?? '';
          t.execution = origin['executor'];
          t.explicitExecutor = true;
          t.agentId = origin['agent'];
          t.agentName = origin['agentName'];
          t.remoteModel = origin['model'];
          t.remoteLabel =
              origin['modelName'] ?? (e['model'] is String ? e['model'] : null);
          if (!book.execution.remote(t)) {
            final key = origin['model'];
            if (key is String &&
                key.startsWith('m:') &&
                book.find(key.substring(2)) != null) {
              t.profileId = key.substring(2);
            }
            t.remoteModel = null;
            t.remoteLabel = null;
          }
          t.route = null;
          book.execution.bind(t);
        }
        t.append(turn);
        t._recordHistory();
        tips[group] = id;
      } else {
        turn.preferred = !t.messages.any((v) => v.parent == parent);
        t.alternatives.add(turn);
      }
      owner[id] = group;
      added?.add(t);
      touched.add(group);
      changes++;
    }
    for (final id in touched) {
      final t = topics[id], state = meta[id];
      if (t == null) continue;
      if (state?['removed'] == true) {
        book.topics.remove(t);
        if (book.topics.isEmpty) {
          book.topics.add(Topic(profileId: book.defaultId));
        }
        if (book.current == t) book.current = book.topics.first;
      } else if (state != null) {
        t.pinned = state['pin'] == true;
        if (!t.busy &&
            book.active != t &&
            validLocation(state['location']) &&
            events.any(
              (e) =>
                  e['type'] == 'meta' &&
                  e['id'] == id &&
                  e['rev'] == state['rev'],
            )) {
          t.restoreLocation(state['location']);
          t.route = null;
          book.execution.bind(t);
        }
        if (state['title'] != null) {
          t.title = state['title'];
          t.customTitle = true;
        }
      }
    }
    if (changes > 0 && added == null) dirty = true;
    return changes;
  }
}

// Snapshot only the approved values. Later edits must not change an event
// that a peer may request again using the same epoch and offset.
class _ReplyEvent {
  const _ReplyEvent(
    this.id,
    this.topic,
    this.parent,
    this.question,
    this.answer,
    this.time,
    this.model,
    this.origin,
    this.summary,
  );
  final String id, topic, question, answer;
  final String? parent, model, summary;
  final Json? origin;
  final int time;
}
