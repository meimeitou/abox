import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:flutter_test/flutter_test.dart';

Turn pair(String name) => Turn(name, '')
  ..status = 'complete'
  ..answer = 'reply $name';
int pull(Conversations source, Conversations dest) {
  final page = source.replica.page(null, 0);
  return dest.replica.merge(ConversationReplica.unpack(page));
}

class TestEngine implements FileTasks {
  @override
  late final host = TaskEndpoint(this);
  bool enabledForPeer = true;
  @override
  bool enabled(String peer) => enabledForPeer;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'workflow permission binds device, root, operation, filter and expiry',
    () {
      final engine = TestEngine();
      final service = Automation(engine);
      engine.host.root = {'plan': 'grant-A'};
      final f = FlowSpec.parse('每天晚上八点半自动备份文件名包含 Report 的文件');
      expect(f.minute, 20 * 60 + 30);
      final v = <String, dynamic>{
        'kind': 'permit',
        'id': 'permit/device/flow',
        'peer': 'device',
        'root': 'grant-A',
        'spec': f.wire,
        'expires': service.now + 60000,
      };
      service.load(v);
      bool permits() => service.permitted('device', 'flow', f.plan);
      expect(permits(), isTrue);
      expect(service.permitted('other', 'flow', f.plan), isFalse);
      expect(service.permitted('device', 'other', f.plan), isFalse);
      expect(
        service.permitted('device', 'flow', FlowSpec.parse('备份全部文件').plan),
        isFalse,
      );
      expect(
        service.permitted(
          'device',
          'flow',
          FlowSpec.parse('整理文件名包含 Report 的文件').plan,
        ),
        isFalse,
      );
      engine.enabledForPeer = false;
      expect(permits(), isFalse);
      engine.enabledForPeer = true;
      engine.host.root = {'plan': 'grant-B'};
      expect(permits(), isFalse);
      engine.host.root = {'plan': 'grant-A'};
      v['revoked'] = true;
      expect(permits(), isFalse);
      v['revoked'] = false;
      v['expires'] = service.now - 1;
      expect(permits(), isFalse);
    },
  );
  test(
    'recovered scheduled work claims one trigger without overriding revocation',
    () {
      final service = Automation(TestEngine());
      final f = <String, dynamic>{'kind': 'flow', 'id': 'A'};
      service.load(f);
      final job = <String, dynamic>{
        'id': 'job',
        'flow': 'A',
        'scheduled': 'day',
        'created': 10,
        'state': '等待重连',
        'rows': [{}],
      };
      service.reconcile(job);
      expect(f['event'], 'day');
      job['state'] = '已完成';
      service.reconcile(job);
      expect(f['status'], '已完成 · 1 项');
      f['revoked'] = true;
      f['status'] = '已撤销';
      service.reconcile(job);
      expect(f['status'], '已撤销');
    },
  );
  test('10k messages paginate once and replay without duplication', () {
    final a = Conversations(), b = Conversations();
    for (int i = 0; i < 100; i++) {
      final t = Topic();
      for (int j = 0; j < 50; j++) {
        t.append(pair('Sample $i-$j'));
      }
      a.topics.add(t);
    }
    String? epoch;
    int cursor = 0;
    while (true) {
      final page = a.replica.page(epoch, cursor);
      epoch = page['epoch'];
      expect(page['from'], cursor);
      final batch = ConversationReplica.unpack(page);
      expect(batch.length, lessThanOrEqualTo(2400));
      expect(b.replica.merge(batch), batch.length);
      expect(b.replica.merge(batch), 0);
      cursor += batch.length;
      if (!page['more']) break;
    }
    expect(cursor, 5000);
    expect(b.topics.expand((t) => t.messages).length, 5000);
    expect(a.replica.page(epoch, cursor)['events'], isEmpty);
  });
  test('offline replies retain both branches, metadata and deletion survive replay', () {
    final a = Conversations(), b = Conversations();
    final t = a.current..append(pair('shared'));
    a.save();
    expect(pull(a, b), 1);
    final u = b.topics.first;
    t.append(pair('from a'));
    u.append(pair('from b'));
    a.save();
    b.save();
    expect(pull(a, b), 1);
    expect(pull(b, a), 1);
    expect(t.alternatives.single.question, 'from b');
    expect(u.alternatives.single.question, 'from a');
    t.pinned = true;
    a.replica.touch(t, archive: true);
    pull(a, b);
    expect(u.pinned && b.replica.archived(u), isTrue);
    a.replica.deleted(t);
    pull(a, b);
    expect(b.topics.contains(u), isFalse);
    expect(pull(a, b), 0);
  });
  test(
    'only finished plain text is exported and memory permission stays local',
    () {
      final a = Conversations(), b = Conversations();
      final t = a.current
        ..append(pair('tool data')..tool = 'query')
        ..append(pair('ordinary'))
        ..append(Turn('draft', ''));
      a.replica.setPrivate(t, true);
      expect(pull(a, b), 0);
      a.replica.setPrivate(t, false);
      expect(pull(a, b), 1);
      expect(b.topics.first.messages.single.question, 'ordinary');
      final id = a.replica.remember('回答简短', provide: true);
      pull(a, b);
      expect(b.replica.memory[id]?['value'], '回答简短');
      expect(b.replica.withMemory('hi'), isNull);
      expect(a.replica.withMemory('hi'), contains('回答简短'));
      b.replica.remember('使用表格', id: id);
      pull(b, a);
      expect(a.replica.withMemory('hi'), isNull);
      b.replica.forget(id);
      pull(b, a);
      expect(a.replica.memory[id]?['value'], isNull);
    },
  );
  test('flow triggers, safe plan and validation of time and scope', () {
    final f = FlowSpec.parse('每天晚上八点 自动整理 Mac 文件名包含 Batch25 的文件');
    expect(f.keyword, 'Batch25');
    expect(f.plan.has('sort'), isTrue);
    expect(f.event(DateTime(2026, 7, 1, 19, 59), 's'), isNull);
    expect(
      f.event(DateTime(2026, 7, 1, 20), 's'),
      f.event(DateTime(2026, 7, 1, 23), 'x'),
    );
    expect(FlowSpec.parse('设备上线自动备份').event(DateTime.now(), 's'), 's');
    expect(FlowSpec.parse('目录变化自动备份').plan.has('collect'), isTrue);
    expect(() => FlowSpec.parse('每天自动删除文件'), throwsA(isA<String>()));
    expect(
      () => FlowSpec.read({...f.wire, 'days': 365}),
      throwsA(isA<String>()),
    );
    expect(
      () => FlowSpec.read({...f.wire, 'action': 'shell'}),
      throwsA(isA<String>()),
    );
  });
}
