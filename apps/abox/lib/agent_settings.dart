part of 'conversations.dart';

// Agents retain revisions for manual conflict resolution. Model settings keep
// a single snapshot and its vector clock, including tombstones for deletions.
class AgentSettings {
  AgentSettings(this.book);
  final Conversations book;
  String defaultAgent = '';
  final memoryOff = <String>{};
  String site = _id();
  final peers = <String>{};
  // Explicitly disabling this feature wins over the paired-device default.
  final syncOff = <String>{};
  final records = <String, List<Json>>{};
  final conflicts = <String, List<Json>>{};
  late final mesh = AgentMesh(book, this);
  Json get data => {
    'defaultAgent': defaultAgent,
    'memoryOff': memoryOff.toList(),
    'site': site,
    'peers': peers.toList(),
    'syncOff': syncOff.toList(),
    'records': records,
    'conflicts': conflicts,
  };
  void restore(Json row) {
    defaultAgent = row['defaultAgent'] ?? '';
    memoryOff.addAll(List<String>.from(row['memoryOff'] ?? []));
    site = row['site'];
    syncOff.addAll(List<String>.from(row['syncOff'] ?? []));
    peers.addAll(
      List<String>.from(row['peers']).where((id) => !syncOff.contains(id)),
    );
    for (final target in {'records': records, 'conflicts': conflicts}.entries) {
      for (final e in (row[target.key] as Json).entries) {
        target.value[e.key] = List<Json>.from(e.value);
      }
    }
  }

  static final ident = RegExp(r'^[a-zA-Z0-9_-]{1,96}$');
  static Json cleanModel(Profile p) => p.toJson()
    ..remove('provider_api')
    ..remove('service');
  static String label(Json? body) => body?['label'] ?? '已删除';
  Iterable<String> get agents =>
      records.keys.where((id) => id.startsWith('a:') && body(id) != null);
  Json? body(String id) => records[id]?.first['body'];
  String version(String id) => records[id]?.first['rev'] ?? '';
  static Json portable(String input) {
    if (input.length > 18000) throw const FormatException();
    final row = jsonDecode(input);
    if (row is! Json ||
        row['format'] != 'abox-agent-v1' ||
        row['agent'] is! Json) {
      throw const FormatException();
    }
    final Json agent = row['agent'];
    validate('a:import', {
      'body': agent,
      'rev': 'import',
      'clock': {'import': 1},
      'time': 0,
    });
    return {...agent, 'tools': false};
  }

  String exportAgent(String id) =>
      const JsonEncoder.withIndent('  ')
          .convert({'format': 'abox-agent-v1', 'agent': body(id)});
  // The revision covers both metadata and key rotations. The actual key is
  // attached only to a provider fetch for a peer with configuration sync on.
  void captureProvider(ModelService p, {required bool rotated}) {
    if (p.local && p.url != Profile.ompUrl) return;
    final id = 'p:${p.providerId}';
    final next = {
      'label': p.service,
      'url': p.url,
      'protocol': p.providerApi.name,
    };
    if (rotated || !mapEquals(body(id), next)) edit(id, next);
  }

  Json get index => {
    for (final e in records.entries) e.key: e.value.first['rev'],
  };
  void capture() {
    for (final p in book.profiles) {
      final id = 'm:${p.id}';
      if (!ident.hasMatch(p.id) || !ident.hasMatch(p.providerId)) continue;
      final old = body(id);
      final next = cleanModel(p);
      if (!mapEquals(old, next)) {
        if (p.local && p.url != Profile.ompUrl) continue;
        edit(id, next);
      }
    }
  }

  void defaultModel(Profile p) {
    if (body('m:${p.id}') != null) {
      edit('d:default', {'label': p.label, 'model': p.id});
    }
  }

  String putAgent(
    String name,
    String system,
    String model, {
    String? id,
    bool tools = false,
    String description = '',
    String executor = '',
  }) {
    final key = id ?? 'a:${_id()}';
    edit(key, {
      'label': name.trim(),
      'system': system.trim(),
      'model': model,
      'tools': tools,
      'description': description.trim(),
      if (executor.isNotEmpty) 'executor': executor,
    });
    return key;
  }

  void edit(String id, Json? body) {
    final clock = <String, int>{};
    for (final r in [
      if (records.containsKey(id)) records[id]!.first,
      ...?conflicts[id],
    ]) {
      for (final e in Map<String, int>.from(r['clock']).entries) {
        clock[e.key] = max(clock[e.key] ?? 0, e.value);
      }
    }
    clock[site] = (clock[site] ?? 0) + 1;
    final r = <String, dynamic>{
      'rev': _id(),
      'time': DateTime.now().millisecondsSinceEpoch,
      'body': body,
      'clock': clock,
    };
    validate(id, r);
    final alternatives = conflicts.remove(id);
    if (id.startsWith('a:') && alternatives != null) {
      for (final item in alternatives) {
        _keep(id, item);
      }
    }
    _keep(id, r);
  }

