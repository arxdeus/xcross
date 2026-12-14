// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/host/windows/windows_paths.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/host_operations.dart';
import 'package:xcross/src/host/windows/apple/windows_command_line_spiller.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../../host_operations_fixtures.dart';

/// Maps a logical Windows root (such as `C:\workspace`) into a host temp dir
/// so Windows path-context tests stay runnable on POSIX and Windows hosts alike.
@internal
final class MappedWindowsFileSystem implements HostFileSystemInterface {
  MappedWindowsFileSystem(this.logicalRoot, this.backingRoot, this.hostPaths);

  final String logicalRoot;
  final Directory backingRoot;
  final p.Context hostPaths;
  final p.Context windowsPaths = p.Context(style: p.Style.windows);

  String _physical(String path) {
    if (!windowsPaths.equals(path, logicalRoot) &&
        !windowsPaths.isWithin(logicalRoot, path)) {
      throw StateError('Path outside mapped Windows root: $path');
    }
    final relative = windowsPaths.relative(path, from: logicalRoot);
    if (relative == '.') return backingRoot.path;
    return hostPaths.joinAll([
      backingRoot.path,
      ...windowsPaths.split(relative),
    ]);
  }

  @override
  File file(String path) => File(_physical(path));

  @override
  Directory directory(String path) => Directory(_physical(path));

  @override
  Link link(String path) => Link(_physical(path));

  @override
  void makeExecutable(String path) {}

  @override
  void setPermissions(String path, int mode) {}

  @override
  Future<void> createArchiveLink(String destination, String target) =>
      link(destination).create(target);
}

