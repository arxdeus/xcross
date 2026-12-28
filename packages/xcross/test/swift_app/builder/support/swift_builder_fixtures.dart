// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/composition/swiftpm/swiftpm_checkout.dart';
import 'package:xcross/src/composition/swiftpm/swiftpm_foundation.dart';
import 'package:xcross/src/host/linux/swiftpm/host_build_services.dart';
import 'package:xcross/src/host/linux/swiftpm/swiftpm_host_policy.dart';
import 'package:xcross/src/host/shared/flutter/posix_toolchain_plugin_layout.dart';
import 'package:xcross/src/host/shared/swiftpm/artifact_publication_lock.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_artifact_copy_policy.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_artifact_filesystem.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_build_execution.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_checkout_attributes.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_checkout_link_creator.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_checkout_link_policy.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_checkout_manifest_policy.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_dependency_preparation.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_gate_platform.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_swiftpm_host_policy.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_toolchain.dart';
import 'package:xcross/src/shared/swiftpm/apple_host_tools.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/artifact_publication_coordinator.dart';
import 'package:xcross/src/shared/swiftpm/artifact_transport.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/checkout_manifest_normalizer.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/librarian_resolver.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/shared/swiftpm/runtime.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';
import 'package:xcross/src/target/iphone/swift_app/iphone_swift_app_target.dart';
import 'package:xcross/src/target/iphone/swiftpm/iphone_swiftpm_target.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';
import 'package:xcross/src/target/simulator/swift_app/simulator_swift_app_target.dart';
import 'package:xcross/src/target/simulator/swiftpm/simulator_swiftpm_target.dart';

import '../../../apple/support/linkable_macho_fixture.dart';

@internal
final class FixtureModuleWarmupPolicy extends PosixSwiftPmHostPolicy {
  const FixtureModuleWarmupPolicy();

  @override
  bool get warmsImplicitModules => true;
}

