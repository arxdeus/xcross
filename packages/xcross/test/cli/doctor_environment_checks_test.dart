// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/grandslam/app_token_exchange.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_session_store.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:cli_kit/shared/process/tool_lookup.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/diagnostics/device_probe.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/macos/cli/macos_doctor_host.dart';
import 'package:xcross/src/host/shared/cli/default_doctor_host.dart';
import 'package:xcross/src/shared/cli/basic/doctor_environment_checks.dart';
import 'package:xcross/src/shared/cli/basic/doctor_host.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';

import '../log_fixture.dart';
import 'auth_fixture.dart';

void main() {
  for (final host in <PlatformHostInterface>[
    LinuxHost(
      currentDirectory: '/fixture',
      environment: const {'PATH': '/fixture/bin'},
    ),
    WindowsHost(
      currentDirectory: r'C:\fixture',
      environment: const {'PATH': r'C:\fixture\bin', 'PATHEXT': '.exe;.bat'},
    ),
  ]) {
    test('optional CocoaPods tools on ${host.name} follow PATH', () async {
      final fixture = DoctorServiceFixture(baseHost: host, usePathLookup: true);
      addTearDown(fixture.dispose);
      final missing = await fixture.checks.cocoaPods();
      expect(missing.map((check) => check.name), ['Ruby', 'CocoaPods']);
      expect(
        missing.map((check) => check.status),
        everyElement(DoctorStatus.warning),
      );

      final paths = host.paths.context;
      final bin = paths.join(paths.current, 'bin');
      final ruby = paths.join(bin, host.paths.executableName('ruby'));
      final pod = paths.join(
        bin,
        host.paths.executableName('pod', extension: '.bat'),
      );
      fixture.fileSystem.directory(bin).createSync(recursive: true);
      fixture.fileSystem.file(ruby).writeAsStringSync('ruby');
      if (host is WindowsHost) {
        fixture.fileSystem
            .file(paths.join(bin, 'pod'))
            .writeAsStringSync('#!ruby');
        expect(
          (await fixture.checks.cocoaPods()).last.status,
          DoctorStatus.warning,
        );
      }
      fixture.fileSystem.file(pod).writeAsStringSync('pod');
      final present = await fixture.checks.cocoaPods();
      expect(
        present.map((check) => check.status),
        everyElement(DoctorStatus.success),
      );
      expect(present.map((check) => check.path), [ruby, pod]);
    });
  }

  test(
    'doctor consumes selected host and explicit compiler directories',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
      );
      addTearDown(fixture.dispose);
      fixture.processes.linkerVersion = 'LLD 18.1.3';
      final checks = await fixture.checks.iosToolchain();
      expect(fixture.lookup.requests.take(2).map((request) => request.$1), [
        'swift',
        'clang++',
      ]);
      expect(
        fixture.lookup.requests
            .take(2)
            .every((request) => request.$2.single == '/fixture/llvm'),
        isTrue,
      );
      expect(checks.map((check) => check.name), [
        'Host',
        'swift',
        'clang++',
        'iOS clang',
        'iOS linker',
        'Darwin SDK',
      ]);
      expect(checks.first.message, 'linux is supported.');
      expect(
        checks.firstWhere((check) => check.name == 'iOS linker').status,
        DoctorStatus.warning,
      );
    },
  );

  test(
    'doctor warns when a configured PATH entry has a linker that cannot link iOS',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
        configuredPath: const ['/fixture/swift/bin'],
      );
      addTearDown(fixture.dispose);
      final linker = fixture.addLinker('/fixture/swift/bin');
      fixture.processes.iosProbeFailures[linker] =
          'ld64.lld: error: unknown platform: ios';

      final check = (await fixture.checks.iosToolchain()).singleWhere(
        (check) => check.name == 'Configured PATH',
      );

      expect(check.status, DoctorStatus.warning);
      expect(check.path, '/fixture/swift/bin');
      expect(check.message, contains('[toolchain.path_linker_unusable]'));
      expect(check.message, contains('[/fixture/swift/bin]'));
      expect(check.message, contains('ld64.lld cannot link iOS'));
      expect(check.message, contains('unknown platform: ios'));
      expect(check.message, contains('environment.PATH'));
    },
  );

  test(
    'doctor warns accurately when a configured PATH entry has lld < 19',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
        configuredPath: const ['/fixture/llvm-18/bin'],
      );
      addTearDown(fixture.dispose);
      final linker = fixture.addLinker('/fixture/llvm-18/bin');
      fixture.processes.linkerVersions[linker] = 'LLD 18.1.3';

      final check = (await fixture.checks.iosToolchain()).singleWhere(
        (check) => check.name == 'Configured PATH',
      );

      expect(check.status, DoctorStatus.warning);
      expect(check.path, '/fixture/llvm-18/bin');
      expect(check.message, contains('[toolchain.path_linker_unusable]'));
      expect(check.message, contains('[/fixture/llvm-18/bin]'));
      expect(check.message, contains('18.1'));
      expect(check.message, contains('selector stubs'));
      expect(check.message, isNot(contains('cannot link iOS')));
    },
  );

  test(
    'doctor emits no Configured PATH warning when entries are clean',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
        configuredPath: const [
          '',
          '/fixture/llvm-19/bin',
          '/fixture/no-linker',
          '/fixture/does-not-exist',
        ],
      );
      addTearDown(fixture.dispose);
      final linker = fixture.addLinker('/fixture/llvm-19/bin');
      fixture.processes.linkerVersions[linker] = 'LLD 19.1.0';
      fixture.fileSystem.directory('/fixture/no-linker').createSync();

      final checks = await fixture.checks.iosToolchain();
      expect(checks.where((check) => check.name == 'Configured PATH'), isEmpty);
    },
  );

  test(
    'doctor deduplicates repeated configured PATH entries and reports multiple bad dirs',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
        configuredPath: const [
          '/fixture/swift/bin',
          '/fixture/swift/bin/',
          '/fixture/swift/./bin',
          '/fixture/llvm-19/bin',
          '/fixture/llvm-18/bin',
        ],
      );
      addTearDown(fixture.dispose);
      final swiftLinker = fixture.addLinker('/fixture/swift/bin');
      fixture.processes.iosProbeFailures[swiftLinker] =
          'ld64.lld: error: unknown platform: ios';
      final goodLinker = fixture.addLinker('/fixture/llvm-19/bin');
      fixture.processes.linkerVersions[goodLinker] = 'LLD 19.1.0';
      final oldLinker = fixture.addLinker('/fixture/llvm-18/bin');
      fixture.processes.linkerVersions[oldLinker] = 'LLD 18.1.3';

      final warnings = (await fixture.checks.iosToolchain())
          .where((check) => check.name == 'Configured PATH')
          .toList();

      expect(warnings, hasLength(2));
      expect(warnings.map((check) => check.path), [
        '/fixture/swift/bin',
        '/fixture/llvm-18/bin',
      ]);
      expect(warnings[0].message, contains('cannot link iOS'));
      expect(warnings[1].message, contains('selector stubs'));
    },
  );

  test(
    'doctor warns once for Windows configured PATH duplicates differing in case',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: WindowsHost(
          currentDirectory: r'C:\',
          environment: const {'USERPROFILE': r'C:\Users\Fixture'},
        ),
        configuredPath: const [
          r'C:\Swift\bin',
          r'c:\swift\bin\',
          'C:/Swift/bin',
        ],
      );
      addTearDown(fixture.dispose);
      final linker = fixture.addLinker(r'C:\Swift\bin');
      fixture.processes.iosProbeFailures[linker] =
          'ld64.lld: error: unknown platform: ios';

      final warnings = (await fixture.checks.iosToolchain())
          .where((check) => check.name == 'Configured PATH')
          .toList();

      expect(warnings, hasLength(1));
      expect(warnings.single.status, DoctorStatus.warning);
      expect(warnings.single.path, r'C:\Swift\bin');
      expect(
        warnings.single.message,
        contains('[toolchain.path_linker_unusable]'),
      );
      expect(warnings.single.message, contains(r'[C:\Swift\bin]'));
    },
  );

  test('doctor lists host Swift environment checks after the tools', () async {
    final fixture = DoctorServiceFixture(
      baseHost: LinuxHost(
        currentDirectory: '/fixture',
        environment: const {'HOME': '/fixture'},
      ),
      swiftEnvironmentChecks: () async => const [
        DoctorCheck.warning('SDKROOT', 'fixture warning', path: '/sdk'),
      ],
    );
    addTearDown(fixture.dispose);
    final checks = await fixture.checks.iosToolchain();
    expect(checks.map((check) => check.name), [
      'Host',
      'swift',
      'clang++',
      'SDKROOT',
      'iOS clang',
      'iOS linker',
      'Darwin SDK',
    ]);
    final sdkRoot = checks.firstWhere((check) => check.name == 'SDKROOT');
    expect(sdkRoot.status, DoctorStatus.warning);
    expect(sdkRoot.path, '/sdk');
  });

  test('doctor reports a failing Swift environment probe', () async {
    final fixture = DoctorServiceFixture(
      baseHost: LinuxHost(
        currentDirectory: '/fixture',
        environment: const {'HOME': '/fixture'},
      ),
      swiftEnvironmentChecks: () async => throw StateError('probe broke'),
    );
    addTearDown(fixture.dispose);
    final check = (await fixture.checks.iosToolchain()).firstWhere(
      (check) => check.name == 'Swift environment',
    );
    expect(check.status, DoctorStatus.failure);
    expect(check.message, contains('probe broke'));
  });

  test('doctor reports missing tools without installer effects', () async {
    final fixture = DoctorServiceFixture(
      baseHost: LinuxHost(
        currentDirectory: '/fixture',
        environment: const {'HOME': '/fixture'},
      ),
      sdkInstalled: false,
      tools: const {},
    );
    addTearDown(fixture.dispose);
    final checks = await fixture.checks.iosToolchain();
    expect(
      checks.where((check) => check.status == DoctorStatus.failure),
      hasLength(5),
    );
    expect(
      checks[1].message,
      'Not found. Run `xcross setup` after installing Swift.',
    );
    expect(checks[3].message, contains('Darwin SDK is not installed.'));
    expect(fixture.processes.calls, isEmpty);
  });

  test('LLVM checks probe the resolved binaries and reject swiftly', () async {
    final fixture = DoctorServiceFixture(
      baseHost: LinuxHost(currentDirectory: '/fixture'),
    );
    addTearDown(fixture.dispose);
    const lipo = '/fixture/llvm/llvm-lipo';
    const strip = '/fixture/llvm/llvm-strip';
    const swiftly = '/fixture/.swiftly/bin/swiftly';
    fixture.lookup.tools['llvm-strip'] = strip;
    fixture.processes.toolVersions.addAll({
      lipo: DoctorServiceProcess('Homebrew LLVM version 23.1.7', '', 0),
      strip: DoctorServiceProcess('', 'LLVM version 23.1.7', 0),
      swiftly: DoctorServiceProcess('1.1.3', '', 0),
    });

    final archiver = await fixture.checks.swiftPmLibrarian(() async => swiftly);
    expect(archiver.status, DoctorStatus.failure);
    expect(archiver.message, contains('swiftly dispatcher'));
    expect(archiver.path, swiftly);
    expect(
      (await fixture.checks.llvmLipo(() async => lipo)).status,
      DoctorStatus.success,
    );
    expect((await fixture.checks.llvmStrip()).message, 'LLVM version 23.1.7');
    expect(fixture.processes.calls.map((call) => call.$1), [
      swiftly,
      lipo,
      strip,
    ]);
    expect(
      fixture.processes.calls.map((call) => call.$2),
      everyElement(['--version']),
    );

    fixture.processes.toolVersions[strip] = DoctorServiceProcess('', 'error');
    expect((await fixture.checks.llvmStrip()).status, DoctorStatus.failure);
    fixture.lookup.tools.remove('llvm-strip');
    expect((await fixture.checks.llvmStrip()).status, DoctorStatus.warning);
    expect(
      (await fixture.checks.llvmLipo(() async => null)).status,
      DoctorStatus.failure,
    );
  });

  test('LLVM remediation follows the injected doctor host policy', () async {
    for (final (policy, hint) in <(DoctorHost, Matcher)>[
      (const MacOSDoctorHost(), contains(r'$(brew --prefix llvm)')),
      (const DefaultDoctorHost(), isNot(contains('brew'))),
    ]) {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(currentDirectory: '/fixture'),
        hostPolicy: policy,
      );
      addTearDown(fixture.dispose);
      final lipo = await fixture.checks.llvmLipo(() async => null);
      expect(lipo.status, DoctorStatus.failure);
      expect(lipo.message, hint);
    }
  });

  test('doctor ignores unidentifiable SDK without probing Swift', () async {
    final fixture = DoctorServiceFixture(
      baseHost: LinuxHost(
        currentDirectory: '/fixture',
        environment: const {'HOME': '/fixture'},
      ),
      sdkInstalled: false,
    );
    addTearDown(fixture.dispose);
    fixture.sdkNamed('iPhoneOS.sdk');
    expect(await fixture.checks.swiftTooOldForSdk(fixture.bundle), isNull);
    expect(fixture.identityRequests, 0);
  });

  test(
    'doctor resolves device tools before authentication and discovery',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
      );
      addTearDown(fixture.dispose);
      fixture.devices.resolveFailure = StateError(
        'fixture device tools missing',
      );
      fixture.fileSystem.acquisitions.clear();
      final checks = await fixture.checks.deployment();
      expect(checks.single.name, 'Device tools');
      expect(checks.single.message, 'Bad state: fixture device tools missing');
      expect(fixture.devices.calls, ['resolve']);
      expect(fixture.fileSystem.acquisitions, isEmpty);
    },
  );

  test(
    'doctor catches discovery version errors after authentication',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
      );
      addTearDown(fixture.dispose);
      fixture.devices.found = const [
        Device(name: 'Phone', udid: 'phone', type: ConnectionType.usb),
      ];
      fixture.devices.versionFailure = StateError(
        'fixture version unavailable',
      );
      final checks = await fixture.checks.deployment();
      expect(checks.map((check) => check.name), [
        'Device tools',
        'Authentication',
        'Device',
      ]);
      expect(checks.last.status, DoctorStatus.warning);
      expect(
        checks.last.message,
        'Discovery failed: Bad state: fixture version unavailable',
      );
      expect(fixture.devices.calls, ['resolve', 'devices', 'version:phone']);
    },
  );

  test('doctor refuses saved local ADI Apple ID sessions', () async {
    final fixture = DoctorServiceFixture(
      baseHost: LinuxHost(
        currentDirectory: '/fixture',
        environment: const {'HOME': '/fixture'},
      ),
    );
    addTearDown(fixture.dispose);
    await GrandSlamSessionStore(
      hostServices: AppleHostServices(
        // The session is written straight to the fixture's backing directory,
        // so it needs a host whose path style matches the real filesystem.
        host: Platform.isWindows
            ? WindowsHost(
                currentDirectory: fixture.root.path,
                environment: {'USERPROFILE': fixture.root.path},
              )
            : LinuxHost(
                currentDirectory: fixture.root.path,
                environment: {'HOME': fixture.root.path},
              ),
        machineIdentity: const AuthNamespaceIdentity(),
        permissions: AuthNamespacePermissions(),
      ),
    ).save(
      GrandSlamSession(
        username: 'dev@example.com',
        teamId: 'TEAM',
        anisetteProvider: kLegacyAdiProviderId,
        token: DeveloperServicesLoginToken(
          adsid: 'adsid',
          token: 'token',
          expiry: DateTime.now().add(const Duration(days: 1)),
        ),
      ),
    );
    final checks = await fixture.checks.deployment();
    final authentication = checks.singleWhere(
      (check) => check.name == 'Authentication',
    );
    expect(authentication.status, DoctorStatus.failure);
    expect(authentication.message, contains('no longer supported'));
    expect(authentication.message, contains('xcross auth --apple-id <email>'));
  });

  test('doctor preserves unknown, old and supported device messages', () async {
    final fixture = DoctorServiceFixture(
      baseHost: LinuxHost(
        currentDirectory: '/fixture',
        environment: const {'HOME': '/fixture'},
      ),
    );
    addTearDown(fixture.dispose);
    fixture.devices.versions.addAll({'unknown': null, 'old': 16, 'new': 17});
    final checks = await fixture.checks.devices(const [
      Device(name: 'Unknown', udid: 'unknown', type: ConnectionType.usb),
      Device(name: 'Old', udid: 'old', type: ConnectionType.usb),
      Device(name: 'New', udid: 'new', type: ConnectionType.usb),
    ]);
    expect(checks.map((check) => check.status), [
      DoctorStatus.warning,
      DoctorStatus.failure,
      DoctorStatus.success,
    ]);
    expect(checks.map((check) => check.message), [
      'Unknown (unknown): could not read the iOS version.',
      'Old (old) runs iOS 16; iOS 17 or later is required.',
      'New (new) runs iOS 17.',
    ]);
    expect(fixture.devices.calls, [
      'version:unknown',
      'version:old',
      'version:new',
    ]);
  });
}