  void _keep(String id, Json r) {
    if (id.startsWith('a:')) {
      final chain = records.putIfAbsent(id, () => []);
      chain.insert(0, r);
      if (chain.length > 15) chain.removeLast();
    } else {
      records[id] = [r];
    }
    if (id.startsWith('p:')) {
      for (final model in book.profiles.where(
        (m) => m.providerId == id.substring(2),
      )) {
        mesh.invalidate('m:${model.id}');
      }
    } else {
      mesh.invalidate(id);
    }
  }

  static void validate(String id, Json r) {
    void require(bool ok) {
      if (!ok) throw const FormatException('配置无效');
    }

    bool text(dynamic v, int n) =>
        v is String && !v.contains('\x00') && utf8.encode(v).length <= n;
    require(
      (id == 'd:default' ||
              id.startsWith('a:') ||
              id.startsWith('p:') ||
              id.startsWith('m:')) &&
          ident.hasMatch(id.substring(2)),
    );
    require(
      ident.hasMatch(r['rev']) &&
          r['time'] is int &&
          r['time'] >= 0 &&
          r['time'] < 8640000000000000 &&
          r.length == 4 &&
          r.containsKey('body'),
    );
    final clock = Map<String, int>.from(r['clock']);
    require(
      clock.isNotEmpty &&
          clock.length <= 64 &&
          clock.entries.every(
            (e) =>
                ident.hasMatch(e.key) &&
                e.value > 0 &&
                e.value < 9007199254740991,
          ),
    );
    final Json? b = r['body'];
    if (b == null) return;
    require(text(b['label'], 512) && b['label'].trim().isNotEmpty);
    if (id.startsWith('p:')) {
      require(
        b.length == 3 &&
            Profile.validUrl(b['url']) &&
            (Uri.parse(b['url']).scheme == 'https' ||
                b['url'] == Profile.ompUrl) &&
            ModelApi.values.any((v) => v.name == b['protocol']),
      );
      return;
    }
    if (id == 'd:default') {
      require(b.length == 2 && ident.hasMatch(b['model']));
      return;
    }
    if (id.startsWith('a:')) {
      require(
        (b.length == 5 && !b.containsKey('executor') ||
                b.length == 6 &&
                    b['executor'] is String &&
                    RegExp(r'^[a-f0-9]{64}$').hasMatch(b['executor'])) &&
            ident.hasMatch(b['model']) &&
            text(b['system'], 8192) &&
            text(b['description'], 1024) &&
            b['tools'] is bool,
      );
    } else {
      require(
        b['id'] == id.substring(2) &&
            ident.hasMatch(b['provider']) &&
            b['model'] is String &&
            RegExp(r'^[!-~]{1,160}$').hasMatch(b['model']),
      );
      final p = Profile.read({
        ...b,
        'provider_api': ModelApi.chat.name,
        'service': '',
      });
      require(
        mapEquals(cleanModel(p), b) && (!p.local || p.url == Profile.ompUrl),
      );
    }
  }

  static bool covers(Json a, Json b) {
    final Json c = Json.from(a['clock']);
    return Json.from(b['clock']).entries
        .every((e) => (c[e.key] ?? 0) >= e.value);
  }

  bool merge(String id, Json incoming, {String? apiKey}) {
    validate(id, incoming);
    final current = records[id]?.first;
    if (current != null) {
      if (covers(current, incoming)) return false;
      if (!id.startsWith('a:') && !covers(incoming, current)) {
        // Concurrent model changes converge without an archive or a prompt.
        // Deletion takes precedence. Re-adding a model uses a fresh ID.
        final clock = Map<String, int>.from(current['clock']);
        for (final e in Map<String, int>.from(incoming['clock']).entries) {
          clock[e.key] = max(clock[e.key] ?? 0, e.value);
        }
        final time = (incoming['time'] as int).compareTo(current['time']);
        final deleting =
            (id.startsWith('m:') || id.startsWith('p:')) &&
            (current['body'] == null) != (incoming['body'] == null);
        final useIncoming = deleting
            ? incoming['body'] == null
            : time > 0 ||
                  time == 0 &&
                      (incoming['rev'] as String).compareTo(current['rev']) > 0;
        final merged = <String, dynamic>{
          ...(useIncoming ? incoming : current),
          'clock': clock,
        };
        validate(id, merged);
        if (useIncoming) {
          _accept(id, merged, apiKey);
        } else {
          records[id] = [merged];
        }
        return true;
      }
      final others = conflicts[id] ?? <Json>[];
      if (others.any((e) => covers(e, incoming))) return false;
      others.removeWhere((e) => covers(incoming, e));
      if (!covers(incoming, current)) {
        if (mapEquals<String, dynamic>(current['body'], incoming['body'])) {
          // Equivalent offline snapshots do not need a user-visible conflict.
          final clock = Map<String, int>.from(current['clock']);
          for (final e in Map<String, int>.from(incoming['clock']).entries) {
            clock[e.key] = max(clock[e.key] ?? 0, e.value);
          }
          final winner =
              (current['rev'] as String).compareTo(incoming['rev']) > 0
              ? current
              : incoming;
          final merged = <String, dynamic>{...winner, 'clock': clock};
          validate(id, merged);
          records[id]![0] = merged;
          if (others.isEmpty) conflicts.remove(id);
          return true;
        }
        if (others.length >= 16) throw const FormatException();
        conflicts[id] = [...others, incoming];
        return true;
      }
      if (others.isEmpty) conflicts.remove(id);
    }
    _accept(id, incoming, apiKey);
    return true;
  }

