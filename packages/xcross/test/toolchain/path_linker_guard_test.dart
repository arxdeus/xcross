// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/host/windows/windows_paths.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:cli_kit/shared/process/tool_lookup.dart';
import 'package:darwin_sdk_kit/host/linux/linux_darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/host/windows/windows_darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/toolchain/path_linker_guard.dart';
import 'package:xcross/src/shared/xcrun/cross_xcrun.dart' as xcrun;

import '../host_operations_fixtures.dart';
import '../setup/host_ops_residual_fixtures.dart';

void main() {
  late Directory temp;
  late String bad;
  late String lld18;
  late String good;
  late String llvm;
  late String plain;
  late String sdkBundle;
  late FixturePosixFileSystem files;

  // Logical POSIX paths under /fixture map onto a real temp directory, so the
  // simulated Linux host behaves the same on every OS.
  setUp(() {
    temp = Directory.systemTemp.createTempSync('xcross-path-guard-');
    files = FixturePosixFileSystem(temp.path);
    bad = '/fixture/swift-toolchain/bin';
    lld18 = '/fixture/llvm-18/bin';
    good = '/fixture/shims';
    llvm = '/fixture/llvm-19/bin';
    plain = '/fixture/plain';
    sdkBundle = '/fixture/sdk-bundle';
    files.directory('/fixture/tmp').createSync(recursive: true);
    files
        .directory(
          '$sdkBundle/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS26.5.sdk',
        )
        .createSync(recursive: true);
    for (final file in [
      '$bad/ld64.lld',
      '$bad/clang',
      '$bad/clang++',
      '$bad/cc',
      '$bad/ld',
      '$bad/otool',
      '$bad/tool',
      '$lld18/ld64.lld',
      '$lld18/clang',
      '$good/clang',
      '$good/clang++',
      '$good/cc',
      '$good/ld',
      '$good/otool',
      '$llvm/ld64.lld',
      '$llvm/clang',
      '$llvm/clang++',
      '$plain/tool',
      '/fixture/xcrun',
    ]) {
      files.file(file)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('');
    }
  });
  tearDown(() => temp.deleteSync(recursive: true));

  /// A simulated Linux host where:
  /// - [bad]/ld64.lld fails iOS link probing,
  /// - [lld18]/ld64.lld links iOS but reports LLD 18.1.3 (repairable defect),
  /// - [llvm]/ld64.lld reports LLD 19.1.0 and links iOS cleanly.
  LinuxHostInterface host({
    void Function(String tool, List<String> args)? onRun,
  }) => ResidualHost(
    base: LinuxHost(),
    fileSystem: files,
    paths: ResidualPaths('/fixture'),
    processes: ResidualProcesses((tool, arguments, _) async {
      onRun?.call(tool, arguments);
      if (tool.contains('swift-toolchain') &&
          arguments.contains('-platform_version')) {
        return ResidualChild(
          code: 1,
          errors: 'ld64.lld: error: unknown platform: ios',
        );
      }
      if (tool.contains('llvm-18') && arguments.contains('--version')) {
        return ResidualChild(output: 'Ubuntu LLD 18.1.3');
      }
      if (arguments.contains('--version')) {
        return ResidualChild(output: 'LLD 19.1.0');
      }
      return ResidualChild();
    }),
  );

  DarwinToolchainResolver<LinuxHostInterface> linuxToolchain(
    ProcessRunner<LinuxHostInterface> runner,
  ) => DarwinToolchainResolver(
    runner,
    LinuxDarwinToolchainLocations(runner.host),
  );

  ProcessRunner<LinuxHostInterface> makeLinuxRunner(
    LinuxHostInterface processHost, {
    ProcessToolLookupInterface<LinuxHostInterface>? toolLookup,
  }) {
    final stdoutSink = fixtureSink();
    final stderrSink = fixtureSink();
    addTearDown(stdoutSink.close);
    addTearDown(stderrSink.close);
    return ProcessRunner(
      processHost,
      log: fixtureLog(),
      stdinStream: const Stream.empty(),
      stdoutSink: stdoutSink,
      stderrSink: stderrSink,
      toolLookup: toolLookup,
    );
  }

  Future<({int exitCode, String stdout, String stderr})> runLinuxXcrun(
    List<String> arguments, {
    required ProcessRunner<LinuxHostInterface> runner,
    String executable = '/fixture/xcrun',
  }) async {
    final output = fixtureSink();
    final errors = fixtureSink();
    addTearDown(output.close);
    addTearDown(errors.close);
    final code = await xcrun.XcrunSdkCommand(
      runner: runner,
      output: output,
      errors: errors,
      repository: DarwinSdkRepository(
        runner.host,
        log: runner.log,
        installBundle: sdkBundle,
      ),
      toolchain: linuxToolchain(runner),
      normalizeExecutable: (path) => path,
      target: const IPhoneBuildPlatform(),
      executable: executable,
    ).run(arguments, sdk: DarwinSdk(sdkBundle));
    return (
      exitCode: code,
      stdout: output.buffer.toString().trim(),
      stderr: errors.buffer.toString().trim(),
    );
  }

  group('PathLinkerGuard', () {
    test('reports a directory whose ld64.lld cannot link for iOS', () async {
      var probeRuns = 0;
      final processHost = host(
        onRun: (tool, args) {
          if (args.contains('-platform_version')) probeRuns++;
        },
      );
      final runner = makeLinuxRunner(processHost);
      final guard = PathLinkerGuard(linuxToolchain(runner));

      expect(await guard.directoryProblem(bad), contains('unknown platform'));
      expect(
        await guard.directoryProblem(bad),
        contains('unknown platform'),
        reason: 'result is cached per directory',
      );
      expect(probeRuns, 1);
      expect(await guard.directoryProblem(good), isNull, reason: 'no linker');
      expect(
        await guard.directoryProblem(llvm),
        isNull,
        reason: 'usable lld 19 linker',
      );
    });

    test(
      'does not hard-reject a directory whose ld64.lld is repairable lld < 19',
      () async {
        final processHost = host();
        final runner = makeLinuxRunner(processHost);
        final toolchain = linuxToolchain(runner);
        final guard = PathLinkerGuard(toolchain);

        expect(
          await toolchain.selectorStubDefect('$lld18/ld64.lld'),
          isNotNull,
          reason: 'lld 18 has a repairable selector stub defect',
        );
        expect(
          await guard.directoryProblem(lld18),
          isNull,
          reason:
              'repairable lld < 19 passes iOS probe and must not be rejected',
        );
      },
    );

    test('skips blank directory names without probing', () async {
      var runs = 0;
      final processHost = host(onRun: (_, _) => runs++);
      final runner = makeLinuxRunner(processHost);
      final guard = PathLinkerGuard(linuxToolchain(runner));

      expect(await guard.directoryProblem(''), isNull);
      expect(await guard.directoryProblem('   '), isNull);
      expect(await guard.configuredProblems(const ['', '   ']), isEmpty);
      expect(runs, 0);
    });

    test(
      'configuredProblems reports iOS probe failures and selector-stub defects '
      'separately without duplicates',
      () async {
        final calls = <(String, List<String>)>[];
        final processHost = host(
          onRun: (tool, args) => calls.add((tool, List.of(args))),
        );
        final runner = makeLinuxRunner(processHost);
        final guard = PathLinkerGuard(linuxToolchain(runner));

        final problems = await guard.configuredProblems([
          '',
          '   ',
          good,
          llvm,
          '/fixture/missing',
          bad,
          '$bad/',
          '$bad/.',
          lld18,
          '$lld18/',
        ]);

        expect(problems, hasLength(2));
        expect(problems[0].entry, bad);
        expect(problems[0].kind, PathLinkerProblemKind.cannotLinkIos);
        expect(problems[0].reason, contains('unknown platform'));

        expect(problems[1].entry, lld18);
        expect(problems[1].kind, PathLinkerProblemKind.selectorStubDefect);
        expect(problems[1].reason, contains('18.1'));

        // A linker that already failed the iOS probe does not need --version.
        expect(
          calls.where(
            (call) =>
                call.$1.contains('swift-toolchain') &&
                call.$2.contains('--version'),
          ),
          isEmpty,
        );
        // Deduplicated bad directory is probed only once.
        expect(
          calls.where(
            (call) =>
                call.$1.contains('swift-toolchain') &&
                call.$2.contains('-platform_version'),
          ),
          hasLength(1),
        );
        // directoryProblem still allows repairable lld 18.
        expect(await guard.directoryProblem(lld18), isNull);
      },
    );
  });

  group('XcrunSdkCommand PATH linker guard', () {
    for (final tool in const ['clang', 'clang++', 'ld', 'cc']) {
      test('skips $tool from a directory with an unusable ld64.lld', () async {
        final processHost = host();
        final runner = makeLinuxRunner(
          processHost,
          toolLookup: ListLookup(
            processHost,
            pathCandidates: {
              tool: ['$bad/$tool', '$good/$tool'],
            },
          ),
        );

        final result = await runLinuxXcrun(['--find', tool], runner: runner);
        expect(result.exitCode, 0, reason: result.stderr);
        expect(result.stdout, '$good/$tool');
      });
    }

    test(
      'keeps clang from a directory with repairable lld 18 instead of skipping',
      () async {
        final processHost = host();
        final runner = makeLinuxRunner(
          processHost,
          toolLookup: ListLookup(
            processHost,
            pathCandidates: {
              'clang': ['$lld18/clang', '$good/clang'],
            },
          ),
        );

        final result = await runLinuxXcrun(const [
          '--find',
          'clang',
        ], runner: runner);
        expect(result.exitCode, 0, reason: result.stderr);
        expect(result.stdout, '$lld18/clang');
      },
    );

    test(
      'does not guard non-linker tools in a directory with an unusable linker',
      () async {
        var probed = false;
        final processHost = host(
          onRun: (_, args) {
            if (args.contains('-platform_version')) probed = true;
          },
        );
        final runner = makeLinuxRunner(
          processHost,
          toolLookup: ListLookup(
            processHost,
            pathCandidates: {
              'otool': ['$bad/otool', '$good/otool'],
              'tool': ['$bad/tool', '$plain/tool'],
            },
          ),
        );

        final otool = await runLinuxXcrun(const [
          '--find',
          'otool',
        ], runner: runner);
        expect(otool.exitCode, 0, reason: otool.stderr);
        expect(otool.stdout, '$bad/otool');

        final custom = await runLinuxXcrun(const [
          '--find',
          'tool',
        ], runner: runner);
        expect(custom.exitCode, 0, reason: custom.stderr);
        expect(custom.stdout, '$bad/tool');
        expect(probed, isFalse);
      },
    );

    test('skips self on PATH and picks the next candidate', () async {
      const selfPath = '/fixture/bin/xcrun';
      final processHost = host();
      final runner = makeLinuxRunner(
        processHost,
        toolLookup: ListLookup(
          processHost,
          pathCandidates: {
            'clang': [selfPath, '$bad/clang', '$good/clang'],
          },
        ),
      );

      final result = await runLinuxXcrun(
        const ['--find', 'clang'],
        runner: runner,
        executable: selfPath,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stdout, '$good/clang');
    });

    test(
      'falls back to toolchain resolvers when all PATH candidates fail',
      () async {
        final processHost = host();
        final lookup = ListLookup(
          processHost,
          pathCandidates: {
            'clang': ['$bad/clang'],
            'clang++': ['$bad/clang++'],
            'cc': ['$bad/cc'],
            'ld': ['$bad/ld'],
          },
          fallbackCandidates: {
            'clang': ['$llvm/clang'],
            'clang++': ['$llvm/clang++'],
            // If `cc` fell through to locateLlvmTool('cc'), it would return
            // the rejected bad PATH binary instead of resolveDarwinClang.
            'cc': ['$bad/cc'],
            'ld64.lld': ['$bad/ld64.lld', '$llvm/ld64.lld'],
          },
        );
        final runner = makeLinuxRunner(processHost, toolLookup: lookup);

        final clang = await runLinuxXcrun(const [
          '--find',
          'clang',
        ], runner: runner);
        expect(clang.exitCode, 0, reason: clang.stderr);
        expect(clang.stdout, '$llvm/clang');

        final clangxx = await runLinuxXcrun(const [
          '--find',
          'clang++',
        ], runner: runner);
        expect(clangxx.exitCode, 0, reason: clangxx.stderr);
        expect(clangxx.stdout, '$llvm/clang++');

        final cc = await runLinuxXcrun(const ['--find', 'cc'], runner: runner);
        expect(cc.exitCode, 0, reason: cc.stderr);
        expect(cc.stdout, '$llvm/clang');

        final ld = await runLinuxXcrun(const ['--find', 'ld'], runner: runner);
        expect(ld.exitCode, 0, reason: ld.stderr);
        expect(ld.stdout, '$llvm/ld64.lld');
      },
    );
  });

  group('Windows executable extensions and casing', () {
    late Directory windowsTemp;
    late FixtureWindowsFileSystem windowsFiles;
    const winBad = r'C:\swift-toolchain\bin';
    const winGood = r'C:\shims';
    const winLlvm = r'C:\llvm\bin';
    const winSdkBundle = r'C:\sdk-bundle';
    const winSelf = r'C:\tools\xcrun.exe';

    setUp(() {
      windowsTemp = Directory.systemTemp.createTempSync('xcross-win-guard-');
      windowsFiles = FixtureWindowsFileSystem(windowsTemp.path);
      windowsFiles.directory(r'C:\tmp').createSync(recursive: true);
      windowsFiles
          .directory(
            r'C:\sdk-bundle\Developer\Platforms\iPhoneOS.platform\Developer\SDKs\iPhoneOS26.5.sdk',
          )
          .createSync(recursive: true);
      for (final file in [
        r'C:\swift-toolchain\bin\ld64.lld.exe',
        r'C:\swift-toolchain\bin\clang.exe',
        r'C:\swift-toolchain\bin\clang++.exe',
        r'C:\swift-toolchain\bin\cc.exe',
        r'C:\swift-toolchain\bin\ld.exe',
        r'C:\swift-toolchain\bin\otool.exe',
        r'C:\shims\clang.exe',
        r'C:\shims\clang++.exe',
        r'C:\shims\cc.exe',
        r'C:\shims\ld.exe',
        r'C:\llvm\bin\ld64.lld.exe',
        r'C:\llvm\bin\clang.exe',
        r'C:\llvm\bin\clang++.exe',
        winSelf,
      ]) {
        windowsFiles.file(file)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('');
      }
    });
    tearDown(() => windowsTemp.deleteSync(recursive: true));

    WindowsHost windowsHost() => WindowsHost(
      paths: WindowsPaths(
        currentDirectory: r'C:\',
        temporaryDirectory: r'C:\tmp',
      ),
      fileSystem: windowsFiles,
      processes: ResidualProcesses((tool, arguments, _) async {
        if (tool.toLowerCase().contains('swift-toolchain') &&
            arguments.contains('-platform_version')) {
          return ResidualChild(
            code: 1,
            errors: 'ld64.lld: error: unknown platform: ios',
          );
        }
        if (arguments.contains('--version')) {
          return ResidualChild(output: 'LLD 19.1.0');
        }
        return ResidualChild();
      }),
    );

    Future<({int exitCode, String stdout, String stderr})> runWindowsXcrun(
      List<String> arguments, {
      required WindowsHost processHost,
      required ProcessToolLookupInterface<WindowsHostInterface> toolLookup,
      String executable = winSelf,
    }) async {
      final stdoutSink = fixtureSink();
      final stderrSink = fixtureSink();
      final output = fixtureSink();
      final errors = fixtureSink();
      addTearDown(stdoutSink.close);
      addTearDown(stderrSink.close);
      addTearDown(output.close);
      addTearDown(errors.close);
      final runner = ProcessRunner<WindowsHostInterface>(
        processHost,
        log: fixtureLog(),
        stdinStream: const Stream.empty(),
        stdoutSink: stdoutSink,
        stderrSink: stderrSink,
        toolLookup: toolLookup,
      );
      final code = await xcrun.XcrunSdkCommand(
        runner: runner,
        output: output,
        errors: errors,
        repository: DarwinSdkRepository(
          processHost,
          log: runner.log,
          installBundle: winSdkBundle,
        ),
        toolchain: DarwinToolchainResolver(
          runner,
          WindowsDarwinToolchainLocations(processHost),
        ),
        normalizeExecutable: (path) => path,
        target: const IPhoneBuildPlatform(),
        executable: executable,
      ).run(arguments, sdk: const DarwinSdk(winSdkBundle));
      return (
        exitCode: code,
        stdout: output.buffer.toString().trim(),
        stderr: errors.buffer.toString().trim(),
      );
    }

    test('guards .exe and uppercase variants on PATH and skips self', () async {
      final processHost = windowsHost();
      final cases = <String, (String badPath, String goodPath)>{
        'clang.exe': ('$winBad\\clang.exe', '$winGood\\clang.exe'),
        'CLANG': ('$winBad\\clang.exe', '$winGood\\clang.exe'),
        'CLANG++.EXE': ('$winBad\\clang++.exe', '$winGood\\clang++.exe'),
        'cc.exe': ('$winBad\\cc.exe', '$winGood\\cc.exe'),
        'CC': ('$winBad\\cc.exe', '$winGood\\cc.exe'),
        'ld.exe': ('$winBad\\ld.exe', '$winGood\\ld.exe'),
        'LD': ('$winBad\\ld.exe', '$winGood\\ld.exe'),
      };

      for (final entry in cases.entries) {
        final toolName = entry.key;
        final (badPath, goodPath) = entry.value;
        final result = await runWindowsXcrun(
          ['--find', toolName],
          processHost: processHost,
          toolLookup: ListLookup<WindowsHostInterface>(
            processHost,
            pathCandidates: {
              toolName: [r'C:\TOOLS\XCRUN.EXE', badPath, goodPath],
            },
          ),
        );
        expect(result.exitCode, 0, reason: '$toolName: ${result.stderr}');
        expect(result.stdout, goodPath, reason: toolName);
      }

      final nonLinker = await runWindowsXcrun(
        const ['--find', 'OTOOL.EXE'],
        processHost: processHost,
        toolLookup: ListLookup<WindowsHostInterface>(
          processHost,
          pathCandidates: {
            'OTOOL.EXE': ['$winBad\\otool.exe'],
          },
        ),
      );
      expect(nonLinker.exitCode, 0, reason: nonLinker.stderr);
      expect(nonLinker.stdout, '$winBad\\otool.exe');
    });

    test(
      'normalizes .exe and casing when falling back after all PATH candidates fail',
      () async {
        final processHost = windowsHost();
        final lookup = ListLookup<WindowsHostInterface>(
          processHost,
          pathCandidates: {
            'clang': ['$winBad\\clang.exe'],
            'clang++': ['$winBad\\clang++.exe'],
            'cc': ['$winBad\\cc.exe'],
            'ld': ['$winBad\\ld.exe'],
          },
          fallbackCandidates: {
            'clang': ['$winLlvm\\clang.exe'],
            'clang++': ['$winLlvm\\clang++.exe'],
            'cc': ['$winBad\\cc.exe'],
            'ld64.lld': ['$winBad\\ld64.lld.exe', '$winLlvm\\ld64.lld.exe'],
          },
        );

        for (final entry in <String, String>{
          'clang.exe': '$winLlvm\\clang.exe',
          'CLANG': '$winLlvm\\clang.exe',
          'CLANG++.EXE': '$winLlvm\\clang++.exe',
          'CC.EXE': '$winLlvm\\clang.exe',
          'LD.EXE': '$winLlvm\\ld64.lld.exe',
        }.entries) {
          final result = await runWindowsXcrun(
            ['--find', entry.key],
            processHost: processHost,
            toolLookup: lookup,
          );
          expect(result.exitCode, 0, reason: '${entry.key}: ${result.stderr}');
          expect(result.stdout, entry.value, reason: entry.key);
        }
      },
    );

    test(
      'configuredProblems deduplicates Windows casing and separator variants',
      () async {
        final processHost = windowsHost();
        final stdoutSink = fixtureSink();
        final stderrSink = fixtureSink();
        addTearDown(stdoutSink.close);
        addTearDown(stderrSink.close);
        final runner = ProcessRunner<WindowsHostInterface>(
          processHost,
          log: fixtureLog(),
          stdinStream: const Stream.empty(),
          stdoutSink: stdoutSink,
          stderrSink: stderrSink,
        );
        final guard = PathLinkerGuard(
          DarwinToolchainResolver(
            runner,
            WindowsDarwinToolchainLocations(processHost),
          ),
        );

        final problems = await guard.configuredProblems(const [
          '',
          winGood,
          winLlvm,
          winBad,
          r'c:\SWIFT-TOOLCHAIN\bin\',
          'C:/swift-toolchain/bin',
        ]);

        expect(problems, hasLength(1));
        expect(problems.single.entry, winBad);
        expect(problems.single.kind, PathLinkerProblemKind.cannotLinkIos);
        expect(problems.single.reason, contains('unknown platform'));
      },
    );
  });
}

