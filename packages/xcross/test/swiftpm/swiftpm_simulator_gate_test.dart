// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:crypto/crypto.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/swiftpm/gate_platform.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/build_plan.dart';
import 'package:xcross/src/shared/swiftpm/gate_execution.dart';
import 'package:xcross/src/shared/swiftpm/gate_mode.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/process_policy.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_binary_fixture.dart';
import 'package:xcross/src/target/simulator/flutter/simulator_flutter_target.dart';

import 'support/checkout_test_context.dart';
import 'swiftpm_test_context.dart';

void main() {
  late Directory root;
  setUp(() {
    final temporary = Directory.systemTemp.createTempSync('gate-test-');
    root = Directory(temporary.resolveSymbolicLinksSync());
  });
  tearDown(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  test(
    testOn: '!windows',
    'fixture generator respects selected mapped namespace',
    () {
      final context = CheckoutTestContext(root, (_) => CheckoutTestProcess());
      addTearDown(context.output.close);
      final logicalRoot = p.join(root.path, 'logical');
      final physicalRoot = p.join(root.path, 'mapped');
      final fileSystem = MappedGateFixtureFileSystem(
        logicalRoot: logicalRoot,
        physicalRoot: physicalRoot,
        delegate: context.host.fileSystem,
        paths: context.host.paths.context,
      );
      final generator = SwiftPmBinaryFixtureGenerator(
        fileSystem: fileSystem,
        paths: context.host.paths.context,
      );
      final fixture = generator.generate(
        root: p.join(logicalRoot, 'first'),
        archiveUrl: Uri.parse('https://fixture.invalid/BinaryFixture.zip'),
      );
      expect(
        fixture.pluginRoot.path,
        p.join(physicalRoot, 'first', 'binary_fixture_plugin'),
      );
      expect(fileSystem.acquisitions, hasLength(8));
      final second = generator.generate(
        root: p.join(logicalRoot, 'second'),
        archiveUrl: Uri.parse('https://fixture.invalid/BinaryFixture.zip'),
      );
      expect(fileSystem.acquisitions, hasLength(16));
      expect(
        fixture.archive.readAsBytesSync(),
        second.archive.readAsBytesSync(),
      );
      expect(fixture.checksum, second.checksum);
      expect(
        fixture.checksum,
        sha256.convert(fixture.archive.readAsBytesSync()).toString(),
      );
      final manifest = fileSystem
          .file(
            p.join(
              logicalRoot,
              'first',
              'binary_fixture_plugin',
              'ios',
              'binary_fixture_plugin',
              'Package.swift',
            ),
          )
          .readAsStringSync();
      expect(manifest, contains('checksum: "${fixture.checksum}"'));
      expect(manifest, contains('import PackageDescription'));
      expect(
        fileSystem
            .file(
              p.join(
                logicalRoot,
                'first',
                'binary_fixture_plugin',
                'pubspec.yaml',
              ),
            )
            .existsSync(),
        isTrue,
      );
      expect(
        fileSystem
            .file(
              p.join(
                logicalRoot,
                'first',
                'binary_fixture_plugin',
                'ios',
                'binary_fixture_plugin',
                'Sources',
                'binary_fixture_plugin',
                'BinaryFixturePlugin.swift',
              ),
            )
            .existsSync(),
        isTrue,
      );
      final decoded = ZipDecoder().decodeBytes(
        fixture.archive.readAsBytesSync(),
      );
      final names = decoded.files.map((entry) => entry.name).toList();
      expect(names, orderedEquals([...names]..sort()));
      expect(names.every((name) => !name.contains(r'\')), isTrue);
      expect(Directory(logicalRoot).existsSync(), isFalse);

      final frameworks = <Directory>[];
      for (final order in [false, true]) {
        final directory = p.join(
          logicalRoot,
          order ? 'tree-second' : 'tree-first',
        );
        final framework = generator.generateXcframework(
          root: directory,
          name: 'GateFixture',
          library: const SwiftPmBinaryFixtureLibrary(identifier: 'ios-arm64'),
        );
        for (final name in order ? ['Z.txt', 'A.txt'] : ['A.txt', 'Z.txt']) {
          fileSystem
              .file(p.join(directory, 'GateFixture.xcframework', name))
              .writeAsStringSync(name);
        }
        frameworks.add(framework);
        generator.writeGatePackage(
          root: directory,
          targetName: 'GateFixture',
          path: 'GateFixture.xcframework',
        );
        expect(
          fileSystem
              .file(p.join(directory, 'Package.swift'))
              .readAsStringSync(),
          contains('import PackageDescription'),
        );
      }
      final firstArchive = generator.archiveXcframework(
        framework: frameworks[0],
        output: p.join(logicalRoot, 'tree-first.zip'),
      );
      final secondArchive = generator.archiveXcframework(
        framework: frameworks[1],
        output: p.join(logicalRoot, 'tree-second.zip'),
      );
      expect(firstArchive.readAsBytesSync(), secondArchive.readAsBytesSync());
      final archivedNames = ZipDecoder()
          .decodeBytes(firstArchive.readAsBytesSync())
          .files
          .map((entry) => entry.name)
          .toList();
      expect(archivedNames, orderedEquals([...archivedNames]..sort()));
      expect(archivedNames.every((name) => !name.contains(r'\')), isTrue);
    },
  );

  test(
    testOn: '!windows',

    'fixture generator uses selected Windows paths and portable archive names',
    () {
      final context = CheckoutTestContext(root, (_) => CheckoutTestProcess());
      addTearDown(context.output.close);
      final paths = p.Context(style: p.Style.windows);
      const logicalRoot = r'Q:\fixtures';
      final physicalRoot = p.join(root.path, 'windows-mapped');
      final fileSystem = MappedGateFixtureFileSystem(
        logicalRoot: logicalRoot,
        physicalRoot: physicalRoot,
        delegate: context.host.fileSystem,
        paths: paths,
      );
      final generator = SwiftPmBinaryFixtureGenerator(
        fileSystem: fileSystem,
        paths: paths,
      );
      final fixture = generator.generate(
        root: logicalRoot,
        archiveUrl: Uri.parse('https://fixture.invalid/BinaryFixture.zip'),
      );
      expect(
        fixture.pluginRoot.path,
        p.join(physicalRoot, 'binary_fixture_plugin'),
      );
      expect(fileSystem.acquisitions, hasLength(8));
      expect(
        fileSystem.acquisitions.every((path) => !path.contains('/')),
        isTrue,
      );
      final framework = generator.generateXcframework(
        root: logicalRoot,
        name: 'GateFixture',
        library: const SwiftPmBinaryFixtureLibrary(
          identifier: 'ios-arm64-simulator',
          variant: 'simulator',
        ),
      );
      final metadata = fileSystem
          .file(
            paths.join(logicalRoot, 'GateFixture.xcframework', 'Info.plist'),
          )
          .readAsStringSync();
      expect(metadata, contains('<string>simulator</string>'));
      expect(metadata, contains('ios-arm64-simulator'));
      final archive = generator.archiveXcframework(
        framework: framework,
        output: paths.join(logicalRoot, 'GateFixture.zip'),
      );
      final names = ZipDecoder()
          .decodeBytes(archive.readAsBytesSync())
          .files
          .map((entry) => entry.name)
          .toList();
      expect(
        names,
        contains(
          'GateFixture.xcframework/ios-arm64-simulator/GateFixture.framework/GateFixture',
        ),
      );
      expect(names.every((name) => !name.contains(r'\')), isTrue);
      expect(names, orderedEquals([...names]..sort()));
    },
  );

  group('bounded gate processes', () {
    test('captures complete output and exit', () async {
      final context = CheckoutTestContext(
        root,
        (_) => CheckoutTestProcess(
          output: utf8.encode('output'),
          error: utf8.encode('error'),
          code: 7,
        ),
      );
      addTearDown(context.output.close);
      final result = await SwiftPmGateExecution(runner: context.runner)
          .runGateProcess(
            'fixture',
            const [],
            timeout: const Duration(seconds: 1),
          );
      expect(result.exitCode, 7);
      expect(result.stdout, 'output');
      expect(result.stderr, 'error');
    });

    for (final behavior in [
      'terminated',
      'live exit',
      'live pipes',
      'kill throws',
      'exit fails',
      'output fails',
      'cancel throws',
      'sync cancel throws',
      'setup throws',
      'drain terminated',
    ]) {
      test('timeout with $behavior preserves completion status', () async {
        final process = ControlledGateTestProcess(behavior);
        if (behavior == 'live pipes' || behavior == 'drain terminated') {
          process.exited.complete(0);
        }
        if (behavior == 'exit fails') {
          scheduleMicrotask(
            () => process.exited.completeError(StateError('exit failed')),
          );
        }
        if (behavior == 'output fails') {
          scheduleMicrotask(
            () => process.output.addError(StateError('pipe failed')),
          );
        }
        final context = CheckoutTestContext(root, (_) => process);
        addTearDown(context.output.close);
        addTearDown(process.dispose);
        final watch = Stopwatch()..start();
        await expectLater(
          SwiftPmGateExecution(runner: context.runner).runGateProcess(
            'fixture',
            const [],
            timeout: const Duration(milliseconds: 10),
          ),
          throwsA(
            (behavior == 'terminated' || behavior == 'drain terminated')
                ? isA<TimeoutException>()
                : isA<SwiftPmGateLiveProcessException>(),
          ),
        );
        expect(process.killed, isTrue);
        expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
      });
    }
  });

  test('gate rejects incoherent generator ports before effects', () {
    final runtime = testWindowsSwiftPmRuntime(
      currentDirectory: root.path,
      environment: {
        'USERPROFILE': root.path,
        'LOCALAPPDATA': root.path,
        'TEMP': root.path,
        'TMP': root.path,
      },
    );
    final executor = RecordingGateTestProcess(runtime.runner.host);
    final mapped = MappedGateFixtureFileSystem(
      logicalRoot: p.join(root.path, 'logical'),
      physicalRoot: p.join(root.path, 'mapped'),
      delegate: runtime.runner.host.fileSystem,
      paths: runtime.runner.host.paths.context,
    );
    for (final generator in [
      SwiftPmBinaryFixtureGenerator(
        fileSystem: mapped,
        paths: runtime.runner.host.paths.context,
      ),
      SwiftPmBinaryFixtureGenerator(
        fileSystem: runtime.runner.host.fileSystem,
        paths: p.Context(style: p.Style.posix),
      ),
    ]) {
      expect(
        () => WindowsSwiftPmGatePlatform(
          execution: executor,
          fixtureGenerator: generator,
          fileSystem: runtime.artifactFileSystem,
          sdkRepository: runtime.sdkRepository,
          toolchain: runtime.toolchain,
          processPolicy: runtime.processPolicy,
          buildPlan: runtime.buildPlan,
          targetPolicy: runtime.targetPolicy,
          log: runtime.runner.log,
        ),
        throwsArgumentError,
      );
    }
    expect(executor.calls, 0);
    expect(mapped.acquisitions, isEmpty);
  });

  group('selected Windows gate', () {
    for (final simulator in [false, true]) {
      for (final mode in SwiftPmGateMode.values) {
        test(
          '${simulator ? 'simulator' : 'device'} ${mode.name} probe',
          () async {
            final runtime = testWindowsSwiftPmRuntime(
              currentDirectory: root.path,
              environment: {
                'USERPROFILE': root.path,
                'LOCALAPPDATA': root.path,
                'TEMP': root.path,
                'TMP': root.path,
              },
              targetPolicy: simulator
                  ? (host) => SimulatorFlutterTarget(SimulatorTarget(host))
                  : null,
            );
            final executor = RecordingGateTestProcess(runtime.runner.host);
            final gate = WindowsSwiftPmGatePlatform(
              execution: executor,
              fixtureGenerator: SwiftPmBinaryFixtureGenerator(
                fileSystem: runtime.runner.host.fileSystem,
                paths: runtime.runner.host.paths.context,
              ),
              fileSystem: runtime.artifactFileSystem,
              sdkRepository: runtime.sdkRepository,
              toolchain: runtime.toolchain,
              processPolicy: SwiftPmProcessPolicy(
                host: runtime.runner.host,
                hostPolicy: runtime.hostPolicy,
                runner: runtime.runner,
                tools: _gateTools(root, runtime.tools),
              ),
              buildPlan: runtime.buildPlan,
              targetPolicy: runtime.targetPolicy,
              log: runtime.runner.log,
            );
            final sdk = createGateTestSdk(root);
            expect(runtime.sdkRepository.isValidBundle(sdk), isTrue);
            final identity = createGateTestToolchain(root);
            expect(
              await gate.probe(
                mode: mode,
                root: root.path,
                toolchainIdentity: identity,
                sdkIdentity: jsonEncode({
                  'path': sdk,
                  'metadata': <String, Object>{},
                }),
              ),
              isTrue,
            );
            final triple =
                runtime.targetPolicy.target.buildPlatform.swiftSdkTriple;
            expect(executor.resolves, isNotEmpty);
            for (final args in executor.resolves) {
              expect(
                args,
                containsAllInOrder(['--swift-sdk', triple, 'resolve']),
              );
              expect(args, isNot(contains('--triple')));
              expect(args, isNot(contains('--sdk')));
            }
            final platform = simulator ? 'iPhoneSimulator' : 'iPhoneOS';
            const version = IosDeploymentTarget.fallbackVersion;
            expect(executor.builds, hasLength(2));
            for (final (args, platforms) in executor.builds) {
              expect(p.basename(platforms), 'Platforms');
              expect(p.isWithin(sdk, platforms), isFalse);
              expect(
                p.isWithin(args[args.indexOf('--package-path') + 1], platforms),
                isTrue,
              );
              final projected = p.join(
                platforms,
                '$platform.platform',
                'Developer',
                'SDKs',
                '$platform.sdk',
              );
              expect(args, isNot(contains('--swift-sdk')));
              expect(
                args,
                containsAllInOrder([
                  '--triple',
                  'arm64-apple-ios$version${simulator ? '-simulator' : ''}',
                  '--sdk',
                  projected,
                ]),
              );
            }
            expect(
              executor.manifests.every(
                (value) => value.contains('import PackageDescription'),
              ),
              isTrue,
            );
            expect(executor.plists, isNotEmpty);
            expect(
              executor.fixtureSliceCounts.every((count) => count == 1),
              isTrue,
            );
            for (final plist in executor.plists) {
              expect(plist.contains('ios-arm64-simulator'), simulator);
              expect(plist.contains('<string>simulator</string>'), simulator);
            }
            expect(
              Directory(p.join(root.path, '.probe-${mode.name}')).existsSync(),
              isFalse,
            );
          },
        );
      }
    }

    for (final diagnosticFailure in [false, true]) {
      test(
        'uncertain process retains probe with diagnostics failure=$diagnosticFailure',
        () async {
          final runtime = testWindowsSwiftPmRuntime(
            currentDirectory: root.path,
            environment: {
              'USERPROFILE': root.path,
              'LOCALAPPDATA': root.path,
              'TEMP': root.path,
              'TMP': root.path,
            },
          );
          final sink = IOSink(CheckoutInputConsumer());
          addTearDown(sink.close);
          final runner = ProcessRunner(
            runtime.runner.host,
            log: Log(output: GateTestLogOutput(fail: diagnosticFailure)),
            stdinStream: const Stream<List<int>>.empty(),
            stdoutSink: sink,
            stderrSink: sink,
          );
          final processPolicy = SwiftPmProcessPolicy(
            host: runtime.runner.host,
            hostPolicy: runtime.hostPolicy,
            runner: runner,
            tools: _gateTools(root, runtime.tools),
          );
          final buildPlan = SwiftPmBuildPlan(
            backend: runtime.backend,
            filesystem: runtime.buildPlan.filesystem,
            hostPolicy: runtime.hostPolicy,
            runner: runner,
            macroServer: runtime.buildPlan.macroServer,
          );
          final executor = RecordingGateTestProcess(
            runtime.runner.host,
            uncertain: true,
          );
          final gate = WindowsSwiftPmGatePlatform(
            execution: executor,
            fixtureGenerator: SwiftPmBinaryFixtureGenerator(
              fileSystem: runtime.runner.host.fileSystem,
              paths: runtime.runner.host.paths.context,
            ),
            fileSystem: runtime.artifactFileSystem,
            sdkRepository: runtime.sdkRepository,
            toolchain: runtime.toolchain,
            processPolicy: processPolicy,
            buildPlan: buildPlan,
            targetPolicy: runtime.targetPolicy,
            log: runner.log,
          );
          final future = gate.probe(
            mode: SwiftPmGateMode.packageLocalArtifact,
            root: root.path,
            toolchainIdentity: createGateTestToolchain(root),
            sdkIdentity: jsonEncode({
              'path': createGateTestSdk(root),
              'metadata': <String, Object>{},
            }),
          );
          if (diagnosticFailure) {
            await expectLater(future, throwsStateError);
          } else {
            expect(await future, isFalse);
          }
          final parent = Directory(
            p.join(root.path, '.probe-packageLocalArtifact'),
          );
          expect(parent.existsSync(), isTrue);
          final retained = parent.listSync().whereType<Directory>().single;
          expect(
            File(
              p.join(retained.path, 'package', 'Package.swift'),
            ).existsSync(),
            isTrue,
          );
          expect(
            Directory(
              p.join(retained.path, 'GateFixture.xcframework'),
            ).existsSync(),
            isTrue,
          );
        },
      );
    }
  });
}

AppleToolShimResolver<WindowsHost> _gateTools(
  Directory root,
  AppleToolShimResolver<WindowsHost> tools,
) {
  final forwarder = File(p.join(root.path, 'xcross.exe'))
    ..writeAsStringSync('fixture');
  return AppleToolShimResolver(
    tools.target,
    tools.runner,
    tools.repository,
    tools.toolchain,
    hostTools: tools.hostTools,
    executable: forwarder.path,
  );
}

@internal
String createGateTestSdk(Directory root) {
  final sdk = p.join(root.path, 'sdk');
  for (final name in ['info.json', 'swift-sdk.json', 'toolset.json']) {
    final file = File(p.join(sdk, name));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{}');
  }
  for (final platform in ['iPhoneOS', 'iPhoneSimulator']) {
    final platformDir = p.join(
      sdk,
      'Developer',
      'Platforms',
      '$platform.platform',
    );
    final sdkDir = p.join(platformDir, 'Developer', 'SDKs', '$platform.sdk');
    File(p.join(sdkDir, 'System', 'Library', 'Frameworks', 'fixture'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('fixture');
    final name = platform.toLowerCase();
    File(p.join(platformDir, 'Info.plist')).writeAsStringSync(
      '<plist version="1.0"><dict><key>Name</key><string>$name</string></dict></plist>',
    );
    File(
      p.join(sdkDir, 'SDKSettings.json'),
    ).writeAsStringSync(jsonEncode({'CanonicalName': name, 'Version': '26.5'}));
  }
  for (final relative in [
    'Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/iphoneos/layouts-arm64.yaml',
    'Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/iphonesimulator/layouts-arm64.yaml',
    'Developer/Runtimes/XcodeDefault.xctoolchain/usr/bin/layouts-arm64.yaml',
  ]) {
    final file = File(p.join(sdk, relative));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('fixture');
  }
  return sdk;
}

@internal
String createGateTestToolchain(Directory root) {
  final identity = <String, Object>{};
  for (final name in [
    'swift-package',
    'swift-build',
    'swiftc',
    'clang',
    'clang++',
    'ld64.lld',
    'librarian',
  ]) {
    final file = File(p.join(root.path, 'tools', name));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('fixture');
    final stat = file.statSync();
    identity[name] = {
      'path': file.resolveSymbolicLinksSync(),
      'size': stat.size,
      'modified': stat.modified.microsecondsSinceEpoch,
      'changed': stat.changed.microsecondsSinceEpoch,
      'digest': sha256.convert(file.readAsBytesSync()).toString(),
      if (name.startsWith('swift')) 'version': 'fixture version',
    };
  }
  return jsonEncode(identity);
}

@internal
final class RecordingGateTestProcess implements SwiftPmGateProcess {
  RecordingGateTestProcess(this.host, {this.uncertain = false});
  @override
  final WindowsHost host;
  final bool uncertain;
  int calls = 0;
  final List<List<String>> resolves = [];
  final List<(List<String>, String)> builds = [];
  final List<String> manifests = [];
  final List<String> plists = [];
  final List<int> fixtureSliceCounts = [];
  @override
  Future<ProcessResult> runGateProcess(
    String executable,
    List<String> arguments, {
    required Duration timeout,
    Map<String, String>? environment,
  }) async {
    calls++;
    if (arguments.contains('--version')) {
      return ProcessResult(42, 0, 'fixture version', '');
    }
    if (executable == 'cmd.exe') {
      await Link(
        arguments[3].replaceAll(r'\', '/'),
      ).create(arguments[4].replaceAll(r'\', '/'));
      return ProcessResult(42, 0, '', '');
    }
    if (p.basename(executable) == 'swift-package') {
      resolves.add(List.unmodifiable(arguments));
    } else {
      final platforms = environment!['XCODE_EXTRA_PLATFORM_FOLDERS']!;
      builds.add((List<String>.unmodifiable(arguments), platforms));
    }
    final package = arguments[arguments.indexOf('--package-path') + 1];
    final probe = p.dirname(package);
    manifests.add(File(p.join(package, 'Package.swift')).readAsStringSync());
    plists.add(
      File(
        p.join(probe, 'GateFixture.xcframework', 'Info.plist'),
      ).readAsStringSync(),
    );
    fixtureSliceCounts.add(
      Directory(
        p.join(probe, 'GateFixture.xcframework'),
      ).listSync().whereType<Directory>().where((slice) {
        expect(
          File(
            p.join(slice.path, 'GateFixture.framework', 'GateFixture'),
          ).existsSync(),
          isTrue,
        );
        return true;
      }).length,
    );
    if (uncertain) {
      throw SwiftPmGateLiveProcessException(
        executable: executable,
        processId: 42,
        cause: TimeoutException('fixture'),
        cleanupError: StateError('still live'),
      );
    }
    if (p.basename(executable) == 'swift-package' &&
        !Directory(p.join(package, 'artifacts')).existsSync()) {
      final scratch = arguments[arguments.indexOf('--scratch-path') + 1];
      final artifact = Directory(
        p.join(scratch, 'artifacts', 'GateFixture.xcframework'),
      );
      if (!artifact.existsSync()) artifact.createSync(recursive: true);
    }
    return ProcessResult(42, 0, '', '');
  }
}

@internal
final class ControlledGateTestProcess implements Process {
  ControlledGateTestProcess(this.behavior)
    : output = StreamController<List<int>>(
        onCancel: () {
          if (behavior == 'cancel throws') {
            throw StateError('output cancel failed');
          }
        },
      ),
      error = StreamController<List<int>>(
        onCancel: () {
          if (behavior == 'cancel throws') {
            throw StateError('error cancel failed');
          }
        },
      );
  final String behavior;
  final Completer<int> exited = Completer<int>();
  final StreamController<List<int>> output;
  final StreamController<List<int>> error;
  bool killed = false;
  @override
  final IOSink stdin = IOSink(CheckoutInputConsumer());
  @override
  Stream<List<int>> get stdout {
    if (behavior == 'setup throws') throw StateError('output setup failed');
    if (behavior == 'sync cancel throws') {
      return GateThrowingCancelStream(output.stream);
    }
    return output.stream;
  }

  @override
  Stream<List<int>> get stderr => error.stream;
  @override
  Future<int> get exitCode => exited.future;
  @override
  int get pid => 42;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (behavior == 'kill throws') throw StateError('kill failed');
    if (behavior == 'terminated' || behavior == 'drain terminated') {
      if (!exited.isCompleted) exited.complete(-1);
      unawaited(output.close());
      unawaited(error.close());
    }
    return true;
  }

  Future<void> dispose() async {
    if (behavior == 'setup throws') {
      unawaited(output.stream.drain<void>());
      unawaited(error.stream.drain<void>());
    }
    if (!exited.isCompleted) exited.complete(-1);
    await output.close();
    await error.close();
    await stdin.close();
  }
}

@internal
final class GateTestLogOutput implements LogOutput {
  GateTestLogOutput({required this.fail});
  final bool fail;
  @override
  bool get supportsAnsi => false;
  @override
  int get terminalColumns => 80;
  @override
  void stdout(String message) {}
  @override
  void stderr(String message) {
    if (fail) throw StateError('diagnostic failed');
  }

  @override
  void write(String message) {}
}

@internal
final class GateThrowingCancelStream extends Stream<List<int>> {
  GateThrowingCancelStream(this.source);
  final Stream<List<int>> source;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => GateThrowingCancelSubscription(
    source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
  );
}

@internal
final class GateThrowingCancelSubscription
    implements StreamSubscription<List<int>> {
  GateThrowingCancelSubscription(this.source);
  final StreamSubscription<List<int>> source;
  @override
  Future<void> cancel() {
    unawaited(source.cancel());
    throw StateError('synchronous cancellation failed');
  }

  @override
  void onData(void Function(List<int>)? handleData) =>
      source.onData(handleData);
  @override
  void onError(Function? handleError) => source.onError(handleError);
  @override
  void onDone(void Function()? handleDone) => source.onDone(handleDone);
  @override
  void pause([Future<void>? resumeSignal]) => source.pause(resumeSignal);
  @override
  void resume() => source.resume();
  @override
  bool get isPaused => source.isPaused;
  @override
  Future<E> asFuture<E>([E? futureValue]) => source.asFuture<E>(futureValue);
}

@internal
final class MappedGateFixtureFileSystem implements HostFileSystemInterface {
  MappedGateFixtureFileSystem({
    required this.logicalRoot,
    required this.physicalRoot,
    required this.delegate,
    required this.paths,
  });
  final String logicalRoot;
  final String physicalRoot;
  final HostFileSystemInterface delegate;
  final p.Context paths;
  final List<String> acquisitions = [];
  String map(String path) {
    if (path != logicalRoot && !paths.isWithin(logicalRoot, path)) {
      throw StateError('Unexpected or reacquired physical fixture path: $path');
    }
    return p.joinAll([
      physicalRoot,
      ...paths.split(paths.relative(path, from: logicalRoot)),
    ]);
  }

  @override
  File file(String path) {
    acquisitions.add(path);
    return delegate.file(map(path));
  }

  @override
  Directory directory(String path) {
    acquisitions.add(path);
    return delegate.directory(map(path));
  }

  @override
  Link link(String path) {
    acquisitions.add(path);
    return delegate.link(map(path));
  }

  @override
  void makeExecutable(String path) => delegate.makeExecutable(map(path));
  @override
  void setPermissions(String path, int mode) =>
      delegate.setPermissions(map(path), mode);
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      delegate.createArchiveLink(map(destination), map(target));
}