  void restoreVersion(String id, Json revision) {
    if (!id.startsWith('a:')) {
      throw ArgumentError.value(id, 'id', '仅智能体支持恢复历史版本');
    }
    edit(id, revision['body']);
  }

  void _accept(String id, Json record, String? apiKey) {
    final Json? b = record['body'];
    if (id.startsWith('p:')) {
      _applyProvider(id, b, apiKey);
    } else if (id.startsWith('m:') &&
        b != null &&
        records['p:${b['provider']}']?.first['body'] == null &&
        records.containsKey('p:${b['provider']}')) {
      // A model added offline cannot bring a deleted service back.
      if (records.containsKey(id) || book.find(id.substring(2)) != null) {
        throw const FormatException();
      }
      _keep(id, record);
      edit(id, null);
      return;
    } else {
      _apply(id, b);
    }
    _keep(id, record);
  }

  void _applyProvider(String id, Json? b, String? apiKey) {
    final key = id.substring(2);
    final old = book._provider(key);
    final models = book.profiles.where((p) => p.providerId == key).toList();
    if (b == null) {
      for (final model in models) {
        _apply('m:${model.id}', null);
        edit('m:${model.id}', null);
      }
      book.emptyServices.remove(key);
      book._keys.remove(key);
      return;
    }
    final service = ModelService(
      b['label'],
      b['url'],
      ModelApi.values.byName(b['protocol']),
      id: key,
    );
    if ((records.containsKey(id) && body(id)?['url'] != service.url) ||
        old != null && old.url != service.url ||
        apiKey != null &&
            (service.local || !Conversations._validKey.hasMatch(apiKey)) ||
        apiKey == null && book._keys.containsKey(key)) {
      throw const FormatException('供应商配置无效');
    }
    if (apiKey != null) book._keys[key] = apiKey;
    if (models.isEmpty) book.emptyServices[key] = service;
    for (final p in models) {
      book.profiles[book.profiles.indexOf(p)] = Profile.read({
        ...p.toJson(),
        'service': service.service,
        'provider_api': service.providerApi.name,
      });
    }
  }

  void _apply(String id, Json? b) {
    if (id == defaultAgent && b == null) defaultAgent = '';
    if (id == 'd:default') {
      if (b != null && book.find(b['model']) != null) {
        book.defaultId = b['model'];
      }
      return;
    }
    if (!id.startsWith('m:')) return;
    final key = id.substring(2);
    final old = book.find(key);
    if (b == null) {
      if (old != null) {
        if (!book.profiles.any(
          (v) => v != old && v.providerId == old.providerId,
        )) {
          book.emptyServices[old.providerId] = ModelService(
            old.service,
            old.url,
            old.providerApi,
            id: old.providerId,
          );
        }
        book.profiles.remove(old);
        if (book.current.messages.isEmpty && book.current.profileId == key) {
          book.current.profileId = book.profiles.firstOrNull?.id ?? '';
        }
        if (book.defaultId == key) {
          book.defaultId = book.profiles.firstOrNull?.id ?? '';
        }
      }
      return;
    }
    // Never allow a peer to redirect an existing service or reuse its secret.
    final previous = body(id);
    if (records.containsKey(id) && previous == null) {
      throw const FormatException();
    }
    if (previous != null &&
        (previous['url'] != b['url'] ||
            previous['model'] != b['model'] ||
            previous['provider'] != b['provider'])) {
      throw const FormatException();
    }
    final service = book._provider(b['provider']);
    if (service == null || service.url != b['url']) {
      throw const FormatException();
    }
    final profile = Profile.read({
      ...b,
      'service': service.service,
      'provider_api': service.providerApi.name,
    });
    book.emptyServices.remove(profile.providerId);
    if (old != null) {
      book.profiles[book.profiles.indexOf(old)] = profile;
    } else {
      book.profiles.add(profile);
    }
    if (book.defaultId.isEmpty || body('d:default')?['model'] == key) {
      book.defaultId = key;
    }
    if (book.current.messages.isEmpty && book.current.profileId.isEmpty) {
      book.current.profileId = key;
    }
  }

  void revoke(String peer) {
    peers.remove(peer);
    syncOff.remove(peer);
    book.execution.forget(peer);
    mesh.disconnect(peer);
    book.save();
  }
}
