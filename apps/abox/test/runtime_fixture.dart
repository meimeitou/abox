import 'package:abox/clipboard.dart';
import 'package:abox/connection_runtime.dart';
import 'package:abox/directories.dart' show DirectoryService;
import 'package:abox/lan.dart';
import 'package:flutter/widgets.dart';

ClipboardController testClipboard(
  Lan lan,
  BuildContext context,
  VoidCallback changed,
  void Function(String) message,
  ClipSync sync,
) {
  final service = DirectoryService(lan, sync.book, context);
  final controller = ClipboardController(
    service,
    context,
    changed,
    message,
    sync,
  );
  bindDeviceEvents(service, controller);
  return controller;
}
