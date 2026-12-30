import 'dart:async';

import 'package:abox/assist_router.dart';
import 'package:abox/conversations.dart';
import 'package:abox/lan.dart';
import 'package:abox/directories.dart';
import 'package:flutter_test/flutter_test.dart';

import 'assist_router_test.dart' show device;

class _OneSlot implements DirectoryService {
  @override
  bool closed = false;
  @override
  int get inFlight => occupied.length;
  final occupied = <String, Completer<Entry>>{'download': Completer<Entry>()};
  final polls = <String>[];
  @override
  final book = Conversations();
  @override
  Future<Entry> request(
    Peer p,
    Entry q, {
    void Function(void Function())? onCancel,
  }) async {
    polls.add(p.id);
    occupied[p.id] = Completer<Entry>();
    await Future<void>.delayed(Duration.zero);
    occupied.remove(p.id);
    return {'paused': true};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Peers extends FileTasks {
  _Peers(super.service);
  @override
  Peer? live(String id) => Peer({
    'id': id,
    'code': 'paired',
    'trusted': true,
    'nearby': true,
    'connected': true,
    'session': 'epoch',
  });
  @override
  bool enabled(String peer) => true;
}

void main() {
  test('a long download leaves both linked peers a chance to sync', () async {
    final s = _OneSlot();
    final host = _Peers(s);
    final c = host.collaboration;
    final a = 'a' * 64, b = 'b' * 64;
    s.book.replica.peers.addAll({a: 'first', b: 'second'});
    for (int i = 0; i < 4; i++) {
      c.next = DateTime(0);
      c.tick();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(s.polls, [a, b, a, b]);
    s.book.dispose();
  });
  test('explicit names and all override a local preferred device', () {
    final a = device('Android', '小米'), m = device('macOS', '书房', online: false);
    final list = [a, m];
    expect(choosePeers('查找文件', list, preferred: m.id).options, [m]);
    expect(choosePeers('找安卓文件', list, preferred: m.id).options, [a]);
    expect(choosePeers('所有设备', list, preferred: m.id).options, [a]);
    expect(choosePeers('所有设备', list, preferred: m.id).all, isTrue);
    expect(
      choosePeers('查找文件', [
        a,
        device('macOS', '访客', trusted: false),
      ], preferred: m.id).options,
      [a],
    );
  });
  test('last week is a calendar interval across year boundaries', () {
    final now = DateTime(2027, 1, 4, 12);
    final rows = [
      for (final n in [27, 28, 31, 34, 35])
        <String, dynamic>{
          'path': '$n.txt',
          'modified': DateTime(2026, 12, n).millisecondsSinceEpoch,
        },
    ];
    expect(classifyAsk('上周的', hasList: true), AskKind.files);
    expect(narrowMatches('上周的', rows, now: now), rows.sublist(1, 4));
  });
  test('calendar schedule round-trip and power conditions fail closed', () {
    final f = FlowSpec.read(
      FlowSpec.parse('每周三晚上八点半 Wi-Fi 充电时备份照片，避开低电量').wire,
    );
    expect(f.when, '每周三 20:30');
    expect(f.pipeline.photos, isTrue);
    expect(f.event(DateTime(2026, 12, 23, 20, 29), 'a'), isNull);
    expect(f.event(DateTime(2026, 12, 23, 20, 30), 'a'), isNotNull);
    expect(f.event(DateTime(2026, 12, 24, 21), 'b'), isNull);
    expect(f.pipeline.blocked(null), isNotNull);
    expect(f.pipeline.blocked({'wifi': true, 'powered': true}), isNotNull);
    expect(
      f.pipeline.blocked({'wifi': true, 'powered': true, 'low': false}),
      isNull,
    );
    final m = FlowSpec.parse('每月31日 12:00 生成清单');
    expect(m.event(DateTime(2027, 2, 28, 13), 'x'), isNull);
    expect(m.event(DateTime(2027, 3, 31, 13), 'x'), isNotNull);
    expect(() => FlowSpec.parse('每月32日备份'), throwsA(anything));
  });
  test(
    'template preserves source, filter and deduplication, without grants',
    () {
      final job = <String, dynamic>{
        'plan': FlowSpec.parse('备份文件名包含 Invoice 的文件').plan.wire,
        'peers': ['office'],
        'state': '已完成',
        'skipDuplicates': true,
        'repeatable': true,
        'grant': 'ignored',
      };
      final e = FlowSpec.repeat(job, schedule: '每周五')!;
      expect(e.keys, unorderedEquals(['peer', 'spec']));
      expect(e['peer'], 'office');
      final f = FlowSpec.read(e['spec']);
      expect(f.pipeline.unique, isTrue);
      expect(f.keyword, 'Invoice');
      expect(f.when, '每周五 09:00');
      expect(FlowSpec.repeat({...job, 'target': 'phone'}), isNull);
      expect(FlowSpec.repeat({...job, 'repeatable': false}), isNull);
      expect(
        FlowSpec.repeat({
          ...job,
          'peers': ['one', 'two'],
        }),
        isNull,
      );
    },
  );
  test('draft exchange rejects secrets, references and long text', () {
    expect(Dispatch.plainDraft('明早的行程'), isTrue);
    for (final value in [
      null,
      42,
      'x' * 1201,
      'file:///tmp/sample',
      '> 引用',
      'Authorization: Bearer public-example-0000000000',
    ]) {
      expect(Dispatch.plainDraft(value), isFalse);
    }
  });
}