/// Recorded invocation observed by [FixtureProcessHandler].
@internal
final class FixtureInvocation {
  const FixtureInvocation({
    required this.executable,
    required this.arguments,
    required this.workingDirectory,
    required this.platformFolders,
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final String? platformFolders;
}

/// Capturing [LogOutput] for assertions on warnings and trace logs.
@internal
final class RecordingLogOutput implements LogOutput {
  final List<String> stdoutLines = [];
  final List<String> stderrLines = [];

  @override
  bool get supportsAnsi => false;

  @override
  int get terminalColumns => 80;

  @override
  void stdout(String message) => stdoutLines.add(message);

  @override
  void stderr(String message) => stderrLines.add(message);

  @override
  void write(String message) => stdoutLines.add(message);
}

/// Wrapper host delegating paths/environment/filesystem to [detectPlatformHost]
/// while routing process execution through [FixtureProcessHandler].
@internal
final class FixtureBuilderHost implements PlatformHostInterface {
  FixtureBuilderHost(
    this.inner, {
    required this.processes,
    required this.environment,
    HostPathsInterface? pathsOverride,
  }) : _paths = pathsOverride ?? inner.paths;

  final PlatformHostInterface inner;
  @override
  final HostProcessInterface processes;
  @override
  final HostEnvironmentInterface environment;
  final HostPathsInterface _paths;

  @override
  String get name => inner.name;

  @override
  String get architecture => inner.architecture;

  @override
  HostPathsInterface get paths => _paths;

  @override
  HostFileSystemInterface get fileSystem => inner.fileSystem;
}

/// Custom [HostPathsInterface] overriding config/cache/current dirs cleanly.
@internal
final class FixtureHostPaths implements HostPathsInterface {
  const FixtureHostPaths(
    this.inner, {
    required this.configRoot,
    required this.cacheRoot,
    required this.temporaryRoot,
  });

  final HostPathsInterface inner;
  @override
  final String configRoot;
  @override
  final String cacheRoot;
  @override
  final String temporaryRoot;

  @override
  p.Context get context => inner.context;

  @override
  String ioPath(String path) => inner.ioPath(path);

  @override
  String executableName(String name, {String extension = '.exe'}) =>
      inner.executableName(name, extension: extension);

  @override
  String pathKey(String path) => inner.pathKey(path);

  @override
  String toolNameKey(String name) => inner.toolNameKey(name);
}

/// Custom [HostEnvironmentInterface] using host-native path list delimiters.
@internal
final class FixtureHostEnvironment implements HostEnvironmentInterface {
  const FixtureHostEnvironment(this.inner, this.values);

  final HostEnvironmentInterface inner;
  @override
  final Map<String, String> values;

  @override
  String? lookup(Map<String, String> environment, String key) =>
      inner.lookup(environment, key);

  @override
  Map<String, String> overlay(
    Map<String, String> base,
    Map<String, String> overrides,
  ) => inner.overlay(base, overrides);

  @override
  List<String> splitPathList(String value) => inner.splitPathList(value);

  @override
  String joinPathList(Iterable<String> values) => inner.joinPathList(values);

  @override
  List<String> executableCandidates(
    String name,
    Map<String, String> environment,
  ) => inner.executableCandidates(name, environment);
}

/// Scripted process runner simulating Apple/LLVM/SwiftPM tools cross-platform.
@internal
final class FixtureProcessHandler implements HostProcessInterface {
  FixtureProcessHandler({
    required this.delegate,
    required this.fakeBinDir,
    required this.paths,
    required this.swiftResourceDir,
    this.swiftBuildUsesTripleDirectory = false,
    this.onSwiftBuild,
    this.onToolRun,
  });

  final HostProcessInterface delegate;
  final String fakeBinDir;
  final HostPathsInterface paths;
  final String swiftResourceDir;
  final bool swiftBuildUsesTripleDirectory;
  final void Function(
    List<String> arguments,
    String outputDir,
    String scratchDir,
  )?
  onSwiftBuild;
  final CapturedProcess? Function(
    String toolName,
    List<String> arguments,
    String? workingDirectory,
  )?
  onToolRun;

  final List<FixtureInvocation> invocations = [];
  final Map<String, String> dumpPackageByDirectory = {};

  @override
  ProcessExitDiagnostic describeExit(int exitCode) =>
      delegate.describeExit(exitCode);

  @override
  Future<String?> findOnShellPath(
    String name, {
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    final candidate = paths.context.join(
      fakeBinDir,
      paths.executableName(name),
    );
    return File(paths.ioPath(candidate)).existsSync() ? candidate : null;
  }

  @override
  Future<void> killTree(
    Process process, {
    Map<String, String>? environment,
    Map<String, String> executableOverrides = const {},
  }) async {}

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
    invocations.add(
      FixtureInvocation(
        executable: executable,
        arguments: List<String>.unmodifiable(arguments),
        workingDirectory: workingDirectory,
        platformFolders: environment?['XCODE_EXTRA_PLATFORM_FOLDERS'],
      ),
    );

    final ctx = paths.context;
    final toolName = ctx.basenameWithoutExtension(executable).toLowerCase();

    if (onToolRun case final custom?) {
      final result = custom(toolName, arguments, workingDirectory);
      if (result != null) {
        return FixtureChildProcess(
          stdout: result.stdout,
          stderr: result.stderr,
          exitCode: result.exitCode,
        );
      }
    }

    if (toolName == 'ld64.lld' || toolName == 'ld64') {
      if (arguments.contains('--version')) {
        return FixtureChildProcess(stdout: 'LLD 21.0.0\n');
      }
      _writeOutFlag(arguments, bytes: linkableMachODylib());
      return FixtureChildProcess();
    }

    if (toolName == 'clang' || toolName == 'clang++') {
      if (arguments.contains('--version')) {
        return FixtureChildProcess(stdout: 'clang version 21.0.0\n');
      }
      if (arguments.contains('-print-targets') ||
          arguments.contains('-print-target-triple')) {
        return FixtureChildProcess(stdout: 'arm64-apple-ios\n');
      }
      if (arguments.contains('-shared')) {
        _writeOutFlag(arguments, bytes: linkableMachODylib());
      } else if (arguments.contains('-c')) {
        _writeOutFlag(arguments, bytes: utf8.encode('fake-obj'));
      } else {
        _writeOutFlag(arguments, bytes: linkableMachO());
      }
      return FixtureChildProcess();
    }

    if (toolName == 'llvm-ar' || toolName == 'ar') {
      if (arguments.length >= 2 && arguments.first == 'rcs') {
        File(paths.ioPath(arguments[1]))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('!<arch>\n');
      }
      return FixtureChildProcess();
    }

    if (toolName == 'swiftc') {
      if (arguments.contains('-print-target-info')) {
        return FixtureChildProcess(
          stdout: jsonEncode({
            'compilerVersion': 'Swift version 6.2',
            'paths': {'runtimeResourcePath': swiftResourceDir},
          }),
        );
      }
      if (arguments.contains('-emit-module-path')) {
        final idx = arguments.indexOf('-emit-module-path');
        File(paths.ioPath(arguments[idx + 1]))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('SWIFT_MODULE_FIXTURE');
      }
      if (arguments.contains('-emit-objc-header-path')) {
        final idx = arguments.indexOf('-emit-objc-header-path');
        File(paths.ioPath(arguments[idx + 1]))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('// Generated Swift ObjC bridging header\n');
      }
      if (arguments.contains('-output-file-map')) {
        final idx = arguments.indexOf('-output-file-map');
        final map = jsonDecode(
          File(paths.ioPath(arguments[idx + 1])).readAsStringSync(),
        );
        if (map is Map) {
          for (final entry in map.values) {
            if (entry is Map && entry['object'] is String) {
              File(paths.ioPath(entry['object'] as String))
                ..parent.createSync(recursive: true)
                ..writeAsStringSync('swift-obj');
            }
          }
        }
      }
      if (arguments.contains('-emit-library')) {
        _writeOutFlag(arguments, bytes: linkableMachODylib());
      } else if (arguments.contains('-c')) {
        _writeOutFlag(arguments, bytes: utf8.encode('swift-obj'));
      } else {
        _writeOutFlag(arguments, bytes: linkableMachO());
      }
      return FixtureChildProcess();
    }

    if (toolName == 'git') {
      if (arguments.contains('checkout') && workingDirectory != null) {
        File(paths.ioPath(ctx.join(workingDirectory, 'Package.swift')))
          ..createSync(recursive: true)
          ..writeAsStringSync('// swift-tools-version: 6.1\n');
      }
      return FixtureChildProcess();
    }

    if ((toolName == 'swift-package' || toolName == 'swift') &&
        arguments.contains('dump-package')) {
      final dir = workingDirectory ?? ctx.current;
      final normalized = ctx.normalize(dir);
      final json = dumpPackageByDirectory[normalized];
      if (json != null) {
        return FixtureChildProcess(stdout: json);
      }
      return FixtureChildProcess(exitCode: 1, stderr: 'dump-package stub');
    }

    if (toolName == 'swift-build' || toolName == 'swift') {
      return _handleSwiftBuild(arguments, ctx);
    }

    return FixtureChildProcess();
  }

  FixtureChildProcess _handleSwiftBuild(List<String> arguments, p.Context ctx) {
    final scratchIdx = arguments.indexOf('--scratch-path');
    final scratchDir = scratchIdx >= 0 ? arguments[scratchIdx + 1] : '';
    final configIdx = arguments.indexOf('--configuration');
    final config = configIdx >= 0 ? arguments[configIdx + 1] : 'debug';
    final sdkIdx = arguments.indexOf('--swift-sdk');
    final tripleIdx = sdkIdx >= 0 ? sdkIdx : arguments.indexOf('--triple');
    final triple = tripleIdx >= 0
        ? arguments[tripleIdx + 1]
        : 'arm64-apple-ios';
    final tripleDir = triple.replaceAll(RegExp(r'ios\d+(\.\d+)*'), 'ios');
    final swiftBuild = arguments.contains('swiftbuild');
    final platform = triple.endsWith('-simulator')
        ? 'iphonesimulator'
        : 'iphoneos';
    final configuration = config == 'release' ? 'Release' : 'Debug';
    final outDir = swiftBuild
        ? ctx.join(
            scratchDir,
            swiftBuildUsesTripleDirectory ? tripleDir : 'out',
            'Products',
            '$configuration-$platform',
          )
        : tripleIdx >= 0
        ? ctx.join(scratchDir, tripleDir, config)
        : ctx.join(scratchDir, config);

    if (arguments.contains('--show-bin-path')) {
      return FixtureChildProcess(stdout: '$outDir\n');
    }

    Directory(paths.ioPath(outDir)).createSync(recursive: true);
    final packagePathIdx = arguments.indexOf('--package-path');
    final packagePath =
        packagePathIdx >= 0 && packagePathIdx + 1 < arguments.length
        ? arguments[packagePathIdx + 1]
        : '';

    String? productName;
    final productIdx = arguments.indexOf('--product');
    if (productIdx >= 0 && productIdx + 1 < arguments.length) {
      productName = arguments[productIdx + 1];
    } else {
      for (final arg in arguments) {
        if (arg.startsWith('--product=')) {
          productName = arg.substring('--product='.length);
          break;
        }
      }
    }
    if (productName == openAppleMacrosProduct ||
        ctx.basename(packagePath) == 'OpenAppleMacros') {
      File(
          paths.ioPath(
            ctx.join(outDir, paths.executableName(openAppleMacrosProduct)),
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('macro-server-fixture');
      return FixtureChildProcess();
    }
    void writeModule(String name) {
      final path = swiftBuild
          ? ctx.join(outDir, '$name.swiftmodule', '$tripleDir.swiftmodule')
          : ctx.join(outDir, 'Modules', '$name.swiftmodule');
      File(paths.ioPath(path))
        ..createSync(recursive: true)
        ..writeAsStringSync('SWIFT_MODULE_FIXTURE');
    }

    if (!swiftBuild) {
      File(paths.ioPath(ctx.join(scratchDir, '$config.yaml')))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('client:\n  name: basic\n');
      File(
        paths.ioPath(ctx.join(outDir, 'description.json')),
      ).writeAsStringSync(jsonEncode({'swiftCommands': <String, Object>{}}));
    }
    if (productName != null && productName.isNotEmpty) {
      if (productName == 'AppPackageDependencies') {
        File(
          paths.ioPath(ctx.join(outDir, 'lib$productName.dylib')),
        ).writeAsBytesSync(linkableMachODylib());
      } else {
        File(
          paths.ioPath(ctx.join(outDir, productName)),
        ).writeAsBytesSync(linkableMachO());
      }
      writeModule(productName);
    } else if (ctx.basename(packagePath) == 'xcode-swiftpm-deps') {
      const plan = 'libAppPackageDependenciesLinkPlan.dylib';
      File(
        paths.ioPath(ctx.join(outDir, 'libAppPackageDependencies.a')),
      ).writeAsStringSync('!<arch>\n');
      File(
        paths.ioPath(ctx.join(outDir, plan)),
      ).writeAsBytesSync(linkableMachODylib());
      File(
          paths.ioPath(
            ctx.join(
              ctx.dirname(ctx.dirname(outDir)),
              'Intermediates.noindex',
              'XCBuildData',
              'deps.xcbuilddata',
              'manifest.json',
            ),
          ),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'commands': {
              'Ld plan': {
                'args': ['clang', '-lz', '-o', ctx.join(outDir, plan)],
              },
            },
          }),
        );
      writeModule('AppPackageDependencies');
    }

    onSwiftBuild?.call(arguments, outDir, scratchDir);
    return FixtureChildProcess();
  }

  void _writeOutFlag(List<String> arguments, {required List<int> bytes}) {
    final expanded = _expandResponseFiles(arguments);
    final idx = expanded.lastIndexOf('-o');
    if (idx < 0 || idx + 1 >= expanded.length) return;
    final outFile = File(paths.ioPath(expanded[idx + 1]));
    outFile.parent.createSync(recursive: true);
    outFile.writeAsBytesSync(bytes);
  }

  List<String> _expandResponseFiles(List<String> arguments) {
    final result = <String>[];
    for (final arg in arguments) {
      if (arg.startsWith('@') && arg.length > 1) {
        final file = File(paths.ioPath(arg.substring(1)));
        if (file.existsSync()) {
          for (final line in file.readAsLinesSync()) {
            final trimmed = line.trim();
            if (trimmed.isNotEmpty) {
              result.add(
                trimmed.startsWith('"') && trimmed.endsWith('"')
                    ? trimmed.substring(1, trimmed.length - 1)
                    : trimmed,
              );
            }
          }
          continue;
        }
      }
      result.add(arg);
    }
    return result;
  }
}

/// Complete fixture environment including temp dirs, minimal Darwin SDK bundle,
/// fake tools, and helper target/toolchain/builder factories.
@internal
final class SwiftBuilderFixtureHarness {
  SwiftBuilderFixtureHarness._({
    required this.rootDir,
    required this.sdkBundleDir,
    required this.fakeBinDir,
    required this.swiftResourceDir,
    required this.host,
    required this.processHandler,
    required this.logOutput,
    required this.log,
    required this.runner,
  });

  factory SwiftBuilderFixtureHarness.create({
    bool swiftBuildUsesTripleDirectory = false,
    void Function(List<String> arguments, String outputDir, String scratchDir)?
    onSwiftBuild,
    CapturedProcess? Function(
      String toolName,
      List<String> arguments,
      String? workingDirectory,
    )?
    onToolRun,
  }) {
    final realHost = detectPlatformHost();
    final ctx = realHost.paths.context;
    final tmp = Directory.systemTemp.createTempSync('xcross_swift_builder_');
    final configDir = ctx.join(tmp.path, 'config');
    final cacheDir = ctx.join(tmp.path, 'cache');
    final tempSubdir = ctx.join(tmp.path, 'tmp');
    final fakeBinDir = ctx.join(tmp.path, 'bin');
    final sdkBundle = ctx.join(
      configDir,
      'xcross',
      'swift-sdks',
      'xcross-darwin.artifactbundle',
    );
    Directory(configDir).createSync(recursive: true);
    Directory(cacheDir).createSync(recursive: true);
    Directory(tempSubdir).createSync(recursive: true);
    Directory(fakeBinDir).createSync(recursive: true);

    final swiftResourceDir = ctx.join(
      sdkBundle,
      'Developer',
      'Toolchains',
      'XcodeDefault.xctoolchain',
      'usr',
      'lib',
      'swift',
    );
    _createDarwinSdkBundle(
      ctx,
      sdkBundle: sdkBundle,
      swiftResourceDir: swiftResourceDir,
    );

    for (final tool in const [
      'xcross',
      'git',
      'swift',
      'swiftc',
      'swift-build',
      'swift-package',
      'clang',
      'clang++',
      'ld64.lld',
      'llvm-ar',
      'OpenAppleMacrosServer',
    ]) {
      final path = ctx.join(fakeBinDir, realHost.paths.executableName(tool));
      File(path).writeAsStringSync('#!/bin/sh\nexit 0\n');
      realHost.fileSystem.makeExecutable(path);
    }

    final hostPaths = FixtureHostPaths(
      realHost.paths,
      configRoot: configDir,
      cacheRoot: cacheDir,
      temporaryRoot: tempSubdir,
    );
    final envValues = realHost.environment.overlay(
      realHost.environment.values,
      {'PATH': fakeBinDir, 'XCROSS_CACHE_DIR': cacheDir},
    );
    final handler = FixtureProcessHandler(
      delegate: realHost.processes,
      fakeBinDir: fakeBinDir,
      paths: hostPaths,
      swiftResourceDir: swiftResourceDir,
      swiftBuildUsesTripleDirectory: swiftBuildUsesTripleDirectory,
      onSwiftBuild: onSwiftBuild,
      onToolRun: onToolRun,
    );
    final fixtureHost = FixtureBuilderHost(
      realHost,
      processes: handler,
      environment: FixtureHostEnvironment(realHost.environment, envValues),
      pathsOverride: hostPaths,
    );
    final logOutput = RecordingLogOutput();
    final log = Log(output: logOutput, verbose: true);
    final runner = ProcessRunner<PlatformHostInterface>(
      fixtureHost,
      log: log,
      stdinStream: const Stream<List<int>>.empty(),
      stdoutSink: stdout,
      stderrSink: stderr,
    );

    return SwiftBuilderFixtureHarness._(
      rootDir: tmp,
      sdkBundleDir: sdkBundle,
      fakeBinDir: fakeBinDir,
      swiftResourceDir: swiftResourceDir,
      host: fixtureHost,
      processHandler: handler,
      logOutput: logOutput,
      log: log,
      runner: runner,
    );
  }

  final Directory rootDir;
  final String sdkBundleDir;
  final String fakeBinDir;
  final String swiftResourceDir;
  final FixtureBuilderHost host;
  final FixtureProcessHandler processHandler;
  final RecordingLogOutput logOutput;
  final Log log;
  final ProcessRunner<PlatformHostInterface> runner;

  p.Context get paths => host.paths.context;

  SwiftAppTarget<PlatformHostInterface> iphoneTarget() =>
      IPhoneSwiftAppTarget(IPhoneTarget(host));

  SwiftAppTarget<PlatformHostInterface> simulatorTarget() =>
      SimulatorSwiftAppTarget(SimulatorTarget(host));

  DarwinToolchainLocationsInterface get darwinLocations =>
      const FixtureDarwinToolchainLocations();

  SwiftToolchain<PlatformHostInterface> resolveSyncFixtureToolchain(
    SwiftAppTarget<PlatformHostInterface> target, {
    CommandLineSpiller spiller = const PassthroughCommandLineSpiller(),
  }) {
    final repo = DarwinSdkRepository(
      host,
      log: log,
      installBundle: sdkBundleDir,
    );
    final sdk = repo.current()!;
    final sdkPath = repo.iosSdk(sdk, target: target.buildPlatform);
    return SwiftToolchain(
      target: target,
      sdk: sdk,
      sdkPath: sdkPath,
      sdkVersion: '26.5',
      swiftc: paths.join(fakeBinDir, host.paths.executableName('swiftc')),
      clang: paths.join(fakeBinDir, host.paths.executableName('clang')),
      clangxx: paths.join(fakeBinDir, host.paths.executableName('clang++')),
      ld64Lld: paths.join(fakeBinDir, host.paths.executableName('ld64.lld')),
      llvmAr: paths.join(fakeBinDir, host.paths.executableName('llvm-ar')),
      swiftResourceDir: swiftResourceDir,
      clangBuiltinsDir: paths.join(swiftResourceDir, 'clang', 'include'),
      compilerRtLibrary: paths.join(
        sdkBundleDir,
        'Developer',
        'Toolchains',
        'XcodeDefault.xctoolchain',
        'usr',
        'lib',
        'clang',
        '21',
        'lib',
        'darwin',
        target.compilerRtName,
      ),
      subframeworksDir: paths.join(
        sdkPath,
        'System',
        'Library',
        'SubFrameworks',
      ),
      commandLineSpiller: spiller,
    );
  }

  SwiftPmPackageBuilder<PlatformHostInterface> createSwiftPmBuilder(
    SwiftAppTarget<PlatformHostInterface> target, {
    SwiftPmBackend backend = const SwiftBuildBackend(),
    SwiftPmHostPolicy hostPolicy = const LinuxSwiftPmHostPolicy(),
  }) {
    final repo = DarwinSdkRepository<PlatformHostInterface>(
      host,
      log: log,
      installBundle: sdkBundleDir,
    );
    final toolchainResolver = DarwinToolchainResolver<PlatformHostInterface>(
      runner,
      darwinLocations,
    );
    final pmPolicy = target.embedsEntitlements
        ? IPhoneSwiftPmTarget<PlatformHostInterface>(IPhoneTarget(host))
        : SimulatorSwiftPmTarget<PlatformHostInterface>(SimulatorTarget(host));
    final appleTools = AppleToolShimResolver<PlatformHostInterface>(
      pmPolicy.target,
      runner,
      repo,
      toolchainResolver,
      hostTools: FixtureAppleHostTools(host),
      executable: paths.join(fakeBinDir, host.paths.executableName('xcross')),
    );
    final artifactFs = PosixSwiftPmArtifactFileSystem(host);
    final parts = SwiftPmCheckoutAssemblyParts.prepare(
      runner: runner,
      fileSystem: artifactFs,
    );
    const attrs = PosixSwiftPmCheckoutAttributes();
    final checkout = assembleSwiftPmCheckout(
      parts: parts,
      gitPolicy: const PosixSwiftPmCheckoutGitPolicy(),
      fallback: PosixSwiftPmCheckoutFallback(
        fileSystem: artifactFs,
        filesystem: parts.filesystem,
        graph: parts.graph,
      ),
      attributes: attrs,
      linkCreator: PosixSwiftPmCheckoutLinkCreator(artifactFs),
    );
    final normalizer = SwiftPmCheckoutManifestNormalizer(
      fileSystem: artifactFs,
      filesystem: parts.filesystem,
      attributes: attrs,
      policy: PosixSwiftPmVendoredManifestPolicy(
        sourceNormalizer: parts.sourceNormalizer,
        sourceFallback: parts.sourceFallback,
      ),
    );
    const sdkIdentity = FixtureSwiftPmSdkIdentity();
    final coordinator = SwiftPmPublicationCoordinator(
      locks: FileSwiftPmPublicationLockProvider(artifactFs),
      pathKey: host.paths.pathKey,
    );
    const transport = HttpSwiftPmArchiveTransport(createClient: HttpClient.new);
    final copyPolicy = PosixSwiftPmArtifactCopyPolicy(artifactFs);
    final librarianResolver = SwiftPmLibrarianResolver<PlatformHostInterface>(
      runner: runner,
      filesystem: parts.filesystem,
      lookup: DarwinSwiftPmLlvmToolLookup(toolchainResolver),
    );
    final hostBuildServices =
        LinuxSwiftPmHostBuildServices<PlatformHostInterface>(
          target: pmPolicy.target,
          filesystem: parts.filesystem,
          sdkIdentity: sdkIdentity,
        );
    final foundation = prepareSwiftPmFoundation(
      backend: backend,
      hostBuildServices: hostBuildServices,
      librarianResolver: librarianResolver,
      policy: pmPolicy,
      runner: runner,
      sdkRepository: repo,
      toolchainResolver: toolchainResolver,
      tools: appleTools,
      hostPolicy: hostPolicy,
      artifactFileSystem: artifactFs,
      sdkIdentity: sdkIdentity,
      publicationCoordinator: coordinator,
      transport: transport,
      copyPolicy: copyPolicy,
      filesystem: parts.filesystem,
      checkoutAttributes: attrs,
    );

    final runtime = SwiftPmRuntime<PlatformHostInterface>(
      pmPolicy,
      runner,
      repo,
      toolchainResolver,
      appleTools,
      hostPolicy,
      artifactFs,
      sdkIdentity,
      coordinator,
      transport,
      copyPolicy,
      PosixSwiftPmBuildExecution(runner: runner),
      PosixSwiftPmDependencyPreparation(
        runner: runner,
        processPolicy: foundation.processPolicy,
        networkRetry: foundation.networkRetry,
      ),
      checkout,
      attrs,
      normalizer,
      foundation,
      PosixSwiftPmGatePlatform(fileSystem: artifactFs),
    );
    return SwiftPmPackageBuilder(runtime);
  }

  void dispose() {
    if (rootDir.existsSync()) {
      rootDir.deleteSync(recursive: true);
    }
  }

  static void _createDarwinSdkBundle(
    p.Context ctx, {
    required String sdkBundle,
    required String swiftResourceDir,
  }) {
    for (final rel in const ['info.json', 'swift-sdk.json', 'toolset.json']) {
      File(ctx.join(sdkBundle, rel))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{}');
    }
    File(ctx.join(swiftResourceDir, 'iphoneos', 'layouts-arm64.yaml'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('[]');
    File(ctx.join(swiftResourceDir, 'iphonesimulator', 'layouts-arm64.yaml'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('[]');
    File(
        ctx.join(
          sdkBundle,
          'Developer',
          'Runtimes',
          'XcodeDefault.xctoolchain',
          'usr',
          'bin',
          'layouts-arm64.yaml',
        ),
      )
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('[]');

    File(ctx.join(swiftResourceDir, 'clang', 'include', 'stdarg.h'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('/* fixture */\n');

    final compilerRtDir = ctx.join(
      sdkBundle,
      'Developer',
      'Toolchains',
      'XcodeDefault.xctoolchain',
      'usr',
      'lib',
      'clang',
      '21',
      'lib',
      'darwin',
    );
    Directory(compilerRtDir).createSync(recursive: true);
    File(
      ctx.join(compilerRtDir, 'libclang_rt.ios.a'),
    ).writeAsStringSync('!<arch>\n');
    File(
      ctx.join(compilerRtDir, 'libclang_rt.iossim.a'),
    ).writeAsStringSync('!<arch>\n');

    for (final pair in const [
      ('iPhoneOS', 'iPhoneOS26.5.sdk'),
      ('iPhoneSimulator', 'iPhoneSimulator26.5.sdk'),
    ]) {
      final sdkDir = ctx.join(
        sdkBundle,
        'Developer',
        'Platforms',
        '${pair.$1}.platform',
        'Developer',
        'SDKs',
        pair.$2,
      );
      Directory(
        ctx.join(
          sdkDir,
          'System',
          'Library',
          'Frameworks',
          'Foundation.framework',
        ),
      ).createSync(recursive: true);
      File(
        ctx.join(
          sdkDir,
          'System',
          'Library',
          'Frameworks',
          'Foundation.framework',
          'Foundation.tbd',
        ),
      ).writeAsStringSync('--- !tapi-tbd\n');
      Directory(
        ctx.join(sdkDir, 'System', 'Library', 'SubFrameworks'),
      ).createSync(recursive: true);
      final name = pair.$1.toLowerCase();
      final platformDir = ctx.dirname(ctx.dirname(ctx.dirname(sdkDir)));
      File(ctx.join(platformDir, 'Info.plist')).writeAsStringSync(
        '<plist version="1.0"><dict><key>Name</key><string>$name</string></dict></plist>',
      );
      File(ctx.join(sdkDir, 'SDKSettings.json')).writeAsStringSync(
        jsonEncode({'CanonicalName': name, 'Version': '26.5'}),
      );
      Directory(
        ctx.join(sdkDir, 'usr', 'lib', 'swift'),
      ).createSync(recursive: true);
    }

    File(ctx.join(sdkBundle, '.xcross-tbd-patch-v1')).writeAsStringSync('ok');
  }
}

/// Returns whether a Mach-O binary carries an `LC_CODE_SIGNATURE` load command.
@internal
bool hasMachOCodeSignature(Uint8List bytes) {
  final file = MachOFile.parse(
    bytes,
    invalid: (message) => throw FormatException(message),
  );
  return file.commands.any((command) => command.type == 0x1d);
}

/// Minimal `MH_DYLIB` arm64 Mach-O fixture for library/framework tests.
@internal
Uint8List linkableMachODylib() {
  final bytes = Uint8List.fromList(linkableMachO());
  ByteData.sublistView(bytes).setUint32(12, 6, Endian.little); // MH_DYLIB
  return bytes;
}

@internal
final class FixtureDarwinToolchainLocations
    implements DarwinToolchainLocationsInterface {
  const FixtureDarwinToolchainLocations();

  @override
  List<String> llvmToolDirectories() => const [];

  @override
  String get linkerInstallationHint => '';

  @override
  String get clangInstallationHint => '';
}

@internal
final class FixtureAppleHostTools
    implements AppleHostTools<PlatformHostInterface> {
  const FixtureAppleHostTools(this.host);

  @override
  final PlatformHostInterface host;

  @override
  ToolchainPluginLayoutInterface get toolchainPluginLayout =>
      const PosixToolchainPluginLayout();

  @override
  Future<HostCompiler> compiler(String clang) async =>
      (executable: clang, arguments: const <String>[]);

  @override
  Future<String> forwarder(String executable, String? launcher) async =>
      launcher ?? executable;
}

@internal
final class FixtureSwiftPmSdkIdentity implements SwiftPmSdkIdentity {
  const FixtureSwiftPmSdkIdentity();

  @override
  Future<Map<String, Object>> sdkBuildIdentity(String sdkRoot) async => const {
    'sdk': 'fixture',
  };

  @override
  Future<String?> hostToolchainMismatch(String sdkRoot) async => null;

  @override
  String mismatchGuidance(String? detail) => '';

  @override
  Future<Map<String, Object>> swiftPmBuildToolchainIdentity({
    required String cCompilerPath,
    required String cxxCompilerPath,
    required String linkerPath,
    required String librarianPath,
  }) async => const {'toolchain': 'fixture'};

  @override
  Future<Map<String, Object>> hostToolchainIdentity() async => const {
    'host': 'fixture',
  };

  @override
  String get platformIdentity => 'fixture';
}

@internal
final class FixtureChildProcess implements Process {
  FixtureChildProcess({
    this.stdoutText = '',
    this.stderrText = '',
    int exitCode = 0,
    String? stdout,
    String? stderr,
  }) : _stdout = stdout ?? stdoutText,
       _stderr = stderr ?? stderrText,
       _exitCode = exitCode;

  final String stdoutText;
  final String stderrText;
  final String _stdout;
  final String _stderr;
  final int _exitCode;

  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode(_stdout));

  @override
  Stream<List<int>> get stderr => Stream.value(utf8.encode(_stderr));

  @override
  IOSink get stdin => IOSink(const FixtureNullConsumer());

  @override
  Future<int> get exitCode => Future.value(_exitCode);

  @override
  int get pid => 0;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

@internal
final class FixtureNullConsumer implements StreamConsumer<List<int>> {
  const FixtureNullConsumer();

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();

  @override
  Future<void> close() async {}
}
