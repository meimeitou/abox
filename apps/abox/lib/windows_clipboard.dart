import 'dart:ffi';

import 'package:flutter/services.dart';

import 'lan.dart' show windowsForeground;

/// Same contract as the mobile and macOS clipboard channels. Windows only
/// allows access while our window owns the foreground.
class WindowsClipboard extends MethodChannel {
  const WindowsClipboard() : super('abox/clipboard');
  static final _user = DynamicLibrary.open('user32.dll');
  static final _version = _user
      .lookupFunction<Uint32 Function(), int Function()>(
        'GetClipboardSequenceNumber',
      );
  static final _foreground = _user
      .lookupFunction<IntPtr Function(), int Function()>('GetForegroundWindow');
  static final _open = _user
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'OpenClipboard',
      );
  static final _close = _user.lookupFunction<Int32 Function(), int Function()>(
    'CloseClipboard',
  );
  static final _empty = _user.lookupFunction<Int32 Function(), int Function()>(
    'EmptyClipboard',
  );
  static final _put = _user
      .lookupFunction<IntPtr Function(Uint32, IntPtr), int Function(int, int)>(
        'SetClipboardData',
      );
  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _alloc = _kernel
      .lookupFunction<IntPtr Function(Uint32, UintPtr), int Function(int, int)>(
        'GlobalAlloc',
      );
  static final _lock = _kernel
      .lookupFunction<
        Pointer<Uint16> Function(IntPtr),
        Pointer<Uint16> Function(int)
      >('GlobalLock');
  static final _unlock = _kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'GlobalUnlock',
      );
  static final _free = _kernel
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GlobalFree');

  static bool _write(String text, int version) {
    if (text.contains('\x00') || text.length > 65536 || version == 0) {
      return false;
    }
    final window = _foreground();
    if (!windowsForeground() || window == 0 || _open(window) == 0) return false;
    var handle = 0;
    try {
      // Check under the clipboard lock, before replacing another app's data.
      if (_version() != version ||
          window != _foreground() ||
          !windowsForeground()) {
        return false;
      }
      handle = _alloc(2, (text.length + 1) * 2); // GMEM_MOVEABLE
      if (handle == 0) return false;
      final dest = _lock(handle);
      if (dest == nullptr) return false;
      try {
        dest.asTypedList(text.length + 1)
          ..setAll(0, text.codeUnits)
          ..[text.length] = 0;
      } finally {
        _unlock(handle);
      }
      if (_empty() == 0 || _put(13, handle) == 0) {
        return false; // CF_UNICODETEXT
      }
      handle = 0; // Windows owns the allocation now.
      return true;
    } finally {
      if (handle != 0) _free(handle);
      _close();
    }
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    final ready = windowsForeground();
    final version = _version();
    switch (method) {
      case 'state':
        return {'ready': ready, 'locked': !ready, 'version': version} as T;
      case 'read':
        if (!ready) return {'status': 'locked'} as T;
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
        if (!windowsForeground() || _version() != version) {
          return {'status': 'denied'} as T;
        }
        return (text == null || text.isEmpty
                ? {'status': 'empty'}
                : {'status': 'text', 'text': text})
            as T;
      case 'write':
        return (ready &&
                _write(
                  arguments['text'] as String,
                  arguments['version'] as int,
                ))
            as T;
      default:
        throw MissingPluginException(method);
    }
  }
}
