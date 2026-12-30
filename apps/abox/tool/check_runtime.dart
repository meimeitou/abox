import 'dart:io';

/// Lightweight structural checks to run alongside the runtime behavior tests.
void main() {
  final root = File.fromUri(Platform.script).parent.parent;
  final listeners = <String>[];
  final testOnly = RegExp(
    r'\b(qaDriver|qadriver|qaHold|qaExpire|qaDeny|qaClose|qaOpen|p35qa)\b',
    caseSensitive: false,
  );
  for (final path in [
    'lib',
    'android/app/src/main',
    'ios/Runner',
    'macos/Runner',
  ]) {
    for (final file in Directory(
      '${root.path}/$path',
    ).listSync(recursive: true, followLinks: false).whereType<File>()) {
      if (!RegExp(r'\.(dart|swift|kt)$').hasMatch(file.path)) continue;
      final text = file.readAsStringSync();
      if (testOnly.hasMatch(text)) {
        throw StateError('Test hook in ${file.path}');
      }
      if (path != 'lib') continue;
      final name = file.uri.pathSegments.last;
      for (final _ in RegExp(r'\.listenEvents\s*\(').allMatches(text)) {
        listeners.add(name);
      }
      if (const {
            'file_batch.dart',
            'task_lane.dart',
            'request_broker.dart',
            'file_tasks.dart',
            'automation.dart',
            'recovery.dart',
            'orchestration.dart',
          }.contains(name) &&
          RegExp(
            r'\b(BuildContext|showDialog|Navigator|showModalBottomSheet)\b|package:material_ui/',
          ).hasMatch(text)) {
        throw StateError('UI dependency in $name');
      }
      if (name == 'directories.dart' &&
          RegExp(
            r'''['"](task_pages|automation_page|task_center|chain_editor|flow_editor)\.dart''',
          ).hasMatch(text)) {
        throw StateError('Task UI must depend on the service in one direction');
      }
    }
  }
  if (listeners.length != 1 || listeners.single != 'connection_runtime.dart') {
    throw StateError('Unexpected event listeners $listeners');
  }
  stdout.writeln('Runtime boundaries OK');
}
