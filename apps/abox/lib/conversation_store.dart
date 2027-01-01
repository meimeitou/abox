part of 'conversations.dart';

typedef _Rows = Map<String, Map<String, Json>>;

// One credential per provider. Do not duplicate it in model or history JSON.
const _schema = <String, String>{
  'agent_config': 'data TEXT NOT NULL',
  'information': "body TEXT NOT NULL,kind TEXT NOT NULL,peer TEXT NOT NULL,time INTEGER NOT NULL,star INTEGER NOT NULL,clip INTEGER NOT NULL,outgoing INTEGER NOT NULL,transfer TEXT,category TEXT NOT NULL DEFAULT ''",
  'library_meta':
      'version TEXT NOT NULL,pinned INTEGER NOT NULL,removed INTEGER NOT NULL',
  'library_peers': 'settings TEXT NOT NULL',
  'library_cache': 'peer TEXT NOT NULL,entry TEXT NOT NULL',
  'seen_files': 'seen INTEGER NOT NULL',
  'info_settings': 'history INTEGER NOT NULL',
  'providers': 'name TEXT NOT NULL,url TEXT NOT NULL,protocol TEXT NOT NULL,api_key TEXT',
  'models': "override_api TEXT,window_size INTEGER NOT NULL,provider TEXT NOT NULL REFERENCES providers(id),label TEXT NOT NULL,model TEXT NOT NULL,rank INTEGER NOT NULL",
  'conversations': 'title TEXT NOT NULL,profile TEXT NOT NULL,target TEXT NOT NULL,pinned INTEGER,custom INTEGER,rank INTEGER NOT NULL',
  'messages': 'conversation TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,parent TEXT,position INTEGER,preferred INTEGER,question TEXT NOT NULL,answer TEXT NOT NULL,target TEXT NOT NULL,status TEXT NOT NULL,time INTEGER,chunks INTEGER,error TEXT,first_ms INTEGER,elapsed_ms INTEGER,tokens INTEGER, output_tokens INTEGER,provenance TEXT,summary TEXT',
  'tool_calls': 'message TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,name TEXT NOT NULL,status TEXT NOT NULL,result TEXT',
  'approvals': 'name TEXT NOT NULL,peer TEXT NOT NULL,outcome TEXT NOT NULL,time INTEGER NOT NULL',
  'permissions': 'policy TEXT NOT NULL',
  'app_state': 'default_model TEXT,active_topic TEXT',
};

// One compact baseline per persisted message. Retaining SQLite row views
// also retains their backing result sets after a conversation is removed.
class _StoredMessage {
  _StoredMessage(Json row, {String? lastTopic, String? lastId})
    : conversation = lastTopic != null && row['conversation'] == lastTopic
          ? lastTopic
          : row['conversation'],
      parent = row['parent'] == lastId ? lastId : row['parent'],
      preferred = row['preferred'],
      position = row['position'],
      time = row['time'],
      question = row['question'],
      answer = row['answer'],
      target = row['target'] == '' ? '' : row['target'],
      status = row['status'] == 'complete' ? 'complete' : row['status'],
      chunks = row['chunks'],
      error = row['error'],
      firstMs = row['first_ms'],
      elapsedMs = row['elapsed_ms'],
      tokens = row['tokens'],
      provenance = row['provenance'],
      summary = row['summary'],
      outputTokens = row['output_tokens'];
  final String conversation, question, answer, target, status;
  final String? parent, error, provenance, summary;
  final int? preferred,
      position,
      time,
      chunks,
      firstMs,
      elapsedMs,
      tokens,
      outputTokens;

  Turn restore(String id, Json? call) => Turn.read({
    'id': id,
    'parent': parent,
    'origin': provenance == null ? null : jsonDecode(provenance!),
    'summary': summary,
    'preferred': preferred == 1,
    'time': time,
    'question': question,
    'text': answer,
    'target': target,
    'status': status,
    'chunks': chunks,
    'error': error,
    'first_ms': firstMs,
    'elapsed_ms': elapsedMs,
    'tokens': tokens,
    'output_tokens': outputTokens,
    'tool_name': call?['name'],
    'tool': call?['status'] ?? '',
    'result': call?['result'] == null ? null : jsonDecode(call!['result']),
  });
}

// Messages dominate large histories. Keep one committed row per ID and
// stage only changed rows. Other (small) tables remain full snapshots.
typedef _Snapshot = ({_Rows tables, List<String> removed});

