// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/flutter/flutter_root_probe.dart';
import 'package:xcross/src/host/windows/flutter/windows_flutter_sdk_policy.dart';

import '../flutter_test_log.dart';

void main() {
  test(
    'Windows shim SDK strategy reads flutterRoot from the shimmed executable',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross_windows_shim_');
      addTearDown(() => root.deleteSync(recursive: true));
      final sdk = Directory(p.join(root.path, 'selected-sdk'))..createSync();
      Directory(
        p.join(sdk.path, 'bin', 'internal'),
      ).createSync(recursive: true);
      Directory(p.join(root.path, 'shims')).createSync();
      final shim = File(p.join(root.path, 'shims', 'flutter.bat'))
        ..writeAsStringSync(
          "#!/bin/sh\nprintf '%s\\n' '{\"flutterRoot\": \"${sdk.path}\"}'\n",
        );
      final native = LinuxHost(
        currentDirectory: root.path,
        temporaryDirectory: root.path,
      );
      native.fileSystem.makeExecutable(shim.path);
      final host = WindowsHost(
        paths: native.paths,
        fileSystem: native.fileSystem,
        processes: native.processes,
      );
      final runner = ProcessRunner(
        host,
        log: testFlutterLog(),
        stdinStream: const Stream<List<int>>.empty(),
        stdoutSink: stdout,
        stderrSink: stderr,
        configuration: ProcessConfiguration(
          normalizedTools: const {},
          effectiveChildEnvironment: const {},
        ),
      );
      final policy = WindowsFlutterSdkPolicy<WindowsHost>();
      expect(await policy.rootFromExecutable(shim.path, runner), sdk.path);
      expect(
        await policy.rootFromExecutable(
          p.join(sdk.path, 'bin', 'flutter.bat'),
          runner,
        ),
        sdk.path,
      );
    },
  );

  test('parseFlutterRoot skips banners and stray braces', () {
    expect(
      parseFlutterRoot(
        'Woah! {upgrade available}\nDownloading Dart SDK...\n'
        '{\n  "flutterRoot": "/sdk/flutter",\n  "channel": "stable"\n}\n',
      ),
      '/sdk/flutter',
    );
    expect(parseFlutterRoot('no json here'), isNull);
    expect(parseFlutterRoot('{"channel": "stable"}'), isNull);
  });

  test(
    'symlinked flutter executable resolves to its SDK without probing',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross_flutter_link_');
      addTearDown(() => root.deleteSync(recursive: true));
      final sdk = Directory(p.join(root.path, 'sdk'))..createSync();
      Directory(
        p.join(sdk.path, 'bin', 'internal'),
      ).createSync(recursive: true);
      final real = File(p.join(sdk.path, 'bin', 'flutter'))
        ..writeAsStringSync('#!/bin/sh\nexit 1\n');
      Directory(p.join(root.path, 'usr', 'bin')).createSync(recursive: true);
      final link = Link(p.join(root.path, 'usr', 'bin', 'flutter'))
        ..createSync(real.path);
      final host = LinuxHost(
        currentDirectory: root.path,
        temporaryDirectory: root.path,
      );
      final runner = ProcessRunner(
        host,
        log: testFlutterLog(),
        stdinStream: const Stream<List<int>>.empty(),
        stdoutSink: stdout,
        stderrSink: stderr,
        configuration: ProcessConfiguration(
          normalizedTools: const {},
          effectiveChildEnvironment: const {},
        ),
      );
      expect(
        await flutterRootFromExecutable(link.path, runner),
        sdk.resolveSymbolicLinksSync(),
      );
    },
  );
}
