import 'package:abox/assist_router.dart';
import 'package:abox/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 5, 12, 19);
  final rows = [
    for (int i = 0; i < 4; i++)
      <String, dynamic>{
        'peer': 'a',
        'hash': 'hash$i',
        'size': i * 100 * 1024 * 1024,
        'path': ['a.jpg', 'b.png', 'c.MOV', 'd.txt'][i],
        'modified': now.subtract(Duration(days: i * 3)).millisecondsSinceEpoch,
      },
  ];
  test('ordered references bind to a snapshot, not a new scan', () {
    expect(referencedRows('第二个和最后一个', rows), [rows[1], rows[3]]);
    expect(referencedRows('第3个和第二个和第三个', rows), [rows[2], rows[1]]);
    expect(() => referencedRows('第零个', rows), throwsA(isA<String>()));
    expect(() => referencedRows('第5个', rows), throwsA(isA<String>()));
    final chosen = referencedRows('第一项', rows);
    expect(
      narrowMatches('下载这些', [
        {...rows.first, 'hash': 'changed'},
      ], previous: chosen),
      isEmpty,
    );
  });
  test('natural language direct transfer and chained filters', () {
    expect(classifyAsk('把第二个和第三个发送到 iPhone', hasList: true), AskKind.files);
    expect(classifyAsk('如何从电脑发送到手机'), AskKind.chat);
    expect(classifyAsk('最近一周修改的', hasList: true), AskKind.files);
    expect(narrowMatches('最近一周大于100 MiB的图片和视频', rows, now: now), [rows[2]]);
    expect(narrowMatches('至少100MB，不超过200MB', rows), [rows[1], rows[2]]);
    expect(narrowMatches('近两天', rows, now: now), [rows[0]]);
  });
  test('scope binds root, operation, requester and recipient and respects revocation', () {
    final a = 'a' * 64, b = 'b' * 64, c = 'c' * 64, root = 'd' * 32;
    final tools = ToolRegistry(() {});
    tools.sync({a: 'one', b: 'two'});
    final key = 'scope/$root/forward/$a/$b';
    tools.remember(key, false);
    expect(tools.permits(key), isTrue);
    expect(tools.permits(key.replaceFirst(a, c)), isFalse);
    expect(tools.permits(key.replaceFirst(root, 'e' * 32)), isFalse);
    expect(
      () => tools.remember('scope/$root/trash/-/$b', true),
      throwsA(isA<String>()),
    );
    tools.sync({a: 'three', b: 'two'});
    expect(tools.permits(key), isFalse);
    tools.remember(key, true);
    tools.sync({});
    expect(tools.permits(key), isTrue);
    final before = tools.fileRevision(b);
    tools.forgetScope(key);
    expect(tools.fileRevision(b), isNot(before));
    expect(tools.permits(key), isFalse);
    tools.remember(key, true);
    tools.revokeDevice(a);
    expect(tools.permits(key), isFalse);
  });
}