@internal
final class DoctorServiceFixture {
  DoctorServiceFixture({
    required PlatformHostInterface baseHost,
    DoctorHost hostPolicy = const DefaultDoctorHost(),
    Map<String, String>? tools,
    bool usePathLookup = false,
    bool sdkInstalled = true,
    Future<List<DoctorCheck>> Function()? swiftEnvironmentChecks,
    List<String> configuredPath = const [],
    (int, int)? minimumSwift,
  }) {
    root = Directory.systemTemp.createTempSync('xcross-doctor-services-');
    final logicalRoot = baseHost.paths.context.current;
    fileSystem = DoctorServiceFileSystem(
      baseHost.paths.context,
      logicalRoot,
      root.path,
    );
    processes = DoctorServiceProcesses();
    host = DoctorServiceHost(baseHost, fileSystem, processes);
    final paths = host.paths.context;
    bundle = paths.join(logicalRoot, 'bundle');
    final log = testLog();
    lookup = DoctorServiceLookup(
      host,
      tools ??
          {
            for (final name in [
              'swift',
              'clang++',
              'llvm-ar',
              'clang',
              'ld64.lld',
            ])
              name: paths.join(
                logicalRoot,
                'bin',
                host.paths.executableName(name),
              ),
            'flutter': paths.join(
              logicalRoot,
              'flutter',
              host.paths.executableName('flutter', extension: '.bat'),
            ),
          },
    );
    runner = ProcessRunner(
      host,
      log: log,
      toolLookup: usePathLookup ? null : lookup,
      stdinStream: const Stream.empty(),
      stdoutSink: testByteSink(),
      stderrSink: testByteSink(),
    );
    repository = DarwinSdkRepository(host, log: log, installBundle: bundle);
    toolchain = DarwinToolchainResolver(
      runner,
      DoctorServiceLocations(paths.join(logicalRoot, 'llvm')),
    );
    devices = DoctorServiceDevices();
    checks = DoctorEnvironmentChecks(
      hostPlatform: host,
      hostPolicy: hostPolicy,
      runner: runner,
      repository: repository,
      toolchain: toolchain,
      buildPlatform: const IPhoneBuildPlatform(),
      deviceDiagnostics: devices,
      appleHostServices: AppleHostServices(
        host: host,
        machineIdentity: const AuthNamespaceIdentity(),
        permissions: AuthNamespacePermissions(),
      ),
      sdkMismatch: sdkMismatch,
      sdkToolchainIdentity: sdkIdentity,
      createAppleHttpClient: () => throw StateError('Unexpected doctor HTTP'),
      swiftEnvironmentChecks: swiftEnvironmentChecks,
      minimumSwift: minimumSwift,
      swiftInstallGuidance: 'Install Swift from the fixture installer.',
      configuredPath: configuredPath,
    );
    if (sdkInstalled) installSdk();
  }

