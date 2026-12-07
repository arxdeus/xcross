// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

@internal
String normalizeWindowsExecutableExtension(String path) =>
    const WindowsExecutable().normalize(path);

@internal
final class WindowsExecutable {
  const WindowsExecutable();

  String normalize(String path) {
    if (p.windows.extension(path).toLowerCase() != '.exe') return path;
    return '${p.windows.withoutExtension(path)}.exe';
  }

  bool acceptDartLauncher(String path) => const {
    'dart.exe',
    'dart.bat',
    'dart.cmd',
  }.contains(p.windows.basename(path).toLowerCase());
}