/// Tool lookup returning fixed PATH and fallback candidate lists per tool name.
@internal
final class ListLookup<T extends PlatformHostInterface>
    implements ProcessToolLookupInterface<T> {
  ListLookup(
    this.host, {
    required this.pathCandidates,
    Map<String, List<String>>? fallbackCandidates,
  }) : fallbackCandidates = fallbackCandidates ?? pathCandidates,
       base = ProcessToolLookup(host);

  final ProcessToolLookup<T> base;
  final Map<String, List<String>> pathCandidates;
  final Map<String, List<String>> fallbackCandidates;
  @override
  final T host;
  @override
  ProcessConfiguration? get configuration => null;
  @override
  Map<String, String> get effectiveEnvironment => base.effectiveEnvironment;
  @override
  String resolveExecutable(String executable) =>
      base.resolveExecutable(executable);
  @override
  String hostExecutableName(String name, {String extension = '.exe'}) =>
      base.hostExecutableName(name, extension: extension);
  @override
  String? environmentValue(Map<String, String> environment, String name) =>
      base.environmentValue(environment, name);
  @override
  String? resolvedExecutableName(String path) =>
      base.resolvedExecutableName(path);

  List<String> _lookup(String name, {required bool useConfiguration}) {
    final table = useConfiguration ? fallbackCandidates : pathCandidates;
    return table[name] ?? table[host.paths.toolNameKey(name)] ?? const [];
  }

  @override
  Future<String?> which(
    String name, {
    Map<String, String>? environment,
    bool Function(String)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  }) async {
    final matches = await whichAll(
      name,
      environment: environment,
      accept: accept,
      extraDirectories: extraDirectories,
      useConfiguration: useConfiguration,
    );
    return matches.firstOrNull;
  }

  @override
  Future<List<String>> whichAll(
    String name, {
    Map<String, String>? environment,
    bool Function(String)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  }) async {
    final candidates = _lookup(name, useConfiguration: useConfiguration);
    if (accept == null) return candidates;
    return candidates.where(accept).toList();
  }

  @override
  Future<String> locateTool(
    String name, {
    Iterable<String> extraDirectories = const [],
  }) async =>
      await which(name, extraDirectories: extraDirectories) ??
      (throw StateError(name));
}

