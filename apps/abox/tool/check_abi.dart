import 'dart:io';

import 'package:abox/core.dart';

void main(List<String> args) {
  final version = readAbiVersion(args.single);
  if (version != expectedAbiVersion) {
    throw StateError('Unexpected ABI: $version');
  }
  stdout.writeln('Dart → Rust: ABI v$version');
}
