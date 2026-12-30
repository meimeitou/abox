import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'core.dart';

/// The unpaired chat runtime and a paired LAN session share the same wire format.
abstract interface class AgentPort {
  bool agent(Map<String, dynamic> action);
  Map<String, dynamic>? agentState();
}

class NativeAgent implements AgentPort {
  NativeAgent._(DynamicLibrary lib, String prefix, this._handle) {
    _submit = lib
        .lookupFunction<
          Bool Function(Pointer<Void>, Pointer<Uint8>, Size),
          bool Function(Pointer<Void>, Pointer<Uint8>, int)
        >('${prefix}_command');
    _read = lib
        .lookupFunction<
          Pointer<Utf8> Function(Pointer<Void>),
          Pointer<Utf8> Function(Pointer<Void>)
        >('${prefix}_state');
    _free = lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('abox_string_free');
  }

  static NativeAgent? remote(DynamicLibrary lib, Pointer<Void> handle) =>
      lib.providesSymbol('abox_agent_command') &&
          lib.providesSymbol('abox_agent_state')
      ? NativeAgent._(lib, 'abox_agent', handle)
      : null;

  static NativeAgent open() {
    final lib = DynamicLibrary.open(libraryPath);
    final create = lib
        .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
          'abox_chat_open',
        );
    final close = lib
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('abox_chat_close');
    final handle = create();
    if (handle == nullptr) throw StateError('无法启动对话');
    try {
      return NativeAgent._(lib, 'abox_chat', handle).._close = close;
    } catch (_) {
      close(handle);
      rethrow;
    }
  }

  Pointer<Void> _handle;
  late final bool Function(Pointer<Void>, Pointer<Uint8>, int) _submit;
  late final Pointer<Utf8> Function(Pointer<Void>) _read;
  late final void Function(Pointer<Utf8>) _free;
  void Function(Pointer<Void>)? _close;

  @override
  bool agent(Map<String, dynamic> action) {
    if (_handle == nullptr) return false;
    final bytes = utf8.encode(jsonEncode(action));
    return using((arena) {
      final data = arena<Uint8>(bytes.length);
      final buffer = data.asTypedList(bytes.length)..setAll(0, bytes);
      try {
        return _submit(_handle, data, bytes.length);
      } finally {
        buffer.fillRange(0, buffer.length, 0);
      }
    });
  }

  @override
  Map<String, dynamic>? agentState() {
    if (_handle == nullptr) return null;
    final ptr = _read(_handle);
    if (ptr == nullptr) return null;
    try {
      return jsonDecode(ptr.toDartString()) as Map<String, dynamic>;
    } finally {
      _free(ptr);
    }
  }

  void close() {
    if (_handle == nullptr) return;
    _close?.call(_handle);
    _handle = nullptr;
  }
}