  late final Directory root;
  late final DoctorServiceFileSystem fileSystem;
  late final DoctorServiceProcesses processes;
  late final DoctorServiceHost host;
  late final DoctorServiceLookup lookup;
  late final ProcessRunner<DoctorServiceHost> runner;
  late final DarwinSdkRepository<DoctorServiceHost> repository;
  late final DarwinToolchainResolver<DoctorServiceHost> toolchain;
  late final DoctorServiceDevices devices;
  late final DoctorEnvironmentChecks<DoctorServiceHost> checks;
  late final String bundle;
  String swiftVersion = 'Swift version 6.4';
  String? mismatch;
  Error? identityFailure;
  int identityRequests = 0;

  Future<String?> sdkMismatch(String bundle) async => mismatch;
  Future<Map<String, String>> sdkIdentity() async {
    identityRequests++;
    if (identityFailure case final error?) throw error;
    return {
      'swift': lookup.tools['swift'] ?? '/fixture/swift',
      'version': swiftVersion,
    };
  }

  void sdkNamed(String name) => fileSystem
      .directory(
        host.paths.context.join(
          bundle,
          'Developer',
          'Platforms',
          'iPhoneOS.platform',
          'Developer',
          'SDKs',
          name,
        ),
      )
      .createSync(recursive: true);