@internal
final class FixturePosixFileSystem implements HostFileSystemInterface {
  FixturePosixFileSystem(this.backing)
    : canonicalBacking = Directory(backing).resolveSymbolicLinksSync();

  final String backing;
  final String canonicalBacking;
  final posix = p.Context(style: p.Style.posix, current: '/');

  String physical(String path) {
    if (p.equals(path, backing) ||
        p.isWithin(backing, path) ||
        p.equals(path, canonicalBacking) ||
        p.isWithin(canonicalBacking, path)) {
      return path;
    }
    final normalized = posix.normalize(posix.absolute(path));
    return p.joinAll([backing, ...posix.split(normalized).skip(1)]);
  }

  String logical(String resolvedPath) {
    if (p.isWithin(canonicalBacking, resolvedPath)) {
      final relative = p.relative(resolvedPath, from: canonicalBacking);
      return posix.joinAll(['/', ...p.split(relative)]);
    }
    if (p.isWithin(backing, resolvedPath)) {
      final relative = p.relative(resolvedPath, from: backing);
      return posix.joinAll(['/', ...p.split(relative)]);
    }
    return resolvedPath.replaceAll(r'\', '/');
  }

  @override
  File file(String path) =>
      FixturePosixFile(path, File(physical(path)), this, posix);
  @override
  Directory directory(String path) =>
      FixturePosixDirectory(path, Directory(physical(path)), posix);
  @override
  Link link(String path) => Link(physical(path));
  @override
  void makeExecutable(String path) {}
  @override
  void setPermissions(String path, int mode) {}
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      link(destination).create(target);
}

@internal
final class FixturePosixFile implements File {
  FixturePosixFile(this.path, this._delegate, this._fs, this._posix);