Future<_Snapshot> _rows(
  Conversations book,
  _Rows previous,
  Map<String, _StoredMessage> existing, {
  Set<String>? appended,
}) async {
  // A narrow save only appends plain turns or advances a replica cursor.
  // A coalesced full save wins. Share committed maps read-only, never mutate
  // them before the transaction succeeds.
  final narrow = appended != null && previous.isNotEmpty;
  const changed = {'messages', 'conversations', 'app_state', 'agent_config'};
  final tables = <String, Map<String, Json>>{
    for (final table in _schema.keys)
      table: narrow && !changed.contains(table) ? previous[table]! : {},
  };
  void add(String table, String id, Json fields) {
    tables[table]![id] = {'id': id, ...fields};
  }

  if (!narrow) {
    for (final item in book.info.items) {
      add('information', item.id, item.row);
      if (item.version.isNotEmpty || item.pinned || item.removed) {
        add('library_meta', item.id, {
          'version': item.version,
          'pinned': item.pinned ? 1 : 0,
          'removed': item.removed ? 1 : 0,
        });
      }
    }
    for (final link in book.info.library.links.values) {
      add('library_peers', link.peer, {'settings': jsonEncode(link.settings)});
      for (final copy in link.entries.values) {
        add('library_cache', '${link.peer}/${copy.id}', {
          'peer': link.peer,
          'entry': copy.encoded,
        });
      }
    }
    for (final id in book.info.seen) {
      add('seen_files', id, {'seen': 1});
    }
  }
  add('agent_config', 'main', {
    'data': jsonEncode({
      ...book.agents.data,
      'replica': book.replica.json,
      'execution': book.execution.encode(),
      'routing': {
        for (final t in book.topics)
          if (t.messages.isNotEmpty && (t.automatic || t.sharedModel != null))
            t.id: {'automatic': t.automatic, 'shared': t.sharedModel},
      },
      'locations': {
        for (final t in book.topics)
          if (t.messages.isNotEmpty) t.id: t.location,
      },
      'sharedThreads': {
        for (final t in book.topics)
          if (t.sharedThread != null) t.id: t.sharedThread,
      },
      'chatOnly': [
        for (final t in book.topics)
          if (!t.autoTools) t.id,
      ],
      'topics': {
        for (final t in book.topics)
          if (t.route != null && t.messages.isNotEmpty) t.id: t.route,
      },
    }),
  });
  if (!narrow) {
    add('info_settings', 'main', {'history': book.info.history ? 1 : 0});
    for (final p in <ModelService>[
      ...book.emptyServices.values,
      ...book.profiles,
    ]) {
      add('providers', p.providerId, {
        'name': p.service,
        'url': p.url,
        'protocol': p.providerApi.name,
        'api_key': book._keys[p.providerId],
      });
    }
    for (final (rank, p) in book.profiles.indexed) {
      add('models', p.id, {
        'provider': p.providerId,
        'override_api': p.overrideApi?.name,
        'window_size': p.window,
        'label': p.label,
        'model': p.model,
        'rank': rank,
      });
    }
  }
  final threads = <(String, int, List<Turn>)>[];
  for (final (rank, t) in book.topics.indexed) {
    if (t.messages.isEmpty) continue;
    add('conversations', t.id, {
      'title': t.title,
      'profile': t.profileId,
      'target': t.target,
      'pinned': t.pinned ? 1 : 0,
      'custom': t.customTitle ? 1 : 0,
      'rank': rank,
    });
    if (appended == null || appended.contains(t.id)) {
      threads.add((t.id, t.messages.length, t.all.toList(growable: false)));
    }
  }
  if (!narrow) {
    for (final r in book.tools.records) {
      add('approvals', r.id, {
        'name': r.tool,
        'peer': r.peer,
        'outcome': r.outcome,
        'time': r.time,
      });
    }
    for (final key in book.tools.taskPolicies) {
      add('permissions', key, {'policy': 'scoped'});
    }
    for (final peer in book.tools.askPeers) {
      add('permissions', 'device/$peer', {'policy': 'ask'});
    }
    for (final key in book.tools.blocked) {
      add('permissions', key, {'policy': 'deny'});
    }
    for (final r in book.tools.receipts.entries) {
      add('permissions', '${ToolSpec.receive.id}/${r.key}', {
        'policy': r.value.name,
      });
    }
  }
  add('app_state', 'main', {
    'active_topic': book.current.id,
    'default_model': book.defaultId,
  });
  // Freeze membership, ordering and foreign keys before yielding to input.
  final budget = _FrameBudget();
  var retained = 0;
  for (final (id, visible, turns) in threads) {
    for (int i = 0; i < turns.length; i++) {
      final m = turns[i];
      if (budget.expired) await budget.pause();
      final old = existing[m.id];
      if (old != null) retained++;
      if (old == null ||
          old.conversation != id ||
          old.parent != m.parent ||
          old.preferred != (m.preferred ? 1 : 0) ||
          old.position != (i < visible ? i : null) ||
          old.time != m.time ||
          old.question != m.question ||
          old.answer != m.answer ||
          old.target != m.target ||
          old.summary != m.summary ||
          old.status != m.status ||
          old.chunks != m.chunks ||
          old.error != m.error ||
          old.firstMs != m.firstMs ||
          old.elapsedMs != m.elapsedMs ||
          old.tokens != m.tokens ||
          old.outputTokens != m.outputTokens) {
        add('messages', m.id, {
          'conversation': id,
          'parent': m.parent,
          'preferred': m.preferred ? 1 : 0,
          'position': i < visible ? i : null,
          'time': m.time,
          'question': m.question,
          'answer': m.answer,
          'target': m.target,
          'status': m.status,
          'provenance': m.origin == null ? null : jsonEncode(m.origin),
          'summary': m.summary,
          'chunks': m.chunks,
          'error': m.error,
          'first_ms': m.firstMs,
          'elapsed_ms': m.elapsedMs,
          'tokens': m.tokens,
          'output_tokens': m.outputTokens,
        });
      }
      if (!narrow && m.tool.isNotEmpty) {
        add('tool_calls', m.id, {
          'message': m.id,
          'name': m.toolName,
          'status': m.tool,
          'result': m.result == null ? null : jsonEncode(m.result),
        });
      }
    }
  }
  final removed = <String>[];
  // With unique message IDs, every old row accounted for means no deletions.
  if (appended == null && retained < existing.length) {
    final live = <String>{};
    for (final (_, _, turns) in threads) {
      for (final m in turns) {
        if (budget.expired) await budget.pause();
        live.add(m.id);
      }
    }
    for (final id in existing.keys) {
      if (budget.expired) await budget.pause();
      if (!live.contains(id)) removed.add(id);
    }
  }
  return (tables: tables, removed: removed);
}