  String addLinker(String directory) {
    fileSystem.directory(directory).createSync(recursive: true);
    final path = host.paths.context.join(
      directory,
      host.paths.executableName('ld64.lld'),
    );
    fileSystem.file(path).writeAsStringSync('fixture linker');
    return path;
  }

  void installSdk({String name = 'iPhoneOS26.0.sdk'}) {
    final paths = host.paths.context;
    final sdk = paths.join(
      bundle,
      'Developer',
      'Platforms',
      'iPhoneOS.platform',
      'Developer',
      'SDKs',
      name,
    );
    fileSystem
        .directory(paths.join(sdk, 'System', 'Library', 'Frameworks'))
        .createSync(recursive: true);
    for (final metadata in ['info.json', 'swift-sdk.json', 'toolset.json']) {
      fileSystem.file(paths.join(bundle, metadata)).writeAsStringSync('{}');
    }
    for (final relative in [
      [
        'Developer',
        'Toolchains',
        'XcodeDefault.xctoolchain',
        'usr',
        'lib',
        'swift',
        'iphoneos',
        'layouts-arm64.yaml',
      ],
      [
        'Developer',
        'Runtimes',
        'XcodeDefault.xctoolchain',
        'usr',
        'bin',
        'layouts-arm64.yaml',
      ],
    ]) {
      final file = fileSystem.file(paths.joinAll([bundle, ...relative]));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('fixture-layout');
    }
  }

