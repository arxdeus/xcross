// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/src/host/shared/native_file_system.dart';
import 'package:cli_kit/src/host/windows/windows_file_system.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';

import 'support/test_log_output.dart';
import 'support/test_process_io.dart';

const _windowsApps = r'C:\Users\u\AppData\Local\Microsoft\WindowsApps';
const _otherWindowsApps = r'C:\Other\WindowsApps';
const _toolsDir = r'C:\Tools\bin';
const _brokenDir = r'C:\Tools\broken';

void main() {
  final io = TestProcessIo();
  tearDownAll(io.close);
  final log = Log(output: TestLogOutput(emit: print));

  ProcessRunner<PlatformHostInterface> runnerFor(PlatformHostInterface host) =>
      ProcessRunner(
        host,
        log: log,
        stdinStream: io.input,
        stdoutSink: io.output,
        stderrSink: io.error,
      );

  Future<T> runWithVirtualIo<T>(
    HostPathsInterface paths, {
    required bool caseInsensitive,
    required Future<T> Function() body,
    Set<String> files = const {},
    Set<String> links = const {},
  }) {
    String key(String raw) => caseInsensitive ? raw.toLowerCase() : raw;
    final fileKeys = files.map((path) => key(paths.ioPath(path))).toSet();
    final linkKeys = links.map((path) => key(paths.ioPath(path))).toSet();
    return IOOverrides.runZoned(
      body,
      createFile: (path) =>
          VirtualFile(path, present: fileKeys.contains(key(path))),
      createLink: (path) =>
          VirtualLink(path, present: linkKeys.contains(key(path))),
    );
  }

  test(
    r'WindowsFileSystem resolves .exe aliases in Microsoft\WindowsApps',
    () async {
      const env = {'PATH': '$_brokenDir;$_windowsApps', 'PATHEXT': '.EXE'};
      final host = WindowsHost(environment: env);
      expect(host.fileSystem, isA<WindowsFileSystem>());
      expect(host.fileSystem, isA<ExecutableAliasInterface>());
      final runner = runnerFor(host);

      final found = await runWithVirtualIo(
        host.paths,
        links: {'$_windowsApps\\winget.exe'},
        caseInsensitive: true,
        body: () => runner.which('winget', environment: env),
      );
      expect(found, '$_windowsApps\\winget.EXE');
    },
  );

  test(
    'WindowsFileSystem rejects extensionless junctions and non-.exe links',
    () async {
      const env = {'PATH': _windowsApps, 'PATHEXT': '.COM;.EXE;.BAT;.CMD'};
      final host = WindowsHost(environment: env);
      final runner = runnerFor(host);

      final withExeAlias = await runWithVirtualIo(
        host.paths,
        links: {
          '$_windowsApps\\winget',
          '$_windowsApps\\winget.cmd',
          '$_windowsApps\\winget.exe',
        },
        caseInsensitive: true,
        body: () => runner.whichAll('winget', environment: env),
      );
      expect(withExeAlias, ['$_windowsApps\\winget.EXE']);

      final onlyJunctionAndCmd = await runWithVirtualIo(
        host.paths,
        links: {'$_windowsApps\\junction', '$_windowsApps\\junction.cmd'},
        caseInsensitive: true,
        body: () => runner.which('junction', environment: env),
      );
      expect(onlyJunctionAndCmd, isNull);
    },
  );

  test('WindowsFileSystem handles .EXE and directory casing', () async {
    const upperApps = r'C:\Users\u\AppData\Local\MICROSOFT\WINDOWSAPPS';
    const env = {'PATH': upperApps, 'PATHEXT': '.COM;.EXE;.BAT;.CMD'};
    final host = WindowsHost(environment: env);
    final runner = runnerFor(host);

    final results = await runWithVirtualIo(
      host.paths,
      links: {'$upperApps\\winget.exe'},
      caseInsensitive: true,
      body: () async => (
        bare: await runner.which('winget', environment: env),
        upperExe: await runner.which('winget.EXE', environment: env),
        mixedExe: await runner.which('WinGet.Exe', environment: env),
      ),
    );
    expect(results.bare, '$upperApps\\winget.EXE');
    expect(results.upperExe, '$upperApps\\winget.EXE');
    expect(results.mixedExe, '$upperApps\\WinGet.Exe');
  });

  test(
    r'WindowsFileSystem ignores python Store stubs and non-Microsoft\WindowsApps links',
    () async {
      const nestedApps = '$_windowsApps\\nested';
      const env = {
        'PATH': '$_brokenDir;$_otherWindowsApps;$nestedApps;$_windowsApps',
        'PATHEXT': '.EXE',
      };
      final host = WindowsHost(environment: env);
      final runner = runnerFor(host);

      final results = await runWithVirtualIo(
        host.paths,
        links: {
          '$_windowsApps\\python.exe',
          '$_windowsApps\\python3.exe',
          '$_brokenDir\\tool.exe',
          '$_otherWindowsApps\\other.exe',
          '$nestedApps\\nested.exe',
        },
        caseInsensitive: true,
        body: () async => (
          python: await runner.which('python', environment: env),
          python3: await runner.which('python3', environment: env),
          pythonUpper: await runner.which('PYTHON.EXE', environment: env),
          python3Upper: await runner.which('PYTHON3.EXE', environment: env),
          outside: await runner.which('tool', environment: env),
          otherWindowsApps: await runner.which('other', environment: env),
          nested: await runner.which('nested', environment: env),
        ),
      );
      expect(results.python, isNull);
      expect(results.python3, isNull);
      expect(results.pythonUpper, isNull);
      expect(results.python3Upper, isNull);
      expect(results.outside, isNull);
      expect(results.otherWindowsApps, isNull);
      expect(results.nested, isNull);
    },
  );

  test(
    'whichAll returns regular executables and WindowsApps aliases in PATH order',
    () async {
      const env = {
        'PATH': '$_toolsDir;$_otherWindowsApps;$_windowsApps',
        'PATHEXT': '.EXE',
      };
      final host = WindowsHost(environment: env);
      final runner = runnerFor(host);

      final all = await runWithVirtualIo(
        host.paths,
        files: {'$_toolsDir\\winget.exe'},
        links: {
          '$_otherWindowsApps\\winget.exe',
          '$_windowsApps\\winget',
          '$_windowsApps\\winget.exe',
        },
        caseInsensitive: true,
        body: () => runner.whichAll('winget', environment: env),
      );
      expect(all, ['$_toolsDir\\winget.EXE', '$_windowsApps\\winget.EXE']);
    },
  );

  test('accept predicate filters WindowsApps aliases', () async {
    const env = {'PATH': '$_toolsDir;$_windowsApps', 'PATHEXT': '.EXE'};
    final host = WindowsHost(environment: env);
    final runner = runnerFor(host);

    final results = await runWithVirtualIo(
      host.paths,
      files: {'$_toolsDir\\winget.exe'},
      links: {'$_windowsApps\\winget.exe'},
      caseInsensitive: true,
      body: () async => (
        onlyAlias: await runner.which(
          'winget',
          environment: env,
          accept: (path) =>
              path.toLowerCase().contains(r'\microsoft\windowsapps\'),
        ),
        excludeAlias: await runner.whichAll(
          'winget',
          environment: env,
          accept: (path) =>
              !path.toLowerCase().contains(r'\microsoft\windowsapps\'),
        ),
        rejectAll: await runner.which(
          'winget',
          environment: env,
          accept: (_) => false,
        ),
      ),
    );
    expect(results.onlyAlias, '$_windowsApps\\winget.EXE');
    expect(results.excludeAlias, ['$_toolsDir\\winget.EXE']);
    expect(results.rejectAll, isNull);
  });

  test(
    'LinuxHost NativeFileSystem never treats dangling links as tools',
    () async {
      const posixWindowsApps = '/home/u/Microsoft/WindowsApps';
      const posixBin = '/usr/local/bin';
      const env = {'PATH': '$posixWindowsApps:$posixBin'};
      final host = LinuxHost(environment: env);
      expect(host.fileSystem, isA<NativeFileSystem>());
      expect(host.fileSystem, isNot(isA<ExecutableAliasInterface>()));
      final runner = runnerFor(host);

      final results = await runWithVirtualIo(
        host.paths,
        files: {'$posixBin/real-tool'},
        links: {'$posixWindowsApps/winget.exe', '$posixWindowsApps/winget'},
        caseInsensitive: false,
        body: () async => (
          aliasExe: await runner.which('winget.exe', environment: env),
          aliasBare: await runner.which('winget', environment: env),
          realTool: await runner.which('real-tool', environment: env),
        ),
      );
      expect(results.aliasExe, isNull);
      expect(results.aliasBare, isNull);
      expect(results.realTool, '$posixBin/real-tool');
    },
  );
}

@internal
final class VirtualFile implements File {
  VirtualFile(this.path, {required this.present});

  @override
  final String path;
  final bool present;

  @override
  bool existsSync() => present;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class VirtualLink implements Link {
  VirtualLink(this.path, {required this.present});

  @override
  final String path;
  final bool present;

  @override
  bool existsSync() => present;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