// Yield between chunks, never split the SQLite transaction.
class _FrameBudget {
  final _watch = Stopwatch()..start();
  int _count = 0;
  bool get expired => (++_count & 255) == 0 && _watch.elapsedMilliseconds >= 6;

  Future<void> pause() async {
    await Future<void>.delayed(Duration.zero);
    _watch.reset();
  }
}

class _ConversationStore {
  static const schemaVersion = 9;
  _ConversationStore(this.db);
  final Database db;
  _Rows previous = {};
  final stored = <String, _StoredMessage>{};

  static Future<_ConversationStore> open(
    File file,
    DatabaseFactory driver,
  ) async {
    await file.parent.create(recursive: true);
    final db = await driver.openDatabase(
      file.path,
      options: OpenDatabaseOptions(
        singleInstance: false,
        version: schemaVersion,
        onConfigure: (db) async {
          final version = await db.getVersion();
          if (version != 0 && version != 8 && version != schemaVersion) {
            throw const FormatException('不支持此数据库版本');
          }
          await db.execute('PRAGMA foreign_keys=ON');
        },
        onUpgrade: (db, old, _) async {
          await db.execute('ALTER TABLE messages ADD COLUMN provenance TEXT');
          await db.execute('ALTER TABLE messages ADD COLUMN summary TEXT');
        },
        onCreate: (db, _) async {
          for (final entry in _schema.entries) {
            await db.execute(
              'CREATE TABLE ${entry.key} (id TEXT PRIMARY KEY,${entry.value})',
            );
          }
          await db.execute(
            'CREATE INDEX by_topic ON messages(conversation,position)',
          );
          await db.execute('CREATE INDEX by_peer ON approvals(peer,time)');
        },
      ),
    );
    return _ConversationStore(db);
  }

  Future<void> close() => db.close();