  void dispose() => root.deleteSync(recursive: true);
}

@internal
final class DoctorServiceHost implements PlatformHostInterface {
  const DoctorServiceHost(this.base, this.fileSystem, this.processes);
  final PlatformHostInterface base;
  @override
  final HostFileSystemInterface fileSystem;
  @override
  final HostProcessInterface processes;
  @override
  String get name => base.name;
  @override
  String get architecture => base.architecture;
  @override
  HostPathsInterface get paths => base.paths;
  @override
  HostEnvironmentInterface get environment => base.environment;
}

@internal
final class DoctorServiceFileSystem implements HostFileSystemInterface {
  DoctorServiceFileSystem(this.paths, this.logicalRoot, this.backingRoot);
  final p.Context paths;
  final String logicalRoot;
  final String backingRoot;
  final List<String> acquisitions = [];
  String physical(String path) {
    if (path != logicalRoot && !paths.isWithin(logicalRoot, path)) {
      throw StateError('Unexpected diagnostic acquisition $path');
    }
    acquisitions.add(path);
    return p.joinAll([
      backingRoot,
      ...paths
          .split(paths.relative(path, from: logicalRoot))
          .where((part) => part != '.'),
    ]);
  }

  @override
  File file(String path) => DoctorServiceFile(path, File(physical(path)), this);
  @override
  Directory directory(String path) =>
      DoctorServiceDirectory(path, Directory(physical(path)), this);
  @override
  Link link(String path) => Link(physical(path));
  @override
  void makeExecutable(String path) =>
      throw StateError('Unexpected diagnostic chmod');
  @override
  void setPermissions(String path, int mode) =>
      throw StateError('Unexpected diagnostic permissions');
  @override
  Future<void> createArchiveLink(String destination, String target) async =>
      throw StateError('Unexpected diagnostic install');
}

