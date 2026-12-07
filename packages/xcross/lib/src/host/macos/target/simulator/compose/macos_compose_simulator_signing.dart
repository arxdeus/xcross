// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/compose/compose_simulator_signing.dart';

@internal
final class MacOSComposeSimulatorSigning<T extends MacOSHostInterface>
    implements ComposeSimulatorSigning<T> {
  const MacOSComposeSimulatorSigning(this.runner);
  final ProcessRunner<T> runner;
  @override
  T get host => runner.host;
  @override
  Future<void> signBundle(String appPath) async {
    final frameworks = runner.host.fileSystem.directory(
      p.join(appPath, 'Frameworks'),
    );
    if (frameworks.existsSync()) {
      // Every framework and every loose dylib (the Swift back-deployment
      // libraries Xcode embeds as `Frameworks/libswift*.dylib`).
      final entries = frameworks.listSync()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final entry in entries) {
        if (entry is Directory ||
            (entry is File && entry.path.endsWith('.dylib'))) {
          await _sign(entry.path);
        }
      }
    }
    await _sign(appPath);
  }

  Future<void> _sign(String path) => runner.runTool('/usr/bin/codesign', [
    '--force',
    '--sign',
    '-',
    '--timestamp=none',
    path,
  ]);
}