  @override
  final String path;
  final File _delegate;
  final FixturePosixFileSystem _fs;
  final p.Context _posix;

  @override
  Directory get parent =>
      FixturePosixDirectory(_posix.dirname(path), _delegate.parent, _posix);

  @override
  bool existsSync() => _delegate.existsSync();

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      _delegate.readAsStringSync(encoding: encoding);

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _delegate.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    await _delegate.writeAsBytes(bytes, mode: mode, flush: flush);
    return this;
  }

  @override
  String resolveSymbolicLinksSync() =>
      _fs.logical(_delegate.resolveSymbolicLinksSync());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class FixturePosixDirectory implements Directory {
  FixturePosixDirectory(this.path, this._delegate, this._posix);

  @override
  final String path;
  final Directory _delegate;
  final p.Context _posix;

  @override
  bool existsSync() => _delegate.existsSync();

  @override
  void createSync({bool recursive = false}) =>
      _delegate.createSync(recursive: recursive);

  @override
  Future<Directory> createTemp([String? prefix]) async {
    final created = await _delegate.createTemp(prefix);
    return FixturePosixDirectory(
      _posix.join(path, p.basename(created.path)),
      created,
      _posix,
    );
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _delegate.delete(recursive: recursive);

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => [
    for (final entry in _delegate.listSync(
      recursive: recursive,
      followLinks: followLinks,
    ))
      switch (entry) {
        Directory() => FixturePosixDirectory(
          _posix.join(path, p.basename(entry.path)),
          entry,
          _posix,
        ),
        _ => entry,
      },
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class FixtureWindowsFileSystem implements HostFileSystemInterface {
  FixtureWindowsFileSystem(this.backing);

  final String backing;
  final windows = p.Context(style: p.Style.windows, current: r'C:\');

  String physical(String path) {
    if (p.equals(path, backing) || p.isWithin(backing, path)) return path;
    return p.joinAll([
      backing,
      ...windows.split(windows.normalize(windows.absolute(path))).skip(1),
    ]);
  }

  @override
  File file(String path) => File(physical(path));
  @override
  Directory directory(String path) => Directory(physical(path));
  @override
  Link link(String path) => Link(physical(path));
  @override
  void makeExecutable(String path) {}
  @override
  void setPermissions(String path, int mode) {}
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      link(destination).create(target);
}