@internal
final class DoctorServiceFile implements File {
  const DoctorServiceFile(this.path, this.backing, this.files);
  @override
  final String path;
  final File backing;
  final DoctorServiceFileSystem files;
  @override
  Directory get parent => files.directory(files.paths.dirname(path));
  @override
  bool existsSync() => backing.existsSync();
  @override
  int lengthSync() => backing.lengthSync();
  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      backing.readAsStringSync(encoding: encoding);
  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      backing.readAsString(encoding: encoding);
  @override
  Uint8List readAsBytesSync() => backing.readAsBytesSync();
  @override
  Future<Uint8List> readAsBytes() => backing.readAsBytes();
  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => backing.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );
  @override
  void writeAsBytesSync(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => backing.writeAsBytesSync(bytes, mode: mode, flush: flush);
  @override
  File copySync(String newPath) => backing.copySync(files.physical(newPath));
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError(invocation.memberName.toString());
}

@internal
final class DoctorServiceDirectory implements Directory {
  const DoctorServiceDirectory(this.path, this.backing, this.files);
  @override
  final String path;
  final Directory backing;
  final DoctorServiceFileSystem files;
  String _logical(String entry) => files.paths.joinAll([
    path,
    ...p.split(p.relative(entry, from: backing.path)),
  ]);
  @override
  bool existsSync() => backing.existsSync();
  @override
  String resolveSymbolicLinksSync() {
    // Logical paths carry no links; a missing directory fails as on disk.
    if (!backing.existsSync()) {
      throw FileSystemException('Cannot resolve symbolic links', path);
    }
    return path;
  }

