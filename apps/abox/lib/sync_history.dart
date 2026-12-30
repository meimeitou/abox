import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'core.dart' show libraryPath;

// Only a local worker can run a history job. No LAN handle crosses isolates.
Future<bool> updateHistory(Map<String, dynamic> job) => Isolate.run(() {
  final run = DynamicLibrary.open(libraryPath)
      .lookupFunction<
        Bool Function(Pointer<Utf8>),
        bool Function(Pointer<Utf8>)
      >('abox_sync_history');
  return using((arena) => run(jsonEncode(job).toNativeUtf8(allocator: arena)));
});
