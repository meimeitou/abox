part of 'directories.dart';

// A published template is a read-only offer. It cannot change a local grant.
extension SkillSync on Dispatch {
  Map get publications =>
      auto.settings.putIfAbsent('published', () => <String, dynamic>{});
  Map get remoteSkills =>
      state.putIfAbsent('skills', () => <String, dynamic>{});
  String skillId(AssistantSkill skill) => _hash(jsonEncode(skill.wire));
  bool published(AssistantSkill skill) =>
      publications[skillId(skill)]?.isNotEmpty == true;
  List<Entry> publishedSkills(String id) {
    final list = <Entry>[];
    for (final item in auto.settings['skills'] ?? []) {
      final s = AssistantSkill.read(item);
      if (publications[skillId(s)]?.contains(id) == true) list.add(s.wire);
    }
    return list;
  }

  static List<Entry> sanitize(dynamic input) {
    if (input is! List ||
        input.length > 40 ||
        utf8.encode(jsonEncode(input)).length > 48000) {
      throw '技能模板过大';
    }
    return [for (final row in input) AssistantSkill.read(row).wire];
  }

  Future<void> mergeSkills(String peer, dynamic data) async {
    final clean = sanitize(data);
    if (jsonEncode(remoteSkills[peer] ?? []) == jsonEncode(clean)) return;
    if (!engine.collaboration.allowed(peer)) return;
    if (clean.isEmpty) {
      remoteSkills.remove(peer);
    } else {
      remoteSkills[peer] = clean;
    }
    this.log(
      _nonce(),
      '共享技能已更新',
      '${DeviceNames.text(peer)} · ${clean.length} 个版本，使用前需重新授权',
    );
    await flush();
  }
}