  @override
  Directory get parent => files.directory(files.paths.dirname(path));
  @override
  void createSync({bool recursive = false}) =>
      backing.createSync(recursive: recursive);
  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => [
    for (final entry in backing.listSync(
      recursive: recursive,
      followLinks: followLinks,
    ))
      switch (entry) {
        Directory() => files.directory(_logical(entry.path)),
        File() => files.file(_logical(entry.path)),
        _ => files.link(_logical(entry.path)),
      },
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError(invocation.memberName.toString());
}

@internal
final class DoctorServiceLocations
    implements DarwinToolchainLocationsInterface {
  const DoctorServiceLocations(this.directory);
  final String directory;
  @override
  List<String> llvmToolDirectories() => [directory];
  @override
  String get clangInstallationHint => 'fixture clang installation';
  @override
  String get linkerInstallationHint => 'fixture linker installation';
}

@internal
final class DoctorServiceLookup
    implements ProcessToolLookupInterface<DoctorServiceHost> {
  DoctorServiceLookup(this.host, Map<String, String> tools)
    : tools = Map.of(tools);
  @override
  final DoctorServiceHost host;
  final Map<String, String> tools;
  final List<(String, List<String>)> requests = [];
  @override
  ProcessConfiguration? get configuration => null;
  @override
  Map<String, String> get effectiveEnvironment => host.environment.values;
  @override
  String resolveExecutable(String executable) => executable;
  @override
  String hostExecutableName(String name, {String extension = '.exe'}) =>
      host.paths.executableName(name, extension: extension);
  @override
  String? environmentValue(Map<String, String> environment, String name) =>
      host.environment.lookup(environment, name);
  @override
  String? resolvedExecutableName(String path) => null;
  @override
  Future<String?> which(
    String name, {
    Map<String, String>? environment,
    bool Function(String)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  }) async => (await whichAll(
    name,
    environment: environment,
    accept: accept,
    extraDirectories: extraDirectories,
    useConfiguration: useConfiguration,
  )).firstOrNull;
  @override
  Future<List<String>> whichAll(
    String name, {
    Map<String, String>? environment,
    bool Function(String)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  }) async {
    requests.add((name, extraDirectories.toList()));
    final path = tools[name];
    return path == null || (accept != null && !accept(path)) ? [] : [path];
  }

  @override
  Future<String> locateTool(
    String name, {
    Iterable<String> extraDirectories = const [],
  }) async =>
      await which(name, extraDirectories: extraDirectories) ??
      (throw StateError('Fixture tool missing: $name'));
}

@internal
final class DoctorServiceProcesses implements HostProcessInterface {
  @override
  ProcessExitDiagnostic describeExit(int exitCode) {
    if (exitCode < 0 || exitCode > 255) {
      throw StateError('Unexpected fixture exit: $exitCode');
    }
    return const ProcessExitDiagnostic(crashed: false, description: null);
  }

