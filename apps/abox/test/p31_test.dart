import 'package:abox/conversations.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('restart uses only a committed cursor from the same link', () {
    final a = Conversations(), b = Conversations(), c = Conversations();
    for (final book in [a, b, c]) {
      addTearDown(book.dispose);
    }
    a.replica.peers['peer'] = 'link';
    final epoch = a.replica.epoch;
    a.replica.checkpoint('peer', epoch, 200, last: true);
    a.warning = 'disk full';
    a.replica.checkpoint('peer', epoch, 400, last: true);
    b.replica.restore(a.replica.json);
    expect(b.replica.positions['peer'], (epoch, 200));
    c.replica.restore({
      ...a.replica.json,
      'peers': {'peer': 'new'},
    });
    expect(c.replica.positions, isEmpty);
    b.replica.unlink('peer');
    expect(b.replica.positions, isEmpty);
  });
  test(
    'pressure backs off new work, recovers without changing power policy',
    () {
      final book = Conversations();
      addTearDown(book.dispose);
      expect(book.backgroundLanes, 3);
      book.transferring = true;
      expect(book.backgroundLanes, 2);
      book.memoryPressure();
      expect(book.backgroundLanes, 1);
      book.transferring = false;
      expect(book.backgroundLanes, 1);
      expect(book.powerLimited, false);
    },
  );
  test('an indexed reply is a fixed snapshot, even on retry', () {
    final b = Conversations();
    addTearDown(b.dispose);
    final reply = Turn('Test', '')
      ..status = 'complete'
      ..answer = 'initial';
    b.current.append(reply);
    final page = b.replica.page(null, 0);
    reply.answer = 'changed';
    expect(b.replica.page(page['epoch'], 0)['events'], page['events']);
    expect(ConversationReplica.unpack(page).single['a'], 'initial');
  });

  test('compact pages preserve branches, privacy boundaries and offsets', () {
    final b = Conversations();
    addTearDown(b.dispose);
    for (var n = 0; n < 3400; n++) {
      b.current.append(
        Turn('question $n', '')
          ..status = 'complete'
          ..answer = n == 25 ? '密码:private' : 'ok',
      );
    }
    final r = b.replica;
    final first = r.page(null, 0);
    final items = ConversationReplica.unpack(first);
    expect(items.length, greaterThan(800));
    expect(items.first['q'], 'question 0');
    expect(items[25]['q'], 'question 26');
    expect(items.any((e) => e['a'] == '密码:private'), false);
    final next = r.page(r.epoch, items.length);
    expect(ConversationReplica.unpack(next).first['parent'], items.last['id']);
    expect(ConversationReplica.unpack(r.page(r.epoch, 15)).first, items[15]);
    expect(
      () => ConversationReplica.unpack({
        'events': [
          ['id', 'q', 'a', 1],
        ],
      }),
      throwsFormatException,
    );
  });
}
