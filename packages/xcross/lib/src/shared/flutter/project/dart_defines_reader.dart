// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/errors.dart';

@internal
final class DartDefinesReader {
  DartDefinesReader(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Merge dart-define sources into ordered `KEY=VALUE` strings.
  ///
  /// ORDER MATTERS: file entries come first and explicit `--dart-define`
  /// entries last, so the explicit ones win when frontend_server resolves
  /// duplicate keys (last-wins). De-duplicating or sorting this list would
  /// invert which value the app sees.
  Future<List<String>> mergeDartDefines(
    List<String> fromFiles,
    List<String> explicit,
  ) async => [
    for (final path in fromFiles) ...await _readDefineFile(path),
    ...explicit,
  ];

  /// Parse a `--dart-define-from-file` source (`.json` object or `.env`-style
  /// `KEY=VALUE` lines) into `KEY=VALUE` strings.
  Future<List<String>> _readDefineFile(String path) async {
    final file = fileSystem.file(path);
    if (!file.existsSync()) {
      throw FlutterBuildError('--dart-define-from-file: file not found: $path');
    }
    final content = await file.readAsString();
    final isJson =
        paths.extension(path) == '.json' || content.trimLeft().startsWith('{');
    return isJson ? _parseJson(path, content) : _parseEnv(content);
  }

  static List<String> _parseJson(String path, String content) {
    final decoded = jsonDecode(content);
    if (decoded is! Map) {
      throw FlutterBuildError(
        '--dart-define-from-file: $path is not a JSON object',
      );
    }
    // Dart's default toString keeps JSON true/1/1.5 as bare tokens;
    // jsonEncode here would quote strings and change every emitted define.
    return [for (final e in decoded.entries) '${e.key}=${e.value}'];
  }

  /// `.env` style: `KEY=VALUE` lines, ignoring blanks and `#` comments. The
  /// whole line is kept verbatim (never re-joined around `=`) so values
  /// containing `=` — base64, URLs, JWTs — survive byte-exact.
  static List<String> _parseEnv(String content) => [
    for (final raw in const LineSplitter().convert(content))
      if (raw.trim() case final line
          when line.isNotEmpty && !line.startsWith('#') && line.contains('='))
        line,
  ];
}
