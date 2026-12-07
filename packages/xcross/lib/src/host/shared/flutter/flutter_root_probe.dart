// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';

const _probeTimeout = Duration(minutes: 2);

@internal
Future<String> flutterRootFromExecutable<T extends PlatformHostInterface>(
  String executable,
  ProcessRunner<T> runner,
) async {
  final p = runner.host.paths.context;
  String resolved;
  try {
    resolved = runner.host.fileSystem
        .file(executable)
        .resolveSymbolicLinksSync();
  } on Object {
    resolved = executable;
  }
  final candidate = p.dirname(p.dirname(resolved));
  if (_looksLikeFlutterRoot(runner.host, candidate)) return candidate;
  try {
    final result = await runner.run(executable, const [
      '--version',
      '--machine',
    ], timeout: _probeTimeout);
    if (result.exitCode == 0) {
      final root = parseFlutterRoot(result.stdout);
      if (root != null &&
          runner.host.fileSystem.directory(p.join(root, 'bin')).existsSync()) {
        return root;
      }
    }
  } on Object {
    return candidate;
  }
  return candidate;
}

@internal
String? parseFlutterRoot(String output) {
  final end = output.lastIndexOf('}');
  if (end < 0) return null;
  for (
    var start = output.indexOf('{');
    start >= 0 && start < end;
    start = output.indexOf('{', start + 1)
  ) {
    try {
      final Object? decoded = jsonDecode(output.substring(start, end + 1));
      if (decoded case {
        'flutterRoot': final String root,
      } when root.isNotEmpty) {
        return root;
      }
    } on FormatException {
      continue;
    }
  }
  return null;
}

bool _looksLikeFlutterRoot(PlatformHostInterface host, String root) {
  final p = host.paths.context;
  return host.fileSystem
          .directory(p.join(root, 'bin', 'internal'))
          .existsSync() ||
      host.fileSystem.directory(p.join(root, 'bin', 'cache')).existsSync();
}
