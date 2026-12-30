import 'package:abox/assist_router.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';

Peer device(
  String platform,
  String name, {
  bool trusted = true,
  bool online = true,
}) =>
    Peer({
        'id': platform * 10,
        'code': 'c',
        'trusted': trusted,
        'nearby': online,
        'connected': online,
      })
      ..alias = name
      ..info = DeviceInfo('device-$name', platform, '1', '1');
void main() {
  final a = device('Android', '小米'),
      i = device('iOS', '小米的手机'),
      m = device('macOS', '书房', online: false);
  final list = [i, m, a, device('Android', '访客', trusted: false)];
  test('device names, offline cache, collision and explicit addressing', () {
    addTearDown(DeviceNames.clear);
    Peer peer(String id) =>
        Peer({
            'id': id.padRight(64, 'b'),
            'code': 'c',
            'connected': true,
            'trusted': true,
            'nearby': true,
          })
          ..alias = '工作手机、测试机'
          ..info = const DeviceInfo('Pixel 8', 'Android', '16', '1');
    final x = peer('b142a'), y = peer('b142c');
    final peers = [x, y];
    DeviceNames.update('e' * 64, peers, {});
    expect(x.cardName, '工作手机 · B142A');
    expect(y.displayName, '工作手机 · B142C');
    expect(choosePeers('搜索工作手机的文件', peers).ask, isTrue);
    expect(choosePeers('搜索 @B142 文件', peers).ask, isTrue);
    expect(choosePeers('搜索 @工作手机 · B142C 文件', peers).options, [y]);
    expect(choosePeers('获取 @C123 剪贴板', peers, selected: x.id).options, isEmpty);
    expect(choosePeers('获取这台手机的剪贴板', peers, selected: x.id).options, [x]);
    expect(choosePeers('获取它的剪贴板', peers, selected: 'missing').options, isEmpty);
    x.alias = '随身手机';
    DeviceNames.models[x.id] = x.modelName;
    DeviceNames.update('', peers, {});
    expect(DeviceNames.present('@${x.label}', mentions: true), '@随身手机 · B142A');
    expect(choosePeers('测试机在线吗', peers).options, [y]);
    x.alias = null;
    x.info = null;
    expect(x.cardName, 'Pixel 8 · B142A');
    expect(
      DeviceNames.model(
        const DeviceInfo('Android SDK built for arm64', 'Android', '16', '1'),
      ),
      'Android 模拟器',
    );
  });
  test('offline, ambiguous and explicit names', () {
    expect(choosePeers('在小米的手机搜索文件', list).options, [i]);
    expect(choosePeers('电脑在线吗', list).options, [m]);
    expect(choosePeers('获取手机剪贴板', list).ask, isTrue);
    expect(choosePeers('搜索所有设备上的文件', list).options, [i, a]);
    expect(choosePeers('搜索所有设备上的文件', list).ask, isFalse);
    expect(choosePeers('查找安卓的文件', [m, i]).options, isEmpty);
    expect(choosePeers('查找安卓的文件名包含 Mac 的文件', list).options, [a]);
  });
  test('ordinary chat stays out of file operations', () {
    expect(classifyAsk('如何搜索电脑文件'), AskKind.chat);
    expect(classifyAsk('搜索所有设备上文件名包含 P22 的文件'), AskKind.files);
    expect(classifyAsk('只要 PDF', hasList: true), AskKind.files);
    expect(classifyAsk('只要两句话'), AskKind.chat);
    expect(classifyAsk('我的电脑在线吗'), AskKind.devices);
    expect(classifyAsk('获取手机剪贴板'), AskKind.clipboard);
  });
  for (final request in [
    '@65DBDEBE7A 设备信息',
    '@iPhone 18 Pro · 65DB 设备信息',
    '查看已经连接的设备',
    '设备信息',
    '查看已连接设备',
    '目前在线的设备有哪些？',
    '请列出当前连接的设备',
    '查看 @65DB 的系统版本',
    '获取这台设备的详细信息',
    '有多少台设备在线？',
  ]) {
    test('device query routes to ABox: $request', () {
      expect(classifyAsk(request), AskKind.devices);
    });
  }
  test(
    'device terms in help requests and file names do not run the device tool',
    () {
      expect(classifyAsk('怎么获取设备信息？'), AskKind.chat);
      expect(classifyAsk('解释设备列表的用途'), AskKind.chat);
      expect(classifyAsk('> @65DB 设备信息'), AskKind.chat);
      expect(classifyAsk('搜索文件名包含 设备信息'), AskKind.files);
      expect(classifyAsk('列出在线设备上的文件'), AskKind.files);
      expect(classifyAsk('获取已连接设备的剪贴板'), AskKind.clipboard);
    },
  );
  test('scope intersection rejects changed versions and new matches', () {
    final now = DateTime(2026, 1, 1, 8);
    final item = <String, dynamic>{
      'peer': 'a',
      'path': 'x.PDF',
      'size': 1,
      'hash': 'old',
      'modified': DateTime(2025, 12, 31, 23).millisecondsSinceEpoch,
    };
    final all = [
      item,
      {...item, 'hash': 'new'},
      {...item, 'peer': 'b'},
      {...item, 'path': 'y.pdf'},
      {...item, 'size': 2},
    ];
    expect(narrowMatches('只要昨天的 PDF', all, previous: [item], now: now), [item]);
    expect(narrowMatches('只要今天的 PDF', all, now: now), isEmpty);
    expect(narrowMatches('只要 txt', all), isEmpty);
    expect(narrowMatches('继续下载', all, previous: []), isEmpty);
  });
}
