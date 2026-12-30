import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactory, databaseFactoryFfi;

import 'input_fields.dart';

import 'core.dart';
import 'devices.dart';
import 'connection_runtime.dart';
import 'conversations.dart';

void main() {
  if (Platform.isWindows) databaseFactory = databaseFactoryFfi;
  runApp(const AboxApp());
}

class AboxApp extends StatefulWidget {
  const AboxApp({super.key});

  @override
  State<AboxApp> createState() => _AppState();
}

class _AppState extends State<AboxApp> {
  ThemeMode mode = ThemeMode.system;
  ThemeData theme(bool dark) {
    final colors =
        ColorScheme.fromSeed(
          seedColor: const Color(0xff006a64),
          brightness: dark ? Brightness.dark : Brightness.light,
        ).copyWith(
          primary: Color(dark ? 0xff81d9cb : 0xff006a64),
          surface: Color(dark ? 0xff1a1d21 : 0xffffffff),
          surfaceContainerLow: Color(dark ? 0xff212529 : 0xfff5f7f7),
          surfaceContainer: Color(dark ? 0xff2c3237 : 0xffedf0f0),
          outlineVariant: Color(dark ? 0xff3e484b : 0xffe5e9e9),
          primaryContainer: Color(dark ? 0xff21443f : 0xffe0f2ef),
        );
    return ThemeData(
      colorScheme: colors,
      inputDecorationTheme: inputTheme(colors),
      scaffoldBackgroundColor: colors.surface,
      dividerColor: colors.outlineVariant,
      cardTheme: CardThemeData(
        color: colors.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.outlineVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'ABox',
    debugShowCheckedModeBanner: false,
    theme: theme(false),
    darkTheme: theme(true),
    themeMode: mode,
    home: CorePage(
      onTheme: (dark) =>
          setState(() => mode = dark ? ThemeMode.dark : ThemeMode.light),
    ),
  );
}

class CorePage extends StatefulWidget {
  const CorePage({super.key, required this.onTheme});
  final ValueChanged<bool> onTheme;

  @override
  State<CorePage> createState() => _CorePageState();
}

class _CorePageState extends State<CorePage> {
  final runtime = ConnectionRuntime(Conversations());
  late final String status = _load();

  @override
  void dispose() {
    runtime.stop();
    runtime.book.dispose();
    super.dispose();
  }

  String _load() {
    if (libraryPath.isEmpty) return '未连接 · 未指定 ABOX_LIB';
    try {
      final version = readAbiVersion(libraryPath);
      return version == expectedAbiVersion
          ? '已加载 · ABI v$version'
          : '不兼容 · ABI v$version';
    } on ArgumentError {
      return '加载失败 · 请检查动态库路径和导出符号';
    }
  }

  @override
  Widget build(BuildContext context) => Devices(
    runtime: runtime,
    enabled: status == '已加载 · ABI v$expectedAbiVersion',
    coreStatus: status,
    onTheme: widget.onTheme,
  );
}
