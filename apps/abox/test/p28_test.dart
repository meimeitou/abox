import 'dart:convert';

import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p25_test.dart' show TestEngine;

class _TestHost extends TestEngine {
  @override
  bool closed = false;
  @override
  String? get active => null;
  @override
  bool get busy => false;
  @override
  _TestAuto get automation => _a;
  late final _a = _TestAuto(this);
  @override
  Dispatch get dispatch => _d;
  late final _d = Dispatch(this);
  @override
  List<Entry> get jobs => _j;
  final _j = <Entry>[];
  @override
  void changed() {}
  @override
  Future<void> save(Entry item) async {}
  @override
  Peer? live(String id) => Peer({
    'id': id,
    'code': '',
    'nearby': true,
    'trusted': true,
    'connected': true,
  });
}

class _TestAuto extends Automation {
  _TestAuto(super.engine);
  int calls = 0;
  int advance = 0;
  @override
  int get now => super.now + advance;
  @override
  Future<void> run(Entry f, {String? event, String? node}) async {
    calls++;
    engine.jobs.insert(0, {
      'id': 'job$calls',
      'flow': f['id'],
      'node': node,
      'state': '已完成',
      'rows': [
        {'path': 'item'},
      ],
    });
  }
}

void main() {
  final s = FlowSpec.parse('每天备份文件名包含 Demo 的文件');
  Entry flow(String id, FlowSpec spec) => {
    'id': id,
    'kind': 'flow',
    'peer': 'host',
    'enabled': true,
    'expires': DateTime.now().millisecondsSinceEpoch + 600000,
    'spec': spec.wire,
  };
  test(
    '10000 authorized memories ranked locally with deletion and scoping',
    () {
      final r = Conversations().replica;
      for (var i = 0; i < 10000; i++) {
        r.memory['$i'] = {'value': '会议纪要 项目编号 $i 主题'};
        r.modelMemory.add('$i');
      }
      final times = <int>[];
      for (var n = 0; n < 100; n++) {
        final clock = Stopwatch()..start();
        expect(r.relevant('项目编号 ${9000 + n}').first, contains('${9000 + n}'));
        times.add(clock.elapsedMicroseconds);
      }
      times.sort();
      debugPrint(
        '10000 memories 100 queries median ${times[49]}us p95 ${times[94]}us',
      );
      r.memoryTopics['9077'] = 'another';
      expect(r.relevant('项目编号 9077').join(), isNot(contains('9077')));
    },
  );
  test(
    'shared skill snapshots are opt-in, bounded, and cannot supply authority',
    () {
      final e = _TestHost(), skill = AssistantSkill('每日备份', s, 1);
      e.automation.settings['skills'] = [skill.wire];
      expect(e.dispatch.publishedSkills('a'), isEmpty);
      e.dispatch.publications[e.dispatch.skillId(skill)] = ['a'];
      expect(e.dispatch.publishedSkills('a').single, skill.wire);
      expect(e.dispatch.publishedSkills('b'), isEmpty);
      final cleaned = SkillSync.sanitize([
        {...skill.wire, 'token': 'unexpected', 'peer': 'other', 'grant': 'all'},
      ]);
      expect(jsonEncode(cleaned), jsonEncode([skill.wire]));
      expect(
        () => SkillSync.sanitize(List.filled(41, skill.wire)),
        throwsA(anything),
      );
    },
  );
  test(
    '50 steps survive checkpoint replay and 100 repeated schedule ticks',
    () async {
      final e = _TestHost(), a = e.automation;
      a.load(flow('f', s));
      final c = <String, dynamic>{
        'name': 'test',
        'enabled': true,
        'daily': true,
        'minute': 60,
        'nodes': [
          for (int i = 0; i < 50; i++)
            {
              'ids': ['f'],
              'gate': i == 0
                  ? 'always'
                  : i == 1
                  ? 'empty'
                  : 'some',
            },
        ],
      };
      a.programs.add(c);
      final t = DateTime(2026, 1, 1, 2);
      final event = a.dueEvent(c, t)!;
      await a.play(c, event: event);
      expect(c['state'], '已完成');
      expect(c['cursor'], 50);
      expect(a.calls, 49);
      for (int i = 0; i < 100; i++) {
        expect(a.dueEvent(c, t), isNull);
        await a.play(c, event: event);
      }
      c['cursor'] = 49;
      c['state'] = '执行中';
      c['trace'].removeLast();
      a.startDueChain();
      expect(c['state'], '中断待复核');
      await a.play(c);
      expect(a.calls, 49);
      expect(c['state'], '已完成');
      expect(a.dueEvent(c, t.add(const Duration(days: 1))), isNotNull);
    },
  );
  test(
    'proactive hints respect opt-out and deduplicate across polls',
    () async {
      final e = _TestHost(), a = e.automation, d = e.dispatch;
      a.load(flow('active', s));
      a.load(flow('retired', s)..['revoked'] = true);
      e.jobs.add({'id': 'open', 'flow': 'active', 'state': '需复核'});
      d.state['suggestions'] = false;
      d.suggest();
      expect(d.inbox, isEmpty);
      d.state['suggestions'] = true;
      for (var n = 0; n < 4; n++) {
        d.suggest();
        a.advance += 61000;
      }
      await Future<void>.delayed(Duration.zero);
      expect(d.inbox.map((m) => m['key']), ['review/open', 'expiry/active']);
      expect(d.unread, 2);
      expect(e.jobs.single['state'], '需复核');
    },
  );
  test('revoked primary loses resume even across a restart', () async {
    final e = _TestHost(), a = e.automation;
    final f = flow('primary', s);
    a.load(f);
    final j = <String, dynamic>{
      'id': 'job',
      'state': '等待重连',
      'flow': 'primary',
      'index': 2,
    };
    e.jobs.addAll([
      j,
      {...j, 'id': 'done', 'state': '已完成'},
    ]);
    expect(a.closeRevoked(j), isFalse);
    await a.disable(f);
    expect(j['state'], '已取消');
    expect(j['index'], 2);
    expect(e.jobs.last['state'], '已完成');
    expect(a.closeRevoked(j), isFalse);
    final reloaded = _TestHost().automation..load(f);
    expect(reloaded.closeRevoked({...j, 'state': '已暂停'}), isTrue);
  });
  test('no parallel writes, standby reuse or grant bypass', () {
    final a = _TestHost().automation;
    final search = FlowSpec.parse('生成清单');
    for (int i = 0; i < 20; i++) {
      a.load(flow('$i', search));
    }
    final node = <String, dynamic>{
      'ids': [for (int i = 0; i < 20; i++) '$i'],
      'gate': 'always',
    };
    expect(a.resolveNode(node), hasLength(20));
    a.load(flow('0', s));
    expect(() => a.resolveNode(node), throwsA(anything));
    a.load({...flow('0', search), 'revoked': true});
    expect(() => a.resolveNode(node), throwsA(anything));
    a.load({...flow('0', search), 'original': 'backup'});
    expect(() => a.resolveNode(node), throwsA(anything));
  });
  test('backup standby must match the exact approved destination scope', () {
    final e = _TestHost(), a = e.automation;
    e.host.root = {'plan': 'root'};
    final id = '4' * 32;
    final grant = <String, dynamic>{
      ...flow('permit/a/$id', s),
      'root': 'root',
      'kind': 'permit',
    };
    a.load(grant);
    expect(a.primaryPermit('a', id, s), grant);
    expect(a.primaryPermit('a', id, FlowSpec.parse('每天备份全部文件')), isNull);
    expect(
      a.primaryPermit(
        'a',
        id,
        FlowSpec.read({
          ...s.wire,
          'pipeline': {'review': true},
        }),
      ),
      isNull,
    );
    grant['revoked'] = true;
    expect(a.primaryPermit('a', id, s), isNull);
  });
}
