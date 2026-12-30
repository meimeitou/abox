import 'package:abox/conversations.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('verified peers default to allow without enabling sharing on other identities or stale connections', () {
    final a = 'a' * 64, b = 'b' * 64;
    final t = ToolRegistry(() {});
    expect(t.allGranted(a, 'one'), isFalse);
    t.sync({a: 'one', b: 'two', 'invalid': 'other'});
    expect(t.allGranted('invalid', 'other'), isFalse);
    expect(t.allGranted(a, 'one'), true);
    expect(t.automatic(a, 'one', internet: true), true);
    expect(t.canSync(a, 'one'), false);
    expect(t.authorized(ToolSpec.tasks, a, 'one'), false);
    for (final spec in [
      ToolSpec.remote,
      ToolSpec.folders,
      ToolSpec.files,
      ToolSpec.workspace,
      ToolSpec.space,
      ToolSpec.retrieve,
      ToolSpec.notes,
      ToolSpec.receive,
    ]) {
      expect(t.authorized(spec, a, 'one'), true, reason: spec.id);
    }
    t.grantAll(a, 'old', false);
    expect(t.allGranted(a, 'one'), true);
    t.grantAll(a, 'one', false);
    expect(t.allGranted(b, 'two'), true);
    expect(t.automatic(a, 'one'), false);
    t.sync({});
    t.sync({a: 'new', b: 'second'});
    expect(t.allGranted(a, 'new'), false);
    expect(t.allGranted(b, 'second'), true);
    expect(t.allGranted(b, 'two'), false);
    t.grantAll(a, 'new', true, once: true);
    expect(t.allGranted(a, 'new'), true);
    t.sync({a: 'last'});
    expect(t.allGranted(a, 'last'), false);
    t.set(ToolSpec.folders, a, Access.deny);
    t.grantAll(a, 'last', true);
    expect(t.access(ToolSpec.folders, a), Access.deny);
    expect(t.access(ToolSpec.workspace, a), Access.ask);
    t.set(ToolSpec.files, '', Access.deny);
    expect(t.automatic(a, 'last'), false);
    t.revokeDevice(a);
    expect(t.allGranted(a, 'last'), false);
    expect(t.access(ToolSpec.notes, a), Access.ask);
  });

  test('all switch restores individual grants and expires on disconnect or deletion', () {
    final r = ToolRegistry(() {})..sync({'a': 's', 'b': 's2'});
    r.set(ToolSpec.notes, 'a', Access.session);
    r.set(ToolSpec.folders, 'a', Access.deny);
    r.grantAll('a', 's', true);
    expect(r.allGranted('a', 's'), isTrue);
    expect(r.access(ToolSpec.folders, 'a'), Access.deny);
    expect(r.access(ToolSpec.workspace, 'a'), Access.ask);
    expect(r.access(ToolSpec.files, 'b'), Access.ask);
    r.grantAll('a', 's', false);
    expect(r.access(ToolSpec.files, 'a'), Access.ask);
    expect(r.access(ToolSpec.notes, 'a'), Access.session);
    r.grantAll('a', 's', true);
    r.sync({'a': 'next'});
    expect(r.allGranted('a', 'next'), isFalse);
    expect(r.access(ToolSpec.notes, 'a'), Access.ask);
    r.grantAll('a', 'next', true);
    r.revokeDevice('a');
    expect(r.allGranted('a', 'next'), isFalse);
    expect(r.access(ToolSpec.files, 'a'), Access.ask);
  });

  test('scoped one-connection grants never expand or survive reconnect', () {
    final r = ToolRegistry(() {})..sync({'p': 's'});
    expect(r.grantSession(ToolSpec.folders, 'p', 's'), true);
    expect(r.canSync('p', 's'), false);
    expect(r.automatic('p', 's'), false);
    expect(r.grantSession(ToolSpec.receive, 'p', 's'), true);
    expect(r.automatic('p', 's'), true);
    expect(r.access(ToolSpec.files, 'p'), Access.ask);
    r.sync({'p': 'next'});
    expect(r.automatic('p', 'next'), false);
    expect(r.folderAllowed('p', 'next'), false);
    expect(r.grantSession(ToolSpec.folders, 'p', 's'), false);
    r.set(ToolSpec.folders, 'p', Access.deny);
    expect(r.grantSession(ToolSpec.folders, 'p', 'next'), false);
  });
  test(
    'session covers only this peer and epoch, respects deny and revocation',
    () {
      final r = ToolRegistry(() {});
      r.sync({'A': 'old', 'B': 'other'});
      r.set(ToolSpec.remote, 'A', Access.deny);
      r.grantAll('A', 'old', true);
      expect(r.automatic('A', 'old'), isTrue);
      expect(r.access(ToolSpec.remote, 'A'), Access.deny);
      expect(r.automatic('B', 'old'), isFalse);
      expect(r.automatic('A', 'new'), isFalse);
      r.sync({'A': 'new'});
      expect(r.access(ToolSpec.files, 'A'), Access.ask);
      r.grantAll('A', 'old', true);
      expect(r.automatic('A', 'new'), isFalse);
      r.grantAll('A', 'new', true);
      r.grantAll('A', 'new', false);
      expect(r.automatic('A', 'new'), isFalse);
      r.grantAll('A', 'new', true);
      r.set(ToolSpec.files, '', Access.deny);
      expect(r.automatic('A', 'new'), isFalse);
      r.set(ToolSpec.files, '', Access.ask);
      expect(r.access(ToolSpec.files, 'A'), Access.ask);
    },
  );
  test('connection grants expire on disconnect and global disable', () {
    final registry = ToolRegistry(() {});
    const spec = ToolSpec.remote;
    expect(ToolSpec.byId('other'), isNull);
    expect(registry.access(spec, 'A'), Access.ask);
    registry.set(spec, 'A', Access.session);
    expect(registry.access(spec, 'B'), Access.ask);
    expect(registry.access(spec, 'A'), Access.session);
    registry.retainConnections(['B']);
    expect(registry.access(spec, 'A'), Access.ask);
    registry.set(spec, 'A', Access.session);
    registry.set(spec, 'B', Access.deny);
    registry.set(spec, '', Access.deny);
    expect(registry.access(spec, 'A'), Access.deny);
    registry.set(spec, '', Access.ask);
    expect(registry.access(spec, 'A'), Access.ask);
    expect(registry.access(spec, 'B'), Access.deny);
    expect(
      () => registry.set(ToolSpec.devices, '', Access.session),
      throwsArgumentError,
    );
  });

  test('a local device snapshot cannot be sent as a peer command', () {
    final registry = ToolRegistry(() {});
    final ids = ['00000000AA'];
    expect(registry.route('', ids)['local_devices'], ids);
    expect(() => registry.route('remote', ids), throwsStateError);
    registry.set(ToolSpec.devices, '', Access.deny);
    expect(() => registry.route('', ids), throwsStateError);
  });

  test(
    'a shared service retains its credential until its last model is removed',
    () async {
      final book = Conversations();
      addTearDown(book.dispose);
      final a = Profile('Alpha', 'https://example.org/v1', 'one');
      final b = Profile('Beta', a.url, 'two', providerId: a.providerId);
      await book.put(a, 'test-value');
      await book.put(b, '');
      expect(await book.token(b), 'test-value');
      expect(book.defaultId, a.id);
      final invalid = Profile(
        'Other',
        'https://example.net/v1',
        'one',
        providerId: a.providerId,
      );
      await expectLater(book.put(invalid, ''), throwsStateError);
      await book.deleteProfile(book.find(a.id)!);
      expect(await book.token(b), 'test-value');
      await book.deleteProfile(b);
      expect(await book.token(b), isNull);
    },
  );

  test(
    'editing a past question preserves every branch and prompt boundary',
    () {
      final t = Topic();
      Turn entry(String s) => Turn(s, '')
        ..status = 'complete'
        ..answer = 'a$s';
      final first = entry('1'), second = entry('2'), third = entry('3');
      t
        ..append(first)
        ..append(second)
        ..append(third);
      expect(t.history(before: second), [
        ['1', 'a1'],
      ]);
      final redo = entry('2b'), child = entry('3b');
      t
        ..append(redo, replacing: second)
        ..append(child);
      expect(t.history(limit: 2), [
        ['2b', 'a2b'],
        ['3b', 'a3b'],
      ]);
      t.selectVersion(redo, second);
      expect(t.messages, [first, second, third]);
      t.selectVersion(second, redo);
      expect(t.messages, [first, redo, child]);
    },
  );
}
