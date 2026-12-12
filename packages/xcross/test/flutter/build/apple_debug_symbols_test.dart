// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:darwin_sdk_kit/host/windows/windows_darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/apple_debug_symbols.dart';

import '../flutter_test_log.dart';
import 'support/native_flutter_fixtures.dart';

void main() {
  const diagnostics = {
    'missing': 'dsymutil not found',
    'crashing': 'crashed (0xC000001D STATUS_ILLEGAL_INSTRUCTION)',
  };
  for (final testCase in diagnostics.entries) {
    final label = testCase.key;
    test('Windows: $label dsymutil warns once and skips dSYMs', () async {
      final temp = Directory.systemTemp.createTempSync('xcross_windows_dsym_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final swiftBin = Directory(p.join(temp.path, 'Swift', 'bin'))
        ..createSync(recursive: true);
      final llvmBin = Directory(p.join(temp.path, 'LLVM', 'bin'))
        ..createSync(recursive: true);
      File(p.join(llvmBin.path, 'clang.exe')).createSync();
      final dsymutil = p.join(swiftBin.path, 'dsymutil.exe');
      if (label == 'crashing') File(dsymutil).createSync();
      final processes = DsymutilTestProcesses(dsymutil);
      final host = WindowsHost(
        paths: WindowsFixturePaths(),
        processes: processes,
        environment: {
          'PATH': swiftBin.path,
          'PATHEXT': '.exe',
          'ProgramFiles': temp.path,
        },
      );
      final output = RecordingFlutterLogOutput();
      final runner = ProcessRunner(
        host,
        log: Log(output: output),
        stdinStream: const Stream.empty(),
        stdoutSink: stdout,
        stderrSink: stderr,
      );
      final symbols = AppleDebugSymbols(
        runner: runner,
        toolchain: DarwinToolchainResolver(
          runner,
          WindowsDarwinToolchainLocations(host),
        ),
      );
      final binary = File(p.join(temp.path, 'App'))..writeAsStringSync('app');
      final dsym = Directory(p.join(temp.path, 'App.framework.dSYM'))
        ..createSync();
      expect(await symbols.extract(binary.path, dsym.path), isFalse);
      expect(await symbols.extract(binary.path, dsym.path), isFalse);
      expect(dsym.existsSync(), isFalse);
      expect(binary.readAsStringSync(), 'app');
      expect(processes.starts, label == 'crashing' ? 2 : 0);
      expect(output.errors, hasLength(1));
      expect(
        output.errors.single,
        allOf(
          contains(testCase.value),
          contains('App.framework.dSYM'),
          contains('The app build continues without this dSYM'),
          contains('put a working dsymutil on PATH'),
          isNot(contains('xcross setup')),
        ),
      );
    });
  }
}

@internal
final class DsymutilTestProcesses implements HostProcessInterface {
  DsymutilTestProcesses(this.dsymutil);

  final String dsymutil;
  final HostProcessInterface _windows = WindowsHost().processes;
  int starts = 0;

  @override
  ProcessExitDiagnostic describeExit(int exitCode) =>
      _windows.describeExit(exitCode);

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    expect(executable, dsymutil);
    expect(arguments.first, '-o');
    starts++;
    Directory(arguments[1]).createSync();
    return LinkRecordingChild(code: 0xC000001D);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
