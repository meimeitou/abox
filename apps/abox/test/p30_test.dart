import 'dart:io';

import 'package:abox/conversations.dart';
import 'package:abox/assist_router.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:abox/share_inbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Service implements DirectoryService {
  int reads = 0;
  @override
  bool get closed => false;
  @override
  List<Peer> get online {
    reads++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test('fifty due workflow checks share one peer snapshot', () {
    final service = _Service();
    final engine = FileTasks(service);
    final auto = engine.automation;
    final spec = FlowSpec.parse('仅手动查重').wire;
    for (int i = 0; i < 50; i++) {
      auto.flows['$i'] = {
        'id': '$i',
        'spec': spec,
        'enabled': true,
        'peer': 'phone',
        'expires': auto.now + 60000,
      };
    }
    auto.tick();
    expect(service.reads, 1);
    auto.tick();
    expect(service.reads, 2);
  });
  test('never reroute an explicit missing or ambiguous target', () {
    Peer peer(String id, bool online) => Peer({
      'id': id * 64,
      'code': 'paired',
      'trusted': true,
      'nearby': online,
      'connected': online,
    });
    final a = peer('a', true), b = peer('b', false), peers = [a, b];
    DeviceChoice pick(String q) => choosePeers(q, peers, preferred: a.id);
    expect(pick('获取 @cccccccccc 剪贴板').options, isEmpty);
    expect(pick('查找 @bbbbbbbbbb 文件').options, [b]);
    expect(pick('@aaaaaaaaaa @bbbbbbbbbb').ask, isTrue);
    expect(pick('@aaaaaaaaaa @cccccccccc').options, isEmpty);
    expect(pick('找文件名包含 @bbbbbbbbbb 的文件').options, [a]);
  });
  test('explicit schedules retain their meaning after model planning', () {
    for (final pair in const [
      ('每晚8点半', '每天 20:30'),
      ('每日凌晨12点', '每天 00:00'),
      ('每星期六下午两点半', '每周六 14:30'),
      ('每早七点', '每天 07:00'),
    ]) {
      final q = '${pair.$1} Wi-Fi 下备份照片';
      final plan = FlowSpec.parse(q);
      expect(plan.when, pair.$2);
      final proposal = Pipeline.proposal(q, {
        'action': 'collect',
        'keyword': '',
        'ext': '',
        'minBytes': 0,
        'limit': 1000,
        'unique': false,
        'direct': false,
        'review': false,
        'trigger': 'manual',
        'minute': 540,
      });
      expect(proposal.when, pair.$2);
      expect(proposal.pipeline.wifi && proposal.pipeline.photos, isTrue);
    }
    expect(FlowSpec.parse('文件名包含 每日 的文件仅手动查重').trigger, 'manual');
    expect(() => FlowSpec.parse('每日每星期五整理'), throwsA(isA<String>()));
  });
  test(
    'group reminders while retaining individual records and urgent issues',
    () {
      final hub = FileTasks(_Service()).dispatch;
      expect(hub.shouldNotify('expiry/a', '续期', 1), isTrue);
      expect(hub.shouldNotify('expiry/b', '续期', 300), isFalse);
      expect(hub.shouldNotify('review/b', '复核', 61000), isTrue);
      hub.state['exceptionsOnly'] = true;
      expect(hub.shouldNotify('a', '任务 · 已完成', 600000), isFalse);
      expect(hub.shouldNotify('b', '任务 · 需复核', 600000), isTrue);
      hub.log('a', '任务 · 已完成', '');
      hub.log('b', '任务 · 需复核', '');
      hub.log('b', '任务 · 需复核', '');
      expect(hub.unread, 2);
      expect(hub.attention, 1);
    },
  );
  test(
    'power and streaming limit new work without preempting a running file',
    () {
      final book = Conversations();
      addTearDown(book.dispose);
      final q = ShareInbox(() => null, (_) {});
      addTearDown(q.dispose);
      FileBatch file(String name, int size) => FileBatch(Directory(name), [
        {'name': name, 'target': 'phone', 'state': 'queued', 'size': size},
      ]);
      final a = file('a', 1 << 30), b = file('b', 1 << 30), c = file('c', 8);
      q.jobs.addAll([a, b, c]);
      List<FileBatch> next() =>
          q.schedule({'phone'}, false, limit: book.backgroundLanes);
      expect(next(), [a, c]);
      q.running.add(a);
      book.powerLimited = true;
      expect(next(), isEmpty);
      book.powerLimited = false;
      book.active = book.current;
      expect(next(), isEmpty);
      book.active = null;
      expect(next(), [c]);
      q.jobs.insert(2, file('C', 1 << 30));
      expect(next(), [b]);
    },
  );
  test('pending pages reset when a topic becomes private', () {
    final book = Conversations();
    addTearDown(book.dispose);
    for (int i = 0; i < 55; i++) {
      final t = Topic();
      for (int j = 0; j < 50; j++) {
        t.append(
          Turn('public $i/$j', '')
            ..answer = 'ok'
            ..status = 'complete',
        );
      }
      book.topics.add(t);
    }
    final r = book.replica;
    final first = r.page(null, 0);
    expect(first['more'], isTrue);
    expect(first['events'], hasLength(2400));
    final hidden = book.topics.last;
    r.setPrivate(hidden, true);
    final after = r.page(first['epoch'], 2400);
    expect(after['from'], 0);
    expect(after['epoch'], isNot(first['epoch']));
    final next = r.page(after['epoch'], 2400);
    expect(next['events'], hasLength(300));
    expect(next['more'], isFalse);
    expect(
      [
        ...ConversationReplica.unpack(after),
        ...ConversationReplica.unpack(next),
      ].any((e) => e['topic'] == hidden.id),
      isFalse,
    );
    hidden.append(
      Turn('hidden', '')
        ..answer = 'hidden'
        ..status = 'complete',
    );
    book.save();
    expect(r.page(r.epoch, 2700)['events'], isEmpty);
  });
  test(
    'message delta preserves edits, tool state and same-size replacements',
    () async {
      final root = await Directory.systemTemp.createTemp('abox-delta-');
      addTearDown(() => root.delete(recursive: true));
      Conversations make() {
        final book = Conversations(
          file: File('${root.path}/conversations.sqlite3'),
          factory: databaseFactoryFfi,
        );
        addTearDown(book.dispose);
        return book;
      }

      final b = make();
      await b.load();
      final t = b.current;
      final first = Turn('first', '')
        ..status = 'complete'
        ..answer = 'before';
      t.append(first);
      t.append(
        Turn('old', '')
          ..status = 'complete'
          ..answer = 'deleted',
      );
      await b.save();
      t.messages.removeLast();
      t.append(
        Turn('replacement', '')
          ..status = 'complete'
          ..answer = 'restored',
      );
      first
        ..answer = 'edited'
        ..tool = 'approved'
        ..toolName = 'file_tasks'
        ..result = {'count': 1};
      await b.save();
      first.result!['count'] = 2;
      await b.save();
      final loaded = make();
      await loaded.load();
      expect(loaded.current.messages.map((t) => t.question), [
        'first',
        'replacement',
      ]);
      expect(loaded.current.messages.first.answer, 'edited');
      expect(loaded.current.messages.first.result, {'count': 2});
      loaded.current.messages.first
        ..tool = ''
        ..result = null;
      await loaded.save();
      final reloaded = make();
      await reloaded.load();
      expect(reloaded.current.messages.first.tool, isEmpty);
      expect(reloaded.current.messages.first.result, isNull);
    },
  );
  test('burst saves share one pending snapshot and preserve later edits', () async {
    final root = await Directory.systemTemp.createTemp('abox-queue-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/conversations.sqlite3');
    Conversations make() {
      final book = Conversations(file: file, factory: databaseFactoryFfi);
      addTearDown(book.dispose);
      return book;
    }

    final book = make();
    await book.load();
    for (var i = 0; i < 200; i++) {
      final t = Topic();
      for (var j = 0; j < 50; j++) {
        t.append(
          Turn('$i-$j', '')
            ..answer = 'public'
            ..status = 'complete',
        );
      }
      book.topics.add(t);
    }
    final watch = Stopwatch()..start();
    final pending = <Future<void>>[];
    for (var i = 0; i < 20; i++) {
      book.topics.last.title = 'update $i';
      pending.add(book.save());
    }
    // ignore: avoid_print
    print(
      '20 saves of 10000 pairs: caller ${watch.elapsedMilliseconds}ms, ${pending.toSet().length} queued futures',
    );
    await Future<void>.delayed(Duration.zero);
    book.topics.last.messages.last.answer = 'edited';
    final last = book.save();
    await Future.wait([...pending, last]);
    expect(book.warning, isNull);
    final restored = make();
    await restored.load();
    final t = restored.topics.singleWhere((t) => t.id == book.topics.last.id);
    expect(t.title, 'update 19');
    expect(t.messages.last.answer, 'edited');
    expect(
      restored.topics.fold<int>(0, (n, t) => n + t.messages.length),
      10000,
    );
    expect(pending.toSet(), hasLength(1));
  });
}
