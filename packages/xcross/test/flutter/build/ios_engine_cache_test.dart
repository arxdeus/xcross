// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/shared/posix_paths.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/host/linux/flutter/native_host_tools.dart';
import 'package:xcross/src/host/macos/flutter/native_host_tools.dart';
import 'package:xcross/src/host/shared/flutter/engine_archive_writer.dart';
import 'package:xcross/src/host/shared/flutter/native_host_tools.dart';
import 'package:xcross/src/host/windows/flutter/native_host_tools.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/target/iphone/flutter/iphone_flutter_target.dart';
import 'package:xcross/src/target/shared/flutter/flutter_target_build_policy.dart';
import 'package:xcross/src/target/simulator/flutter/simulator_flutter_target.dart';

void main() {
  final sinks = <IOSink>[];
  final controllers = <StreamController<List<int>>>[];
  final subscriptions = <StreamSubscription<List<int>>>[];
  IOSink sink() {
    final controller = StreamController<List<int>>();
    controllers.add(controller);
    subscriptions.add(controller.stream.listen((_) {}));
    final output = IOSink(controller.sink);
    sinks.add(output);
    return output;
  }

  tearDownAll(() async {
    for (final output in sinks) {
      await output.close();
    }
    for (final controller in controllers) {
      await controller.close();
    }
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  });
  test(
    testOn: '!windows',

    'POSIX engine extraction retains executable mode and relative links',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'engine-archive-posix-',
      );
      addTearDown(() => tmp.delete(recursive: true));
      final host = LinuxHost(architecture: 'arm64');
      final archive = Archive()
        ..add(
          ArchiveFile.bytes('tools/compiler', utf8.encode('clang'))
            ..mode = 0xa1ff
            ..symbolicLink = 'clang',
        )
        ..add(ArchiveFile.bytes('tools/clang', [1, 2, 3])..mode = 0x1ed)
        ..add(ArchiveFile.bytes('../escape', [4]))
        ..add(
          ArchiveFile.bytes('tools/escape', utf8.encode('../../escape'))
            ..mode = 0xa1ff
            ..symbolicLink = '../../escape',
        );
      final zip = File(p.join(tmp.path, 'engine.zip'))
        ..writeAsBytesSync(_unixZip(archive));
      final output = p.join(tmp.path, 'engine');
      await FlutterEngineArchiveWriter(host).extractZip(zip.path, output);
      expect(File(p.join(output, 'tools', 'clang')).readAsBytesSync(), [
        1,
        2,
        3,
      ]);
      expect(
        File(p.join(output, 'tools', 'clang')).statSync().mode & 0x1ff,
        0x1ed,
      );
      expect(Link(p.join(output, 'tools', 'compiler')).targetSync(), 'clang');
      expect(File(p.join(tmp.path, 'escape')).existsSync(), isFalse);
      expect(Link(p.join(output, 'tools', 'escape')).existsSync(), isFalse);
      await zip.delete();
    },
  );
  test(
    testOn: '!windows',

    'Windows engine extraction materializes links after file entries',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'engine-archive-windows-',
      );
      addTearDown(() => tmp.delete(recursive: true));
      final host = WindowsHost(architecture: 'x64', paths: PosixPaths());
      final archive = Archive()
        ..add(ArchiveFile.symlink('tools/alias', 'compiler'))
        ..add(ArchiveFile.symlink('tools/compiler', 'clang.exe'))
        ..add(ArchiveFile.bytes('tools/clang.exe', [1, 2, 3]));
      final output = p.join(tmp.path, 'engine');
      await FlutterEngineArchiveWriter(host).extract(archive, output);
      expect(File(p.join(output, 'tools', 'compiler')).readAsBytesSync(), [
        1,
        2,
        3,
      ]);
      expect(File(p.join(output, 'tools', 'alias')).readAsBytesSync(), [
        1,
        2,
        3,
      ]);
      expect(
        FileSystemEntity.typeSync(
          p.join(output, 'tools', 'alias'),
          followLinks: false,
        ),
        FileSystemEntityType.file,
      );
    },
  );

  late Directory temp;
  late String flutterRoot;
  late String cacheRoot;
  final host = LinuxHost(
    architecture: 'arm64',
    paths: PosixPaths(context: p.context),
  );
  final hostTools = LinuxNativeHostTools(
    host,
    ProcessRunner(
      host,
      log: _log(),
      stdinStream: const Stream<List<int>>.empty(),
      stdoutSink: sink(),
      stderrSink: sink(),
    ),
  );
  final policy = IPhoneFlutterTarget(IPhoneTarget(host));
  IosEngineCache<LinuxHost> cache({
    bool sdkOnly = false,
    FlutterBuildMode mode = FlutterBuildMode.debug,
  }) => IosEngineCache(
    sdkOnly: sdkOnly,
    targetPolicy: policy,
    hostTools: hostTools,
    flutterRoot: flutterRoot,
    cacheRoot: cacheRoot,
    log: _log(),
    downloader: _downloader(),
    mode: mode,
  );
  setUp(() async {
    IosEngineCache.resetWarningsForTesting();
    temp = await Directory.systemTemp.createTemp('engine-cache-unit-');
    flutterRoot = p.join(temp.path, 'flutter');
    cacheRoot = p.join(temp.path, 'cache');
    final stamp = File(
      p.join(flutterRoot, 'bin', 'internal', 'engine.version'),
    );
    await stamp.create(recursive: true);
    await stamp.writeAsString('engine-hash');
  });
  tearDown(() => temp.delete(recursive: true));
  test(
    testOn: '!windows',

    'Windows engine framework links resolve deferred ancestor aliases',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'engine-framework-links-',
      );
      addTearDown(() => tmp.delete(recursive: true));
      final host = WindowsHost(architecture: 'x64', paths: PosixPaths());
      final archive = Archive()
        ..add(
          ArchiveFile.symlink(
            'Flutter.framework/Flutter',
            'Versions/Current/Flutter',
          ),
        )
        ..add(
          ArchiveFile.symlink(
            'Flutter.framework/Headers',
            'Versions/Current/Headers',
          ),
        )
        ..add(ArchiveFile.symlink('Flutter.framework/Versions/Current', 'A'))
        ..add(ArchiveFile.bytes('Flutter.framework/Versions/A/Flutter', [1, 2]))
        ..add(
          ArchiveFile.bytes('Flutter.framework/Versions/A/Headers/Flutter.h', [
            3,
          ]),
        );
      final output = p.join(tmp.path, 'engine');
      await FlutterEngineArchiveWriter(host).extract(archive, output);
      expect(
        File(p.join(output, 'Flutter.framework', 'Flutter')).readAsBytesSync(),
        [1, 2],
      );
      expect(
        File(
          p.join(output, 'Flutter.framework', 'Headers', 'Flutter.h'),
        ).readAsBytesSync(),
        [3],
      );
    },
  );
  test(
    testOn: '!windows',
    'selects simulator slices without falling back to device engine',
    () {
      final framework = p.join(temp.path, 'Flutter.xcframework');
      Directory(
        p.join(framework, 'ios-arm64', 'Flutter.framework'),
      ).createSync(recursive: true);
      final simulator = IosEngineCache(
        targetPolicy: SimulatorFlutterTarget(SimulatorTarget(host)),
        hostTools: hostTools,
        flutterRoot: flutterRoot,
        log: _log(),
        downloader: _downloader(),
      );
      expect(cache().flutterSlice(framework), p.join(framework, 'ios-arm64'));
      expect(
        () => simulator.flutterSlice(framework),
        throwsA(isA<XcrossBuildError>()),
      );
      for (final identifier in [
        'ios-arm64-simulator',
        'ios-arm64_x86_64-simulator',
      ]) {
        Directory(
          p.join(framework, identifier, 'Flutter.framework'),
        ).createSync(recursive: true);
        expect(
          simulator.flutterSlice(framework),
          p.join(framework, identifier),
        );
      }
    },
  );
  final macArm = MacOSHost(architecture: 'arm64');
  final macX64 = MacOSHost(architecture: 'x64');
  final linuxX64 = LinuxHost(architecture: 'x64');
  final windows = WindowsHost(architecture: 'x64', paths: PosixPaths());
  final windowsArm = WindowsHost(
    architecture: 'arm64',
    paths: PosixPaths(context: p.context),
  );
  final windowsArmTools = WindowsNativeHostTools(
    windowsArm,
    ProcessRunner(
      windowsArm,
      log: _log(),
      stdinStream: const Stream<List<int>>.empty(),
      stdoutSink: sink(),
      stderrSink: sink(),
    ),
  );
  for (final (tools, targetPolicy, artifact, canonical)
      in <(NativeHostTools, FlutterTargetBuildPolicy, String, String)>[
        (hostTools, policy, 'linux-arm64', 'linux-arm64'),
        (
          LinuxNativeHostTools(
            linuxX64,
            ProcessRunner(
              linuxX64,
              log: _log(),
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: sink(),
              stderrSink: sink(),
            ),
          ),
          IPhoneFlutterTarget(IPhoneTarget(linuxX64)),
          'linux-x64',
          'linux-x64',
        ),
        (
          MacOSNativeHostTools(
            macArm,
            ProcessRunner(
              macArm,
              log: _log(),
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: sink(),
              stderrSink: sink(),
            ),
          ),
          IPhoneFlutterTarget(IPhoneTarget(macArm)),
          'darwin-arm64',
          'darwin-x64',
        ),
        (
          MacOSNativeHostTools(
            macX64,
            ProcessRunner(
              macX64,
              log: _log(),
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: sink(),
              stderrSink: sink(),
            ),
          ),
          IPhoneFlutterTarget(IPhoneTarget(macX64)),
          'darwin-x64',
          'darwin-x64',
        ),
        (
          WindowsNativeHostTools(
            windows,
            ProcessRunner(
              windows,
              log: _log(),
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: sink(),
              stderrSink: sink(),
            ),
          ),
          IPhoneFlutterTarget(IPhoneTarget(windows)),
          'windows-x64',
          'windows-x64',
        ),
        (
          windowsArmTools,
          IPhoneFlutterTarget(IPhoneTarget(windowsArm)),
          'windows-arm64',
          'windows-arm64',
        ),
      ]) {
    test(
      testOn: '!windows',

      '$artifact preserves separate download and canonical SDK cache names',
      () {
        final engine = IosEngineCache(
          targetPolicy: targetPolicy,
          hostTools: tools,
          flutterRoot: flutterRoot,
          cacheRoot: cacheRoot,
          log: _log(),
          downloader: _downloader(),
        );
        expect(engine.hostArtifactPlatform, artifact);
        expect(engine.hostEngineCacheDirectory, canonical);
        expect(
          engine.hostArtifactsUrl,
          'https://storage.googleapis.com/flutter_infra_release/flutter/engine-hash/$artifact/artifacts.zip',
        );
        expect(p.basename(p.dirname(engine.vmSnapshotData)), artifact);
        final sdkHost = p.join(
          flutterRoot,
          'bin',
          'cache',
          'artifacts',
          'engine',
          canonical,
        );
        _writeHostArtifacts(sdkHost, tools.host.paths.executableName);
        expect(
          engine.vmSnapshotData,
          p.join(sdkHost, 'vm_isolate_snapshot.bin'),
        );
        expect(
          engine.isolateSnapshotData,
          p.join(sdkHost, 'isolate_snapshot.bin'),
        );
        expect(
          engine.impellerc,
          p.join(sdkHost, tools.host.paths.executableName('impellerc')),
        );
        expect(engine.shaderLib, p.join(sdkHost, 'shader_lib'));
        expect(
          p.dirname(engine.fontSubset),
          p.join(
            cacheRoot,
            'engine-hash',
            'artifacts',
            'engine',
            'font-subset',
            artifact,
          ),
        );
      },
    );
  }
  test(
    testOn: '!windows',
    'recorded icon usage requires font-subset but not const_finder',
    () async {
      final engine = cache(mode: FlutterBuildMode.release);
      final sdkHost = p.join(
        flutterRoot,
        'bin',
        'cache',
        'artifacts',
        'engine',
        engine.hostEngineCacheDirectory,
      );

      final source =
          File(
              p.join(
                flutterRoot,
                'packages',
                'flutter_tools',
                'lib',
                'src',
                'build_system',
                'targets',
                'icon_tree_shaker.dart',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync("import 'package:record_use/record_use.dart';");

      File(p.join(flutterRoot, 'bin', 'cache', 'font-subset.stamp'))
        ..createSync(recursive: true)
        ..writeAsStringSync('engine-hash');

      final fontSubset = File(p.join(sdkHost, 'font-subset'))
        ..createSync(recursive: true);

      expect(engine.usesRecordedIconData, isTrue);
      expect(engine.fontSubset, fontSubset.path);

      // Must not attempt a download when const_finder is absent.
      await engine.ensureFontSubsetAvailable();

      // A stale const_finder left behind by an SDK upgrade must not affect
      // capability detection.
      final constFinder = File(p.join(sdkHost, 'const_finder.dart.snapshot'))
        ..createSync();

      expect(engine.usesRecordedIconData, isTrue);
      await engine.ensureFontSubsetAvailable();

      // Older SDKs still require both artifacts.
      source.writeAsStringSync('// Legacy ConstFinder implementation.');
      expect(engine.usesRecordedIconData, isFalse);
      expect(engine.fontSubset, fontSubset.path);

      constFinder.deleteSync();
      expect(engine.fontSubset, isNot(fontSubset.path));
    },
  );

  test(
    testOn: '!windows',
    'recorded icon usage does not reuse stale font-subset artifacts',
    () {
      final engine = cache(mode: FlutterBuildMode.release);

      File(
          p.join(
            flutterRoot,
            'packages',
            'flutter_tools',
            'lib',
            'src',
            'build_system',
            'targets',
            'icon_tree_shaker.dart',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync("import 'package:record_use/record_use.dart';");

      File(p.join(flutterRoot, 'bin', 'cache', 'font-subset.stamp'))
        ..createSync(recursive: true)
        ..writeAsStringSync('old-engine-hash');

      final sdkFontSubset = File(
        p.join(
          flutterRoot,
          'bin',
          'cache',
          'artifacts',
          'engine',
          engine.hostEngineCacheDirectory,
          'font-subset',
        ),
      )..createSync(recursive: true);

      expect(engine.usesRecordedIconData, isTrue);
      expect(engine.fontSubset, isNot(sdkFontSubset.path));
    },
  );
  test('rejects unsupported host architectures early', () {
    final unsupported = WindowsHost(architecture: 'ia32');
    expect(
      () => IosEngineCache(
        targetPolicy: IPhoneFlutterTarget(IPhoneTarget(unsupported)),
        hostTools: WindowsNativeHostTools(
          unsupported,
          ProcessRunner(
            unsupported,
            log: _log(),
            stdinStream: const Stream<List<int>>.empty(),
            stdoutSink: sink(),
            stderrSink: sink(),
          ),
        ),
        flutterRoot: flutterRoot,
        log: _log(),
        downloader: _downloader(),
      ),
      throwsA(isA<XcrossBuildError>()),
    );
    final arm = LinuxHost(architecture: 'arm');
    expect(
      () => IosEngineCache(
        targetPolicy: IPhoneFlutterTarget(IPhoneTarget(arm)),
        hostTools: LinuxNativeHostTools(
          arm,
          ProcessRunner(
            arm,
            log: _log(),
            stdinStream: const Stream<List<int>>.empty(),
            stdoutSink: sink(),
            stderrSink: sink(),
          ),
        ),
        flutterRoot: flutterRoot,
        log: _log(),
        downloader: _downloader(),
      ),
      throwsA(isA<XcrossBuildError>()),
    );
  });
  test(testOn: '!windows', 'does not reuse Linux x64 artifacts for ARM64', () {
    final wrong = p.join(
      flutterRoot,
      'bin',
      'cache',
      'artifacts',
      'engine',
      'linux-x64',
    );
    Directory(wrong).createSync(recursive: true);
    for (final name in ['vm_isolate_snapshot.bin', 'isolate_snapshot.bin']) {
      File(p.join(wrong, name)).writeAsStringSync('x64');
    }
    expect(cache().vmSnapshotData, startsWith(cacheRoot));
    expect(p.basename(p.dirname(cache().vmSnapshotData)), 'linux-arm64');
  });
  group('SDK engine revision (#93)', () {
    late String sdk;
    String userEngine(String leaf) =>
        p.join(cacheRoot, 'engine-hash', 'artifacts', 'engine', leaf);
    void writeStamp(String name, String revision) {
      File(p.join(flutterRoot, 'bin', 'cache', '$name.stamp'))
        ..createSync(recursive: true)
        ..writeAsStringSync('$revision\n');
    }

    void writeSdkCommon() {
      Directory(
        p.join(sdk, 'common', 'flutter_patched_sdk'),
      ).createSync(recursive: true);
      _writeHostArtifacts(p.join(sdk, 'linux-arm64'), (name) => name);
    }

    setUp(() {
      sdk = p.join(flutterRoot, 'bin', 'cache', 'artifacts', 'engine');
    });

    group('SDK-only artifacts', () {
      final needsPrecache = throwsA(
        isA<XcrossBuildError>().having(
          (error) => error.toString(),
          'message',
          contains('Refresh the SDK artifacts'),
        ),
      );

      setUp(() {
        for (final stamp in ['ios-sdk', 'flutter_sdk', 'font-subset']) {
          writeStamp(stamp, 'engine-hash');
        }
        _writeEngineFramework(
          p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
          engineRevision: 'upstream-hash',
        );
        for (final name in [
          'vm_isolate_snapshot.bin',
          'isolate_snapshot.bin',
          'font-subset',
          'const_finder.dart.snapshot',
        ]) {
          File(p.join(sdk, 'linux-arm64', name)).createSync(recursive: true);
        }
        File(
          p.join(sdk, 'common', 'flutter_patched_sdk', 'platform_strong.dill'),
        ).createSync(recursive: true);
      });

      test(
        'trusts SDK stamps over plist without requiring Impeller or touching shared cache',
        () async {
          Directory(userEngine('ios')).createSync(recursive: true);
          final engine = cache(sdkOnly: true);
          await engine.ensureArtifactsAvailable();
          await engine.ensureFontSubsetAvailable();
          expect(engine.engineDirectory, p.join(sdk, 'ios'));
          expect(
            engine.vmSnapshotData,
            p.join(sdk, 'linux-arm64', 'vm_isolate_snapshot.bin'),
          );
          expect(engine.fontSubset, p.join(sdk, 'linux-arm64', 'font-subset'));
          expect(
            File(
              p.join(cacheRoot, 'engine-hash', IosEngineCache.lastUsedStamp),
            ).existsSync(),
            isFalse,
          );
        },
      );

      IosEngineCache<WindowsHost> windowsCache({required bool sdkOnly}) =>
          IosEngineCache(
            sdkOnly: sdkOnly,
            targetPolicy: IPhoneFlutterTarget(IPhoneTarget(windowsArm)),
            hostTools: windowsArmTools,
            flutterRoot: flutterRoot,
            cacheRoot: cacheRoot,
            log: _log(),
            downloader: _downloader(),
          );

      const x64Machine = 0x8664;
      const arm64Machine = 0xaa64;
      String writeWindowsSdkWithX64Artifacts(int dartMachine) {
        const peOffset = 0x80;
        final pe = ByteData(peOffset + 6)
          ..setUint16(0, 0x5a4d, Endian.little) // MZ
          ..setUint32(0x3c, peOffset, Endian.little) // e_lfanew
          ..setUint32(peOffset, 0x4550, Endian.little) // PE\0\0
          ..setUint16(peOffset + 4, dartMachine, Endian.little);
        File(windowsCache(sdkOnly: true).dart)
          ..createSync(recursive: true)
          ..writeAsBytesSync(pe.buffer.asUint8List());

        final x64 = p.join(sdk, 'windows-x64');
        _writeHostArtifacts(x64, windowsArm.paths.executableName);
        File(p.join(x64, 'font-subset')).createSync();
        File(p.join(x64, 'const_finder.dart.snapshot')).createSync();
        return x64;
      }

      test('Windows ARM64 uses the x64 Dart SDK host artifacts', () async {
        final x64 = writeWindowsSdkWithX64Artifacts(x64Machine);
        final engine = windowsCache(sdkOnly: true);
        expect(engine.vmSnapshotData, p.join(x64, 'vm_isolate_snapshot.bin'));
        expect(engine.isolateSnapshotData, p.join(x64, 'isolate_snapshot.bin'));
        expect(engine.impellerc, p.join(x64, 'impellerc'));
        expect(engine.shaderLib, p.join(x64, 'shader_lib'));
        expect(engine.fontSubset, p.join(x64, 'font-subset'));
        expect(engine.constFinder, p.join(x64, 'const_finder.dart.snapshot'));
        await engine.ensureArtifactsAvailable();
        await engine.ensureFontSubsetAvailable();
      });

      test('stock Flutter keeps Windows ARM64 artifacts with x64 Dart', () {
        writeWindowsSdkWithX64Artifacts(x64Machine);
        final stock = windowsCache(sdkOnly: false);
        expect(stock.hostArtifactPlatform, 'windows-arm64');
        expect(stock.hostEngineCacheDirectory, 'windows-arm64');
        expect(p.dirname(stock.vmSnapshotData), userEngine('windows-arm64'));
        expect(p.basename(p.dirname(stock.fontSubset)), 'windows-arm64');
      });

      test('native Windows ARM64 Dart rejects stale x64 snapshots', () async {
        writeWindowsSdkWithX64Artifacts(arm64Machine);
        final engine = windowsCache(sdkOnly: true);
        final arm64 = p.join(sdk, 'windows-arm64');
        expect(engine.vmSnapshotData, p.join(arm64, 'vm_isolate_snapshot.bin'));
        expect(
          engine.isolateSnapshotData,
          p.join(arm64, 'isolate_snapshot.bin'),
        );
        expect(engine.checkSdkArtifacts, needsPrecache);
        await expectLater(engine.ensureFontSubsetAvailable(), needsPrecache);

        _writeHostArtifacts(arm64, windowsArm.paths.executableName);
        await engine.ensureArtifactsAvailable();
      });

      test('missing or malformed Windows SDK Dart falls back to the host', () {
        final dart = File(windowsCache(sdkOnly: true).dart);
        String platform() =>
            windowsArmTools.engineCacheDirectory(sdkDart: dart.path);
        expect(platform(), 'windows-arm64');
        writeWindowsSdkWithX64Artifacts(0); // Unknown COFF machine.
        expect(platform(), 'windows-arm64');
        dart.writeAsBytesSync([0x4d, 0x5a]); // Truncated MZ header.
        expect(platform(), 'windows-arm64');
      });

      test('requires the selected simulator slice', () async {
        final simulator = IosEngineCache(
          sdkOnly: true,
          targetPolicy: SimulatorFlutterTarget(SimulatorTarget(host)),
          hostTools: hostTools,
          flutterRoot: flutterRoot,
          cacheRoot: cacheRoot,
          log: _log(),
          downloader: _downloader(),
        );
        await expectLater(simulator.ensureArtifactsAvailable(), needsPrecache);
        _writeEngineFramework(
          p.join(
            sdk,
            'ios',
            'Flutter.xcframework',
            'ios-arm64_x86_64-simulator',
          ),
          folded: false,
        );
        await simulator.ensureArtifactsAvailable();
      });

      test(
        'never substitutes shared artifacts for stale or incomplete SDK sets',
        () async {
          _writeHostArtifacts(userEngine('linux-arm64'), (name) => name);
          final engine = cache(sdkOnly: true);
          for (final stamp in ['ios-sdk', 'flutter_sdk']) {
            writeStamp(stamp, 'stale');
            await expectLater(engine.ensureArtifactsAvailable(), needsPrecache);
            writeStamp(stamp, 'engine-hash');
          }
          File(engine.isolateSnapshotData).deleteSync();
          await expectLater(engine.ensureArtifactsAvailable(), needsPrecache);
          File(engine.fontSubset).deleteSync();
          await expectLater(engine.ensureFontSubsetAvailable(), needsPrecache);
        },
      );
    });

    test(
      testOn: '!windows',
      'reuses SDK iOS engine built for the current engine',
      () {
        _writeEngineFramework(
          p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
          engineRevision: 'engine-hash',
        );
        writeStamp('ios-sdk', 'older-hash');
        final engine = cache();
        expect(engine.sdkIosEngineRevision, 'engine-hash');
        expect(
          engine.flutterXcframework,
          p.join(sdk, 'ios', 'Flutter.xcframework'),
        );
      },
    );

    test(
      testOn: '!windows',
      'skips SDK iOS engine whose framework names an older engine',
      () {
        _writeEngineFramework(
          p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
          engineRevision: 'older-hash',
        );
        writeStamp('ios-sdk', 'engine-hash');
        final engine = cache();
        expect(engine.sdkIosEngineRevision, 'older-hash');
        expect(
          engine.flutterXcframework,
          p.join(userEngine('ios'), 'Flutter.xcframework'),
        );
      },
    );

    test(
      testOn: '!windows',

      'ignores ios-sdk.stamp where Flutter does not manage iOS artifacts',
      () {
        _writeEngineFramework(
          p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
        );
        writeStamp('ios-sdk', 'engine-hash');
        final engine = cache();
        expect(engine.sdkIosEngineRevision, isNull);
        expect(
          engine.flutterXcframework,
          p.join(userEngine('ios'), 'Flutter.xcframework'),
        );
      },
    );

    test(
      testOn: '!windows',
      'falls back to ios-sdk.stamp where Flutter manages iOS artifacts',
      () {
        _writeEngineFramework(
          p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
        );
        IosEngineCache<MacOSHost> mac() => IosEngineCache(
          targetPolicy: IPhoneFlutterTarget(IPhoneTarget(macArm)),
          hostTools: MacOSNativeHostTools(
            macArm,
            ProcessRunner(
              macArm,
              log: _log(),
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: sink(),
              stderrSink: sink(),
            ),
          ),
          flutterRoot: flutterRoot,
          cacheRoot: cacheRoot,
          log: _log(),
          downloader: _downloader(),
        );
        expect(mac().hostTools.flutterManagesIosEngineArtifacts, isTrue);
        // SDKs predating the stamp keep working as before.
        expect(
          mac().flutterXcframework,
          p.join(sdk, 'ios', 'Flutter.xcframework'),
        );
        writeStamp('ios-sdk', 'older-hash');
        expect(
          mac().flutterXcframework,
          p.join(userEngine('ios'), 'Flutter.xcframework'),
        );
        writeStamp('ios-sdk', 'engine-hash');
        expect(
          mac().flutterXcframework,
          p.join(sdk, 'ios', 'Flutter.xcframework'),
        );
      },
    );

    test(
      testOn: '!windows',
      'warns once per process even across cache instances',
      () async {
        writeSdkCommon();
        writeStamp('flutter_sdk', 'older-hash');
        Directory(
          userEngine('common/flutter_patched_sdk'),
        ).createSync(recursive: true);
        _writeHostArtifacts(userEngine('linux-arm64'), (name) => name);
        _writeEngineFramework(
          p.join(userEngine('ios'), 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
        );
        final output = RecordingTestLogOutput();
        for (var i = 0; i < 3; i++) {
          await IosEngineCache(
            targetPolicy: policy,
            hostTools: hostTools,
            flutterRoot: flutterRoot,
            cacheRoot: cacheRoot,
            log: Log(output: output),
            downloader: _downloader(),
          ).ensureArtifactsAvailable();
        }
        expect(output.stderrLines, hasLength(1));
      },
    );

    test(testOn: '!windows', 'reads binary framework plists', () {
      final slice = p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64');
      _writeEngineFramework(slice, folded: false);
      File(p.join(slice, 'Flutter.framework', 'Info.plist')).writeAsBytesSync(
        Uint8List.sublistView(
          PropertyListSerialization.dataWithPropertyList({
            'FlutterEngine': 'older-hash',
          }),
        ),
      );
      expect(cache().sdkIosEngineRevision, 'older-hash');
    });

    test(
      testOn: '!windows',
      'skips SDK host snapshots and patched SDK from an older engine',
      () {
        writeSdkCommon();
        writeStamp('flutter_sdk', 'older-hash');
        final engine = cache();
        expect(engine.patchedSdkRoot, userEngine('common/flutter_patched_sdk'));
        expect(p.dirname(engine.vmSnapshotData), userEngine('linux-arm64'));
        writeStamp('flutter_sdk', 'engine-hash');
        expect(
          cache().patchedSdkRoot,
          p.join(sdk, 'common', 'flutter_patched_sdk'),
        );
        expect(p.dirname(cache().vmSnapshotData), p.join(sdk, 'linux-arm64'));
      },
    );

    test(
      testOn: '!windows',
      'warns about every stale SDK artifact set before building',
      () async {
        _writeEngineFramework(
          p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
          engineRevision: 'older-hash',
        );
        writeSdkCommon();
        writeStamp('flutter_sdk', 'older-hash');
        writeStamp('engine-dart-sdk', 'older-hash');
        _writeEngineFramework(
          p.join(userEngine('ios'), 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
          engineRevision: 'engine-hash',
        );
        Directory(
          userEngine('common/flutter_patched_sdk'),
        ).createSync(recursive: true);
        _writeHostArtifacts(userEngine('linux-arm64'), (name) => name);
        final output = RecordingTestLogOutput();
        final engine = IosEngineCache(
          targetPolicy: policy,
          hostTools: hostTools,
          flutterRoot: flutterRoot,
          cacheRoot: cacheRoot,
          log: Log(output: output),
          downloader: _downloader(),
        );
        await engine.ensureArtifactsAvailable();
        final warnings = output.stderrLines.join('\n');
        expect(
          warnings,
          contains('iOS engine artifacts are from engine older'),
        );
        expect(
          warnings,
          contains('host engine artifacts are from engine older'),
        );
        expect(warnings, contains('Dart SDK is from engine older-hash'));
        expect(warnings, contains('Invalid SDK hash'));
      },
    );

    test(
      testOn: '!windows',
      'stays quiet when SDK artifacts match the engine',
      () async {
        _writeEngineFramework(
          p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
          folded: false,
          engineRevision: 'engine-hash',
        );
        writeSdkCommon();
        for (final name in ['ios-sdk', 'flutter_sdk', 'engine-dart-sdk']) {
          writeStamp(name, 'engine-hash');
        }
        final output = RecordingTestLogOutput();
        await IosEngineCache(
          targetPolicy: policy,
          hostTools: hostTools,
          flutterRoot: flutterRoot,
          cacheRoot: cacheRoot,
          log: Log(output: output),
          downloader: _downloader(),
        ).ensureArtifactsAvailable();
        expect(output.stderrLines, isEmpty);
      },
    );
  });
  test(
    testOn: '!windows',
    'prefers SDK artifacts, otherwise uses explicit user cache',
    () {
      final engine = cache();
      expect(
        engine.flutterXcframework,
        p.join(
          cacheRoot,
          'engine-hash',
          'artifacts',
          'engine',
          'ios',
          'Flutter.xcframework',
        ),
      );
      final sdk = p.join(flutterRoot, 'bin', 'cache', 'artifacts', 'engine');
      _writeEngineFramework(
        p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
        folded: false,
        engineRevision: 'engine-hash',
      );
      Directory(
        p.join(sdk, 'common', 'flutter_patched_sdk'),
      ).createSync(recursive: true);
      expect(
        engine.flutterXcframework,
        p.join(sdk, 'ios', 'Flutter.xcframework'),
      );
      expect(
        engine.patchedSdkRoot,
        p.join(sdk, 'common', 'flutter_patched_sdk'),
      );
    },
  );
  test(
    'stock Flutter ignores a matching SDK engine with case-folded names',
    () {
      final sdk = p.join(flutterRoot, 'bin', 'cache', 'artifacts', 'engine');
      _writeEngineFramework(
        p.join(sdk, 'ios', 'Flutter.xcframework', 'ios-arm64'),
        folded: true,
        engineRevision: 'engine-hash',
      );
      expect(
        cache().flutterXcframework,
        p.join(
          cacheRoot,
          'engine-hash',
          'artifacts',
          'engine',
          'ios',
          'Flutter.xcframework',
        ),
      );
    },
  );
  test(
    testOn: '!windows',
    'profile and release use the device AOT engine and platform kernel',
    () {
      String user(String leaf) =>
          p.join(cacheRoot, 'engine-hash', 'artifacts', 'engine', leaf);
      final release = cache(mode: FlutterBuildMode.release);
      expect(release.engineArtifact, 'ios-release');
      expect(
        release.flutterXcframework,
        p.join(user('ios-release'), 'Flutter.xcframework'),
      );
      expect(
        release.patchedSdkRoot,
        p.join(user('common'), 'flutter_patched_sdk_product'),
      );
      final profile = cache(mode: FlutterBuildMode.profile);
      expect(profile.engineArtifact, 'ios-profile');
      expect(
        profile.flutterXcframework,
        p.join(user('ios-profile'), 'Flutter.xcframework'),
      );
      expect(
        profile.patchedSdkRoot,
        p.join(user('common'), 'flutter_patched_sdk'),
      );
      expect(cache().engineArtifact, 'ios');
    },
  );
}

void _writeHostArtifacts(
  String directory,
  String Function(String) executableName,
) {
  Directory(p.join(directory, 'shader_lib')).createSync(recursive: true);
  for (final name in [
    'vm_isolate_snapshot.bin',
    'isolate_snapshot.bin',
    executableName('impellerc'),
  ]) {
    File(p.join(directory, name)).writeAsStringSync(name);
  }
}

void _writeEngineFramework(
  String slice, {
  required bool folded,
  String? engineRevision,
}) {
  final framework = Directory(p.join(slice, 'Flutter.framework'))
    ..createSync(recursive: true);
  for (final name in ['Flutter', 'Info.plist']) {
    File(
      p.join(framework.path, folded ? name.toLowerCase() : name),
    ).writeAsStringSync(
      name == 'Info.plist' && engineRevision != null
          ? PropertyListSerialization.stringWithPropertyList({
              'CFBundleExecutable': 'Flutter',
              'FlutterEngine': engineRevision,
            })
          : name,
    );
  }
}

@internal
final class RecordingTestLogOutput implements LogOutput {
  final stderrLines = <String>[];
  @override
  bool get supportsAnsi => false;
  @override
  int get terminalColumns => 80;
  @override
  void stdout(String message) {}
  @override
  void stderr(String message) => stderrLines.add(message);
  @override
  void write(String message) {}
}

Uint8List _unixZip(Archive archive) {
  final bytes = Uint8List.fromList(ZipEncoder().encode(archive));
  final data = ByteData.sublistView(bytes);
  for (var offset = 0; offset + 6 <= bytes.length; offset++) {
    if (data.getUint32(offset, Endian.little) == 0x02014b50) {
      data.setUint16(offset + 4, 0x0314, Endian.little);
    }
  }
  return bytes;
}

Log _log() => Log(output: NativeTestLogOutput());

@internal
final class NativeTestLogOutput implements LogOutput {
  @override
  bool get supportsAnsi => false;
  @override
  int get terminalColumns => 80;
  @override
  void stdout(String message) {}
  @override
  void stderr(String message) {}
  @override
  void write(String message) {}
}

Downloader _downloader() => Downloader(
  createClient: () => throw StateError(
    'Unexpected engine artifact download during isolated tests',
  ),
  log: _log(),
);
