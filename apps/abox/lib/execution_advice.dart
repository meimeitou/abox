part of 'conversations.dart';

class ExecutionPick {
  const ExecutionPick(this.peer, this.offer, this.score, this.reason);
  final Peer? peer;
  final Json offer;
  final int score;
  final String reason;
  String get consent =>
      '${peer?.id}/${peer?.session}/${offer["id"]}/${offer["stamp"]}/${offer["tools"]}';
}

extension ExecutionAdvice on ExecutionLocation {
  String get load => book.powerLimited || book.memoryLimited
      ? 'limited'
      : hosting ||
            mesh._hosts.isNotEmpty ||
            book.transferring ||
            book.active != null
      ? 'busy'
      : 'idle';

  bool readyModel(Profile p) =>
      p.local || book._keys[p.providerId]?.isNotEmpty == true;

  /// Only metadata goes to candidates. No prompt, directory name or history
  /// crosses the connection until the user accepts the destination.
  Future<List<ExecutionPick>> recommendations(
    Topic t, {
    String? requested,
    String? source,
    String? destination,
    int bytes = 0,
    bool needsFiles = false,
    bool needsTools = false,
  }) async {
    final prior = t.messages.lastOrNull?.executor;
    final agent = t.agentId;
    final rev = agent == null ? null : book.agents.version(agent);
    final profile = book.find(t.profileId);
    final expected = remote(t) ? t.remoteLabel : profile?.model;
    final choices = <ExecutionPick>[];
    void consider(Peer? p, Json o) {
      final id = p?.id ?? self;
      if (requested != null && id != requested) return;
      if (source != null && needsFiles && source != id) return;
      if (destination == id && needsFiles) return;
      if (agent != null &&
          (o['id'] != agent || rev != o['rev'] || rev!.isEmpty)) {
        return;
      }
      if (agent == null &&
          !o['id'].startsWith('m:') &&
          !needsFiles &&
          !needsTools) {
        return;
      }
      if ((needsFiles || needsTools) && (o['tools'] != true || !t.autoTools)) {
        return;
      }
      if (expected != null && o['model'] != expected) return;

      final state = o['load'];
      final battery = p?.info?.battery;
      final low = battery != null && battery < 20 && p?.info?.powered != true;
      final near = source == id;
      final same = prior == id;
      final score =
          (p == null ? 30 : 0) +
          (near ? 60 + min<int>(60, bytes >> 20) : 0) +
          (same ? 45 : 0) -
          (state == 'limited'
              ? 80
              : state == 'busy'
              ? 35
              : 0) -
          (low ? 40 : 0);
      choices.add(
        ExecutionPick(
          p,
          o,
          score,
          near
              ? '文件在这台设备上，可直接发送'
              : same
              ? '沿用上一轮执行设备'
              : p == null
              ? '优先本机处理'
              : '设备在线，模型与权限匹配',
        ),
      );
    }

    if (profile != null &&
        readyModel(profile) &&
        (!needsFiles || !Platform.isWindows)) {
      consider(null, {
        'id': agent ?? 'm:${profile.id}',
        'model': profile.model,
        'load': load,
        'rev': rev,
        'tools': t.route == null || t.route?['tools'] == true,
      });
    }
    final peers = mesh.online.values
        .where((p) => requested == null || p.id == requested)
        .toList();
    await Future.wait(
      peers.map((p) async {
        bool live() {
          final c = capabilities(p.id);
          return p.trusted &&
              p.connected &&
              mesh.online[p.id]?.session == p.session &&
              c != null &&
              c.operations.contains('execute') &&
              (!needsFiles || c.operations.containsAll({'files', 'transfer'}));
        }

        if (!live()) return;
        try {
          final options = await offers(p.id)
              .timeout(const Duration(seconds: 3));
          if (!live()) return;
          for (final o in options) {
            if (o['id'] is! String ||
                o['model'] is! String ||
                o['stamp'] is! String) {
              continue;
            }
            consider(p, o);
          }
        } catch (_) {
          /* An offline peer cannot win the recommendation. */
        }
      }),
    );
    choices.sort((a, b) {
      final n = b.score.compareTo(a.score);
      return n == 0 ? a.consent.compareTo(b.consent) : n;
    });
    return choices;
  }
}

({String host, String prompt, bool model})? executionCommand(String input) {
  final match = RegExp(
    r'^(?:请)?(?:用|使用)\s*(.{1,100}?)(?:上)?的(助手|智能体|模型)\s*[,，:：]?\s*(.+)$',
    dotAll: true,
  ).firstMatch(input.trim());
  if (match == null || match[3]!.trim().isEmpty) return null;
  return (
    host: match[1]!.trim(),
    prompt: match[3]!.trim(),
    model: match[2] == '模型',
  );
}