  String linkerVersion = 'LLD 19.1';
  final Map<String, String> linkerVersions = {};
  final Map<String, String> iosProbeFailures = {};
  final Map<String, DoctorServiceProcess> toolVersions = {};
  String? clangFailure;
  final List<(String, List<String>)> calls = [];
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
    calls.add((executable, List.of(arguments)));
    if (arguments.contains('--version')) {
      if (toolVersions[executable] case final tool?) return tool;
    }
    if (arguments.contains('-###')) {
      if (clangFailure case final error?) throw StateError(error);
    }
    if (arguments.contains('-platform_version')) {
      if (iosProbeFailures[executable] case final failure?) {
        return DoctorServiceProcess('', failure);
      }
    }
    return DoctorServiceProcess(
      arguments.contains('--version')
          ? (linkerVersions[executable] ?? linkerVersion)
          : '',
      'fixture missing probe input',
    );
  }

  @override
  Future<void> killTree(
    Process process, {
    Map<String, String>? environment,
    Map<String, String> executableOverrides = const {},
  }) async => throw StateError('Unexpected diagnostic termination');
  @override
  Future<String?> findOnShellPath(
    String name, {
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async => null;
}

@internal
final class DoctorServiceProcess implements Process {
  DoctorServiceProcess(this.output, this.errors, [this.code = 1]);
  final String output;
  final String errors;
  final int code;
  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode(output));
  @override
  Stream<List<int>> get stderr => Stream.value(utf8.encode(errors));
  @override
  IOSink get stdin => testByteSink();
  @override
  Future<int> get exitCode async => code;
  @override
  int get pid => 42;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      throw StateError('Unexpected diagnostic kill');
}

@internal
final class DoctorServiceDevices implements DeviceDiagnostics {
  Error? resolveFailure;
  Error? versionFailure;
  List<Device> found = [];
  final Map<String, int?> versions = {};
  final List<String> calls = [];
  @override
  Future<String> resolveExecutable() async {
    calls.add('resolve');
    if (resolveFailure case final error?) throw error;
    return '/fixture/pymd';
  }

  @override
  Future<List<Device>> devices() async {
    calls.add('devices');
    return found;
  }

  @override
  Future<int?> osMajorVersion(Device device) async {
    calls.add('version:${device.udid}');
    if (versionFailure case final error?) throw error;
    return versions[device.udid];
  }
}
