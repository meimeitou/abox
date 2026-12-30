import 'package:abox/assist_router.dart';
import 'package:abox/directories.dart';
import 'package:flutter_test/flutter_test.dart';

import 'assist_router_test.dart' show device;

void main() {
  test(
    'preferences resolve generic phones, never names, missing ids or all',
    () {
      final a = device('Android', '办公机'),
          i = device('iOS', '移动端'),
          mac = device('macOS', '办公电脑');
      final devices = [i, a, mac];
      expect(choosePeers('我的手机', devices, preferred: a.id).options, [a]);
      expect(choosePeers('另外一台手机', devices, selected: a.id).options, [i]);
      expect(choosePeers('iPhone 设备信息', devices, preferred: a.id).options, [i]);
      expect(choosePeers('所有手机', devices, preferred: a.id).options, [i, a]);
      expect(
        choosePeers('@abcd 设备信息', devices, preferred: a.id).options,
        isEmpty,
      );
      expect(
        choosePeers('它的剪贴板', devices, selected: i.id, preferred: a.id).options,
        [i],
      );
    },
  );
  test('remaining selection excludes delivered identities, preserves order and checks revisions', () {
    final rows = [
      for (int n = 1; n <= 5; n++)
        <String, dynamic>{
          'peer': 'a',
          'path': 'p$n.txt',
          'size': 42,
          'hash': 'v$n',
        },
    ];
    final first = referencedRows('把前两份', rows);
    expect(first, rows.take(2));
    expect(() => referencedRows('前七个', rows), throwsA(isA<String>()));
    const rest = '剩下的保存到这台电脑';
    expect(classifyAsk(rest, hasList: true), AskKind.files);
    expect(exactFileReference(rest), isTrue);
    expect(exactFileReference('把第一份'), isTrue);
    expect(exactFileReference('剩下的保存到这台手机'), isTrue);
    expect(exactFileReference('把第一份删除'), isFalse);
    expect(exactFileReference('下载所有照片'), isFalse);
    expect(exactFileReference('把前两份和全部文件'), isFalse);
    expect(
      FileInstruction.parse('剩下的保存到这台手机', follow: true, transfer: false)!.steps,
      ['search', 'collect'],
    );
    expect(FileInstruction.parse(rest, follow: true, transfer: false)!.steps, [
      'search',
      'collect',
    ]);
    final search = <String, dynamic>{
      'id': 'query',
      'state': '已完成',
      'rows': rows,
    };
    final a = <String, dynamic>{
      'id': '1',
      'state': '已完成',
      'rows': first,
      'parentList': 'query',
    };
    final b = <String, dynamic>{
      'id': '2',
      'state': '已完成',
      'rows': [rows.last],
      'parentList': '1',
    };
    final pending = remainingRows(b, [search, a, b]);
    expect(pending, [rows[2], rows[3]]);
    expect(
      narrowMatches(rest, [
        {...rows[2], 'hash': 'modified'},
        rows[3],
      ], previous: pending),
      [rows[3]],
    );
    expect(() => remainingRows(b, [a]), throwsA(isA<String>()));
    expect(() => remainingRows(search, [search]), throwsA(isA<String>()));
    expect(
      () => remainingRows({...b, 'state': '已暂停'}, [search, a]),
      throwsA(isA<String>()),
    );
  });
  test('natural schedule preserves photo, day and duplicate boundaries on both ends', () {
    final f = FlowSpec.read(
      FlowSpec.parse('每天晚上10点，把我手机当天拍摄的照片备份到 Mac，已经备份的跳过').wire,
    );
    expect(f.when, '每天 22:00');
    expect(f.pipeline.unique, isTrue);
    final now = DateTime.now();
    final row = {
      'path': 'test.jpg',
      'modified': now.millisecondsSinceEpoch,
      'size': 123,
    };
    expect(f.pipeline.matches(row), isTrue);
    expect(
      f.pipeline.matches({
        ...row,
        'modified': now
            .subtract(const Duration(days: 2))
            .millisecondsSinceEpoch,
      }),
      isFalse,
    );
    expect(f.pipeline.matches({...row, 'path': 'a.txt'}), isFalse);
    final w = FlowSpec.parse('连接Wi-Fi时自动备份文档，重复的跳过');
    expect(w.trigger, 'change');
    final proposed = Pipeline.proposal('连接Wi-Fi时自动备份文档，重复的跳过', {
      'action': 'collect',
      'keyword': w.keyword,
      'trigger': 'change',
      'minute': 540,
      'limit': 100,
      'unique': false,
      'direct': false,
      'review': false,
    });
    expect(proposed.pipeline.matches(row), isFalse);
    expect(proposed.pipeline.matches({...row, 'path': 'doc.pdf'}), isTrue);
    expect(proposed.pipeline.unique, isTrue);
    expect(proposed.pipeline.blocked({'wifi': false}), isNotNull);
    expect(w.pipeline.blocked({'wifi': false}), isNotNull);
    expect(w.pipeline.matches(row), isFalse);
    expect(w.pipeline.matches({...row, 'path': 'a.pdf'}), isTrue);
    expect(
      FlowSpec.parse('充电时备份照片').pipeline.blocked({'powered': false}),
      isNotNull,
    );
    expect(FlowSpec.parse('文件新增时生成清单').trigger, 'change');
  });
}