  Future<void> restore(Conversations book) async {
    final state = await db.query(
      'app_state',
      where: 'id=?',
      whereArgs: ['main'],
    );
    if (state.isEmpty) {
      await commit(book);
      return;
    }
    final _Rows rows = {};
    await db.transaction((tx) async {
      for (final table in _schema.keys) {
        if (table == 'messages') {
          // Bound platform channel responses and temporary allocations while
          // reading one consistent snapshot, including old negative rowids.
          const limit = 2048;
          int? cursor;
          // Adjacent rows usually form a chain. Reuse equal strings without
          // building a second index or assuming branches are in order.
          String? lastId, lastTopic;
          while (true) {
            final page = await tx.query(
              table,
              columns: ['rowid AS cursor', '*'],
              where: cursor == null ? null : 'rowid > ?',
              whereArgs: cursor == null ? null : [cursor],
              orderBy: 'rowid',
              limit: limit,
            );
            for (final row in page) {
              final message = _StoredMessage(
                row,
                lastId: lastId,
                lastTopic: lastTopic,
              );
              lastTopic = message.conversation;
              lastId = row['id'] as String;
              stored[lastId] = message;
            }
            if (page.length < limit) break;
            cursor = page.last['cursor'] as int;
          }
          continue;
        }
        final entries = await tx.query(table);
        rows[table] = {for (final row in entries) row['id'] as String: row};
      }
    });
    previous = rows;
    List<Json> sorted(String name, String key) {
      return rows[name]!.values.toList()
        ..sort((a, b) => (a[key] as int).compareTo(b[key] as int));
    }

    book.info.items.addAll(
      sorted('information', 'time').reversed.map(SharedItem.read),
    );
    for (final item in book.info.items) {
      book.info.registerReceipt(item);
      final meta = rows['library_meta']![item.id];
      if (meta != null) {
        item.version = meta['version'];
        item.pinned = meta['pinned'] == 1;
        item.removed = meta['removed'] == 1;
      }
    }
    final library = book.info.library;
    for (final row in rows['library_peers']!.values) {
      if (ToolRegistry.deviceKey(row['id'])) {
        final link = LibraryLink.read(row['id'], jsonDecode(row['settings']));
        if (link.listFiles) library.links[link.peer] = link;
      }
    }
    for (final row in rows['library_cache']!.values) {
      final link = library.links[row['peer']];
      if (link == null) continue;
      final copy = LibraryCopy.read(jsonDecode(row['entry']));
      link.entries[copy.id] = copy;
    }
    book.info.seen.addAll(rows['seen_files']!.keys);
    book.info.history = rows['info_settings']!['main']?['history'] == 1;
    final models = <Profile>[];
    for (final row in sorted('models', 'rank')) {
      final service = rows['providers']![row['provider']]!;
      models.add(
        Profile.read({
          ...row,
          'url': service['url'],
          'service': service['name'],
          'provider_api': service['protocol'],
        }),
      );
    }
    final used = models.map((p) => p.providerId).toSet();
    for (final entry in rows['providers']!.entries) {
      final id = entry.key;
      final row = entry.value;
      final service = ModelService(
        row['name'],
        row['url'],
        ModelApi.values.byName(row['protocol']),
        id: id,
      );
      if (!Profile.validUrl(service.url)) throw const FormatException();
      if (!used.contains(id)) book.emptyServices[id] = service;
      final String? key = row['api_key'];
      if (key != null) {
        if (service.local || !Conversations._validKey.hasMatch(key)) {
          throw const FormatException();
        }
        book._keys[id] = key;
      }
    }
    final topics = {
      for (final t in sorted('conversations', 'rank'))
        t['id'] as String:
            Topic(
                id: t['id'],
                title: t['title'],
                profileId: t['profile'],
                target: t['target'],
              )
              ..pinned = t['pinned'] == 1
              ..customTitle = t['custom'] == 1,
    };
    final config = rows['agent_config']!['main'];
    if (config != null) {
      final Json row = jsonDecode(config['data']);
      book.agents.restore(row);
      book.replica.restore(row['replica']);
      book.execution.restore(row['execution']);
      for (final t in topics.values) {
        t.route = row['topics']?[t.id];
        t.restoreLocation(row['locations']?[t.id]);
        t.automatic = row['routing']?[t.id]?['automatic'] == true;
        if (!book.execution.remote(t)) {
          t.sharedModel = row['routing']?[t.id]?['shared'];
        }
        t.sharedThread = row['sharedThreads']?[t.id];
        t.autoTools = row['chatOnly']?.contains(t.id) != true;
      }
    }
    final messages = stored.entries.toList()
      ..sort(
        (a, b) => (a.value.position ?? -1).compareTo(b.value.position ?? -1),
      );
    final budget = _FrameBudget();
    for (final entry in messages) {
      if (budget.expired) await budget.pause();
      final m = entry.value;
      final t = topics[m.conversation]!;
      final turn = m.restore(entry.key, rows['tool_calls']![entry.key]);
      (m.position == null ? t.alternatives : t.messages).add(turn);
      if (m.position != null) t._recordHistory();
    }
    book.defaultId = state.single['default_model'] as String;
    book.profiles.addAll(models);
    if (topics.isNotEmpty) {
      book.topics
        ..clear()
        ..addAll(topics.values);
      book.current = topics[state.single['active_topic']] ?? book.topics.first;
    } else {
      book.current.profileId = book.defaultId;
    }
    for (final r in rows['permissions']!.entries) {
      final key = r.key;
      if (r.value['policy'] == 'scoped' && ToolRegistry.validScope(key)) {
        book.tools.taskPolicies.add(key);
        continue;
      }
      final peer = key.split('/').last;
      if (key == 'device/$peer' && ToolRegistry.deviceKey(peer)) {
        book.tools.askPeers.add(peer);
        continue;
      }
      final mode = Access.values
          .where((v) => v.persistent && v.name == r.value['policy'])
          .firstOrNull;
      if (mode != null &&
          key == '${ToolSpec.receive.id}/$peer' &&
          ToolRegistry.deviceKey(peer)) {
        book.tools.receipts[peer] = mode;
      } else {
        book.tools.blocked.add(key);
      }
    }
    book.info.library.enforce();
    for (final r in sorted('approvals', 'time').reversed) {
      book.tools.records.add(
        ApprovalRecord(r['id'], r['name'], r['peer'], r['outcome'], r['time']),
      );
    }
    // A previously active stream is interrupted, never silently replayed.
    if (rows['library_peers']!.length != book.info.library.links.length ||
        rows['library_cache']!.length !=
            book.info.library.links.values.fold<int>(
              0,
              (n, l) => n + l.entries.length,
            ) ||
        messages.any(
          (m) => const {
            'starting',
            'approval',
            'streaming',
            'thinking',
          }.contains(m.value.status),
        )) {
      await commit(book);
    }
  }

