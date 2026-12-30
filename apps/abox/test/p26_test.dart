import 'package:abox/conversations.dart';
import 'package:abox/directories.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';

import 'p25_test.dart' show TestEngine;

class _Engine extends TestEngine {
  @override
  Automation get automation => Automation(this);
}

void main() {
  final request = <String, dynamic>{
    'action': 'organize',
    'keyword': 'Report',
    'ext': 'pdf',
    'unique': true,
    'limit': 25,
    'minBytes': 10,
    'direct': true,
    'review': true,
    'trigger': 'daily',
    'minute': 15,
  };
  test('explicit daily time survives incorrect model cadence', () {
    final spec = Pipeline.proposal('每天 08:30 备份并分类文件名包含 Report 的文件', {
      ...request,
      'trigger': 'hour',
      'minute': 0,
    });
    expect(spec.when, '每天 08:30');
  });
  test('an ordinary backup never adds classification', () {
    final spec = Pipeline.proposal('设备连接时备份文件名包含 Report 的文件，去重', request);
    expect(spec.action, 'collect');
    expect(spec.pipeline.unique, isTrue);
  });
  test(
    'a duplicates report keeps all matches even if the model sets unique',
    () {
      final spec = Pipeline.proposal('检查重复文件，关键词 Report', {
        ...request,
        'action': 'duplicates',
      });
      expect(spec.pipeline.unique, isFalse);
      expect(spec.plan.has('collect'), isFalse);
    },
  );
  test('constrained model proposals compile to a round-trippable pipeline', () {
    final spec = Pipeline.proposal(
      '每天 00:15 备份并分类文件名包含 Report 的文件，去重',
      request,
    );
    expect(spec.plan.has('collect'), isTrue);
    expect(spec.plan.has('organize'), isTrue);
    expect(spec.pipeline.stages(spec).length, greaterThanOrEqualTo(10));
    expect(FlowSpec.read(spec.wire).wire, spec.wire);
    expect(spec.pipeline.matches({'path': 'a/x.PDF', 'size': 10}), isTrue);
    expect(spec.pipeline.matches({'path': 'a/x.PDF', 'size': 9}), isFalse);
    expect(spec.pipeline.matches({'path': 'a/x.png', 'size': 100}), isFalse);
  });
  test(
    'model cannot expand a filter, grant authority or promote to writes',
    () {
      for (final patch in [
        {'keyword': ''},
        {'action': 'sort'},
        {'keyword': 'Other'},
        {'action': 'shell'},
        {'days': 300},
        {'limit': 1001},
        {'ext': '../'},
        {'trigger': 'unknown'},
        {'minute': 1440},
      ]) {
        expect(
          () =>
              Pipeline.proposal('每天备份文件名包含 Report 的文件', {...request, ...patch}),
          throwsA(anything),
        );
      }
      expect(() => Pipeline.proposal('只读清单', request), throwsA(anything));
    },
  );
  test('only authorized on-topic memories used, relevant memory wins', () {
    final book = Conversations();
    final r = book.replica;
    final id = r.remember(
      '编程语言偏好 Rust',
      provide: true,
      onlyTopic: book.current.id,
    );
    for (var i = 0; i < 10; i++) {
      r.remember('无关文字 $i', provide: true);
    }
    expect(r.relevant('我的编程语言偏好').first, contains('Rust'));
    expect(r.relevant('我的编程语言偏好'), hasLength(8));
    book.create();
    expect(r.withMemory('我的编程语言偏好'), isNot(contains('Rust')));
    r.forget(id);
    expect(r.modelMemory, isNot(contains(id)));
  });
  test(
    'context recall respects consent, tool privacy and branch boundaries',
    () {
      final b = Conversations();
      final t = b.current;
      for (final item in ['plan', 'tool', 'first', 'last']) {
        t.append(
          Turn(item, '')
            ..answer = 'Reply $item'
            ..status = 'complete'
            ..tool = item == 'tool' ? 'query' : '',
        );
      }
      expect(b.replica.withMemory('tool', limit: 1), isNull);
      b.replica.expandedContext.add(t.id);
      final out = b.replica.withMemory('tool', limit: 1);
      expect(out, contains('Reply plan'));
      expect(out, isNot(contains('Reply tool')));
      expect(
        b.replica.withMemory('last', limit: 1, before: t.messages[1]),
        isNull,
      );
    },
  );
  test('relay, latency and load inform scheduling, not authority', () {
    Peer p(String path) => Peer({
      'id': 'a' * 64,
      'code': 'x',
      'trusted': true,
      'connected': true,
      'nearby': true,
      'path': path,
      'rtt_ms': 24,
    });
    final desktop = {'platform': 'macOS', 'busy': false};
    expect(
      Dispatch.score(p('lan'), desktop),
      lessThan(Dispatch.score(p('relay'), desktop)),
    );
    expect(
      Dispatch.score(p('lan'), {...desktop, 'busy': true}),
      greaterThan(Dispatch.score(p('lan'), {'platform': 'iOS'})),
    );
  });
  test('notifications are idempotent and bounded', () {
    final d = Dispatch(_Engine());
    for (var i = 0; i < 130; i++) {
      d.log('k$i', 'a', 'b');
      d.log('k$i', 'a', 'b');
    }
    expect(d.unread, 100);
    expect(d.inbox.map((n) => n['key']).toSet().length, 100);
  });
  test('50k messages: replay over 32 bounded pages plus a delta', () {
    final a = Conversations(), b = Conversations();
    for (var i = 0; i < 500; i++) {
      final t = Topic();
      for (var j = 0; j < 50; j++) {
        t.append(
          Turn('question $i/$j', '')
            ..answer = 'text $j'
            ..status = 'complete',
        );
      }
      a.topics.add(t);
    }
    final events = <Json>[];
    while (true) {
      final page = a.replica.page(a.replica.epoch, events.length);
      final batch = ConversationReplica.unpack(page);
      expect(batch.length, lessThanOrEqualTo(2400));
      events.addAll(batch);
      if (!page['more']) break;
    }
    expect(events.length, 25000);
    expect(b.replica.merge(events), 25000);
    expect(b.replica.merge(events), 0);
    a.current.append(
      Turn('new', '')
        ..status = 'complete'
        ..answer = 'new',
    );
    a.save();
    final page = a.replica.page(a.replica.epoch, 25000);
    expect(page['events'], hasLength(1));
  });
}
