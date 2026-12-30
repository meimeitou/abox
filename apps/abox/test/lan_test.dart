import 'package:abox/clipboard.dart';
import 'package:abox/devices.dart';
import 'package:abox/lan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Peer peer({bool trusted = false, bool nearby = true, bool connected = false}) =>
    Peer({
      'id': '01' * 32,
      'code': '0123456789ABCDEF01234567',
      'trusted': trusted,
      'nearby': nearby,
      'connected': connected,
    });

void main() {
  test('sensitive clips require additional consent', () {
    for (final text in [
      '123456',
      '验证码 390224',
      'Bearer abc',
      '-----BEGIN PRIVATE KEY-----',
      'password=abc',
    ]) {
      expect(sensitiveText(text), isTrue);
    }
    expect(sensitiveText('普通文字 📋'), isFalse);
    expect(peer().clipboard, 'ask');
  });
  test('transfer rates distinguish binary bytes and decimal network bits', () {
    final data = <String, dynamic>{
      'id': '01' * 32,
      'peer': '02' * 32,
      'name': 'test.bin',
      'incoming': true,
      'size': 1048576,
      'done': 750000,
      'status': 'transferring',
    };
    expect(Transfer(data).protocol, 0);
    data.addAll({'protocol': 3, 'bytes_per_sec': 375000, 'elapsed_ms': 2000});
    expect(transferRate(Transfer(data)), '接收 366.2 KiB/s · 3.00 Mbps · ABF3');
    data.addAll({'incoming': false, 'status': 'complete', 'done': 1048576});
    expect(transferRate(Transfer(data)), contains('平均发送'));
    expect(transferRate(Transfer(data)), contains('2.00 秒'));
  });

  test('nearby, trusted and connected states are distinct', () {
    expect(peer().status, contains('未配对'));
    expect(peer(trusted: true).status, contains('等待'));
    expect(peer(trusted: true, nearby: false).status, contains('离线'));
    expect(peer(trusted: true, connected: true).status, contains('已连接'));
  });

  testWidgets('pairing requires a visible code and explicit approval', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PairDialog(peer: peer())),
      ),
    );
    expect(find.text('0123 4567 89AB\nCDEF 0123 4567'), findsOneWidget);
    expect(find.text('一致，信任此设备'), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);
  });

  testWidgets('forget warns that reconnect will stop', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PairDialog(peer: peer(trusted: true))),
      ),
    );
    expect(find.textContaining('不再自动重连'), findsOneWidget);
    expect(find.text('删除设备'), findsOneWidget);
    expect(find.textContaining('已收文件和历史记录会保留'), findsOneWidget);
    expect(find.text('一致，信任此设备'), findsNothing);
  });
}