  Future<void> commit(Conversations book, {Set<String>? appended}) async {
    final snapshot = await _rows(book, previous, stored, appended: appended);
    final rows = snapshot.tables;
    final budget = _FrameBudget();
    final batch = db.batch();
    for (final name in _schema.keys) {
      if (identical(previous[name], rows[name])) continue;
      final old = previous[name] ?? {};
      // Use multi-row inserts inside the same transaction. Keep even older
      // SQLite builds below 999 bind parameters per statement.
      final inserts = <Object?>[];
      final columns = rows[name]!.values.firstOrNull?.keys;
      void flush() {
        if (inserts.isEmpty) return;
        final group = '(${List.filled(columns!.length, '?').join(',')})';
        final values = List.filled(inserts.length ~/ columns.length, group);
        batch.rawInsert(
          'INSERT INTO messages (${columns.join(',')}) VALUES ${values.join(',')}',
          inserts.toList(),
        );
        inserts.clear();
      }

      for (final entry in rows[name]!.entries) {
        if (budget.expired) await budget.pause();
        if (!(name == 'messages' ? stored : old).containsKey(entry.key)) {
          if (name == 'messages') {
            if (inserts.length + columns!.length > 999) flush();
            for (final key in columns) {
              inserts.add(entry.value[key]);
            }
          } else {
            batch.insert(name, entry.value);
          }
        } else if (name == "messages" ||
            !mapEquals(old[entry.key], entry.value)) {
          batch.update(
            name,
            entry.value,
            where: 'id=?',
            whereArgs: [entry.key],
          );
        }
      }
      flush();
    }
    for (final name in _schema.keys.toList().reversed) {
      if (identical(previous[name], rows[name])) continue;
      if (name == 'messages') {
        for (final key in snapshot.removed) {
          if (budget.expired) await budget.pause();
          batch.delete(name, where: 'id=?', whereArgs: [key]);
        }
        continue;
      }
      for (final key in (previous[name] ?? {}).keys) {
        if (budget.expired) await budget.pause();
        if (!rows[name]!.containsKey(key)) {
          batch.delete(name, where: 'id=?', whereArgs: [key]);
        }
      }
    }
    await batch.commit(noResult: true);
    // Only advance the baseline once SQLite has accepted the entire batch.
    for (final id in snapshot.removed) {
      stored.remove(id);
    }
    for (final e in rows.remove('messages')!.entries) {
      if (budget.expired) await budget.pause();
      stored[e.key] = _StoredMessage(e.value);
    }
    previous = rows;
  }
}