void main() {
  late Directory tempRoot;
  late PlatformHostInterface nativeHost;
  late p.Context nativePaths;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('win-spiller-test-');
    nativeHost = detectPlatformHost();
    nativePaths = nativeHost.paths.context;
  });

  tearDown(() => tempRoot.deleteSync(recursive: true));

  WindowsCommandLineSpiller createNativeSpiller({
    int threshold = WindowsCommandLineSpiller.defaultThreshold,
  }) => WindowsCommandLineSpiller.forFileSystem(
    fileSystem: nativeHost.fileSystem,
    paths: nativePaths,
    threshold: threshold,
  );

  test(
    'passes through empty and below-threshold argument lists unchanged',
    () async {
      final scratch = nativePaths.join(tempRoot.path, 'scratch');
      final alwaysSpill = createNativeSpiller(threshold: 0);

      expect(
        await alwaysSpill.spillIfNeeded(
          const [],
          scratchDirectory: scratch,
          toolName: 'swiftc',
        ),
        isEmpty,
      );
      expect(
        Directory(nativePaths.join(scratch, '.xcross-response')).existsSync(),
        isFalse,
      );

      final defaultSpiller = createNativeSpiller();
      const shortArgs = ['-O', '-module-name', 'App', 'main.swift'];
      expect(
        await defaultSpiller.spillIfNeeded(
          shortArgs,
          scratchDirectory: scratch,
          toolName: 'swiftc',
        ),
        shortArgs,
      );
      expect(
        Directory(nativePaths.join(scratch, '.xcross-response')).existsSync(),
        isFalse,
      );

      final exactLength = WindowsCommandLineSpiller.estimateCommandLineLength(
        shortArgs,
      );
      final strictSpiller = createNativeSpiller(threshold: exactLength + 1);
      expect(
        await strictSpiller.spillIfNeeded(
          shortArgs,
          scratchDirectory: scratch,
          toolName: 'swiftc',
        ),
        shortArgs,
      );
      expect(
        Directory(nativePaths.join(scratch, '.xcross-response')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'spills at exact threshold boundary and above default 28000 limit',
    () async {
      final scratch = nativePaths.join(tempRoot.path, 'nested', 'scratch');
      const boundaryArgs = ['-module-name', 'SampleApp', 'App.swift'];
      final exactLength = WindowsCommandLineSpiller.estimateCommandLineLength(
        boundaryArgs,
      );
      final boundarySpiller = createNativeSpiller(threshold: exactLength);

      final boundaryResult = await boundarySpiller.spillIfNeeded(
        boundaryArgs,
        scratchDirectory: scratch,
        toolName: 'swiftc',
      );

      expect(boundaryResult, hasLength(1));
      expect(boundaryResult.single, startsWith('@'));
      final boundaryRsp = boundaryResult.single.substring(1);
      expect(
        nativePaths.isWithin(
          nativePaths.join(scratch, '.xcross-response'),
          boundaryRsp,
        ),
        isTrue,
      );
      expect(
        nativePaths.basename(boundaryRsp),
        matches(RegExp(r'^swiftc-[0-9a-f]{24}\.rsp$')),
      );
      expect(File(boundaryRsp).existsSync(), isTrue);

      final defaultSpiller = createNativeSpiller();
      final hugeArgs = [
        '-I',
        'A' * 15000,
        '-I',
        'B' * 15000,
        'Sources/Main.swift',
      ];
      final hugeResult = await defaultSpiller.spillIfNeeded(
        hugeArgs,
        scratchDirectory: scratch,
        toolName: 'swiftc',
      );
      expect(hugeResult, hasLength(1));
      expect(hugeResult.single, startsWith('@'));
      final hugeRsp = File(hugeResult.single.substring(1));
      expect(hugeRsp.existsSync(), isTrue);
      expect(hugeRsp.readAsLinesSync(), [
        '"-I"',
        '"${'A' * 15000}"',
        '"-I"',
        '"${'B' * 15000}"',
        '"Sources/Main.swift"',
      ]);
    },
  );

  test(
    'reuses deterministic content-hashed response files without rewriting',
    () async {
      final scratch = nativePaths.join(tempRoot.path, 'cache');
      final spiller = createNativeSpiller(threshold: 10);
      const args = ['-c', 'Foo.m', '-o', 'Foo.o'];

      final first = await spiller.spillIfNeeded(
        args,
        scratchDirectory: scratch,
        toolName: 'clang',
      );
      final rspFile = File(first.single.substring(1));
      final oldTimestamp = DateTime.now().subtract(const Duration(days: 3));
      rspFile.setLastModifiedSync(oldTimestamp);
      final recordedTimestamp = rspFile.lastModifiedSync();

      final second = await spiller.spillIfNeeded(
        args,
        scratchDirectory: scratch,
        toolName: 'clang',
      );
      expect(second, first);
      expect(rspFile.lastModifiedSync(), recordedTimestamp);

      final changed = await spiller.spillIfNeeded(
        ['-c', 'Bar.m', '-o', 'Bar.o'],
        scratchDirectory: scratch,
        toolName: 'clang',
      );
      expect(changed, hasLength(1));
      expect(changed.single, isNot(first.single));
      expect(
        nativePaths.basename(changed.single.substring(1)),
        matches(RegExp(r'^clang-[0-9a-f]{24}\.rsp$')),
      );
    },
  );

  test(
    'escapes spaces, backslashes, and quotes per tool response-file rules',
    () async {
      final scratch = nativePaths.join(tempRoot.path, 'quoting');
      final spiller = createNativeSpiller(threshold: 1);
      final args = [
        r'C:\Program Files\My App\source file.swift',
        r'C:\trailing slash dir\',
        'quote"value',
        r'slash\"quote',
        '',
        '@executable_path/Frameworks',
      ];

      // Windows CommandLineToArgvW tools (swiftc, llvm-ar) keep literal
      // backslashes except when preceding a quote or the closing quote.
      for (final tool in ['swiftc', 'swiftc.exe', 'llvm-ar', 'llvm-ar.exe']) {
        final result = await spiller.spillIfNeeded(
          args,
          scratchDirectory: scratch,
          toolName: tool,
        );
        expect(result, hasLength(1), reason: tool);
        final lines = File(result.single.substring(1)).readAsLinesSync();
        expect(lines, [
          r'"C:\Program Files\My App\source file.swift"',
          r'"C:\trailing slash dir\\"',
          r'"quote\"value"',
          r'"slash\\\"quote"',
          '""',
          '"@executable_path/Frameworks"',
        ], reason: tool);
      }

      // GNU-tokenized tools (clang, clang++, ld64.lld) escape every backslash.
      for (final tool in [
        'clang',
        'clang.exe',
        'clang++',
        'ld64.lld',
        'ld64.lld.exe',
        r'C:\LLVM\bin\clang++.exe',
      ]) {
        final result = await spiller.spillIfNeeded(
          args,
          scratchDirectory: scratch,
          toolName: tool,
        );
        expect(result, hasLength(1), reason: tool);
        final lines = File(result.single.substring(1)).readAsLinesSync();
        expect(lines, [
          r'"C:\\Program Files\\My App\\source file.swift"',
          r'"C:\\trailing slash dir\\"',
          r'"quote\"value"',
          r'"slash\\\"quote"',
          '""',
          '"@executable_path/Frameworks"',
        ], reason: tool);
      }
    },
  );

  test(
    'keeps explicit --rsp-quoting flag outside @file and applies its syntax',
    () async {
      final scratch = nativePaths.join(tempRoot.path, 'override');
      final spiller = createNativeSpiller(threshold: 1);

      final clangWithWinQuoting = await spiller.spillIfNeeded(
        ['--rsp-quoting=windows', '-I', r'C:\headers with space\include'],
        scratchDirectory: scratch,
        toolName: 'clang',
      );
      expect(clangWithWinQuoting, hasLength(2));
      expect(clangWithWinQuoting.first, '--rsp-quoting=windows');
      expect(clangWithWinQuoting.last, startsWith('@'));
      expect(File(clangWithWinQuoting.last.substring(1)).readAsLinesSync(), [
        '"-I"',
        r'"C:\headers with space\include"',
      ]);

      final arWithPosixQuoting = await spiller.spillIfNeeded(
        ['--rsp-quoting', 'posix', 'rcs', r'C:\out dir\libFoo.a'],
        scratchDirectory: scratch,
        toolName: 'llvm-ar',
      );
      expect(arWithPosixQuoting, hasLength(3));
      expect(arWithPosixQuoting.take(2), ['--rsp-quoting', 'posix']);
      expect(arWithPosixQuoting.last, startsWith('@'));
      expect(File(arWithPosixQuoting.last.substring(1)).readAsLinesSync(), [
        '"rcs"',
        r'"C:\\out dir\\libFoo.a"',
      ]);
    },
  );

  test(
    'constructs from WindowsHostInterface and writes Windows-style paths',
    () async {
      const windowsRoot = r'C:\workspace';
      final windowsPaths = WindowsPaths(currentDirectory: windowsRoot);
      final mappedFs = MappedWindowsFileSystem(
        windowsRoot,
        tempRoot,
        nativePaths,
      );
      final windowsHost = WindowsHost(
        currentDirectory: windowsRoot,
        paths: windowsPaths,
        fileSystem: mappedFs,
      );
      final spiller = WindowsCommandLineSpiller(windowsHost, threshold: 20);

      final result = await spiller.spillIfNeeded(
        [
          '-sdk',
          r'C:\Darwin SDK\iPhoneOS.sdk',
          '-module-name',
          'SampleApp',
          'App.swift',
        ],
        scratchDirectory: 'build',
        toolName: 'swiftc',
      );

      expect(result, hasLength(1));
      expect(
        result.single,
        matches(
          RegExp(
            r'^@C:\\workspace\\build\\\.xcross-response\\swiftc-[0-9a-f]{24}\.rsp$',
          ),
        ),
      );
      final physicalFile = mappedFs.file(result.single.substring(1));
      expect(physicalFile.existsSync(), isTrue);
      expect(physicalFile.readAsLinesSync(), [
        '"-sdk"',
        r'"C:\Darwin SDK\iPhoneOS.sdk"',
        '"-module-name"',
        '"SampleApp"',
        '"App.swift"',
      ]);
    },
  );

  test('throws XcrossError when even the response-file path exceeds limit', () {
    final spiller = createNativeSpiller(threshold: 1);
    final hugeScratch = nativePaths.joinAll([
      tempRoot.path,
      ...List.filled(250, 's' * 140),
    ]);
    expect(
      () => spiller.spillIfNeeded(
        const ['-v', '-O'],
        scratchDirectory: hugeScratch,
        toolName: 'swiftc',
      ),
      throwsA(isA<XcrossError>()),
    );
  });

  test(
    'HostOperations wires command-line spillers and doctor policies per host',
    () async {
      final log = fixtureLog();
      final privileges = FixturePrivileges();

      final winHost = WindowsHost(
        currentDirectory: r'C:\workspace',
        paths: WindowsPaths(currentDirectory: r'C:\workspace'),
        fileSystem: MappedWindowsFileSystem(
          r'C:\workspace',
          tempRoot,
          nativePaths,
        ),
      );
      final winOps = windowsHostOperations(
        winHost,
        fixtureRunner(winHost, log: log),
        privileges,
      );
      expect(winOps.commandLineSpiller, isA<WindowsCommandLineSpiller>());
      expect(winOps.doctor.showOptionalCocoaPodsTools, isTrue);
      expect(winOps.doctor.llvmPathHint, isNot(contains('brew')));

      final linuxHost = LinuxHost();
      final linuxOps = linuxHostOperations(
        linuxHost,
        fixtureRunner(linuxHost, log: log),
        privileges,
      );
      expect(linuxOps.commandLineSpiller, isA<PassthroughCommandLineSpiller>());
      expect(linuxOps.doctor.showOptionalCocoaPodsTools, isTrue);
      expect(linuxOps.doctor.llvmPathHint, isNot(contains('brew')));

      final macHost = MacOSHost();
      final macOps = macOSHostOperations(
        macHost,
        fixtureRunner(macHost, log: log),
        privileges,
      );
      expect(macOps.commandLineSpiller, isA<PassthroughCommandLineSpiller>());
      expect(macOps.doctor.showOptionalCocoaPodsTools, isFalse);
      expect(macOps.doctor.llvmPathHint, contains(r'$(brew --prefix llvm)'));

      final longArgs = ['-D', 'X' * 30000];
      expect(
        await linuxOps.commandLineSpiller.spillIfNeeded(
          longArgs,
          scratchDirectory: tempRoot.path,
          toolName: 'swiftc',
        ),
        same(longArgs),
      );
      expect(
        await macOps.commandLineSpiller.spillIfNeeded(
          longArgs,
          scratchDirectory: tempRoot.path,
          toolName: 'swiftc',
        ),
        same(longArgs),
      );
      final winResult = await winOps.commandLineSpiller.spillIfNeeded(
        longArgs,
        scratchDirectory: r'C:\workspace\scratch',
        toolName: 'swiftc',
      );
      expect(winResult, hasLength(1));
      expect(
        winResult.single,
        startsWith(r'@C:\workspace\scratch\.xcross-response\'),
      );
    },
  );
}
