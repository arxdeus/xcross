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
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/swiftpm/swiftpm_checkout.dart';
import 'package:xcross/src/composition/swiftpm/swiftpm_foundation.dart';
import 'package:xcross/src/host/linux/swiftpm/swiftpm_host_policy.dart';
import 'package:xcross/src/host/shared/flutter/posix_toolchain_plugin_layout.dart';
import 'package:xcross/src/host/shared/sdk/inherited_swift_environment.dart';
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
import 'package:xcross/src/host/windows/swiftpm/host_build_services.dart';
import 'package:xcross/src/host/windows/swiftpm/swiftpm_host_policy.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/swiftpm/apple_host_tools.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/artifact_publication_coordinator.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/build_plan.dart';
import 'package:xcross/src/shared/swiftpm/checkout_manifest_normalizer.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/librarian_resolver.dart';
import 'package:xcross/src/shared/swiftpm/macho_dylib_rewriter.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/runtime.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';
import 'package:xcross/src/target/iphone/flutter/iphone_flutter_target.dart';
import 'package:xcross/src/target/iphone/swiftpm/iphone_swiftpm_target.dart';
import 'package:xcross/src/target/shared/swiftpm/swiftpm_target_policy.dart';
import 'package:xcross/src/target/simulator/swiftpm/simulator_swiftpm_target.dart';

import 'swiftpm_test_context.dart';

const int _mhArm64 = 0x0100_000C;
const int _mhExecute = 0x2;
const int _mhDylib = 0x6;
const int _lcLoadDylib = 0xC;
const int _lcIdDylib = 0xD;

/// Minimal thin 64-bit little-endian Mach-O binary with optional `LC_ID_DYLIB`
/// and `LC_LOAD_DYLIB` commands for assembly/rewriter tests.
@internal
Uint8List testMachOBinary({
  int fileType = _mhExecute,
  String? idDylib,
  List<String> loads = const [],
}) {
  final commands = BytesBuilder();
  var count = 0;

  void addDylibCommand(int type, String installName) {
    final encoded = utf8.encode(installName);
    final size = (24 + encoded.length + 1 + 7) & ~7;
    final header = ByteData(size)
      ..setUint32(0, type, Endian.little)
      ..setUint32(4, size, Endian.little)
      ..setUint32(8, 24, Endian.little)
      ..setUint32(12, 0, Endian.little)
      ..setUint32(16, 0x10000, Endian.little)
      ..setUint32(20, 0x10000, Endian.little);
    final bytes = header.buffer.asUint8List()
      ..setRange(24, 24 + encoded.length, encoded);
    commands.add(bytes);
    count++;
  }

  if (idDylib != null) {
    addDylibCommand(_lcIdDylib, idDylib);
  }
  for (final name in loads) {
    addDylibCommand(_lcLoadDylib, name);
  }
  final body = commands.takeBytes();
  final machHeader = ByteData(32)
    ..setUint32(0, 0xFEED_FACF, Endian.little)
    ..setUint32(4, _mhArm64, Endian.little)
    ..setUint32(8, 0, Endian.little)
    ..setUint32(12, fileType, Endian.little)
    ..setUint32(16, count, Endian.little)
    ..setUint32(20, body.length, Endian.little);
  // 256 zero bytes after load commands gives MachoDylibRewriter room to grow
  // install-name commands in place if needed.
  return Uint8List.fromList([
    ...machHeader.buffer.asUint8List(),
    ...body,
    ...List<int>.filled(256, 0),
  ]);
}

@internal
final class RecordedProcessInvocation {
  const RecordedProcessInvocation({
    required this.executable,
    required this.arguments,
  });

  final String executable;
  final List<String> arguments;
}

@internal
final class NullProcessInputConsumer implements StreamConsumer<List<int>> {
  const NullProcessInputConsumer();

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();

  @override
  Future<void> close() async {}
}

@internal
final class FakeProcess implements Process {
  FakeProcess({String stdoutText = '', String stderrText = '', int code = 0})
    : stdout = Stream<List<int>>.fromIterable([
        if (stdoutText.isNotEmpty) utf8.encode(stdoutText),
      ]),
      stderr = Stream<List<int>>.fromIterable([
        if (stderrText.isNotEmpty) utf8.encode(stderrText),
      ]),
      exitCode = Future<int>.value(code);

  @override
  final int pid = 4242;

  @override
  final Future<int> exitCode;

  @override
  final Stream<List<int>> stdout;

  @override
  final Stream<List<int>> stderr;

  @override
  final IOSink stdin = IOSink(const NullProcessInputConsumer());

  Future<void> dispose() => stdin.close();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

@internal
final class RecordingHostProcesses implements HostProcessInterface {
  RecordingHostProcesses(
    this.delegate,
    this.fakeBinDir,
    this.hostPaths,
    this.onStart,
  );

  final HostProcessInterface delegate;
  final String fakeBinDir;
  final HostPathsInterface hostPaths;
  final Future<Process> Function(
    String executable,
    List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
  )
  onStart;
  final List<RecordedProcessInvocation> invocations = [];

  @override
  ProcessExitDiagnostic describeExit(int exitCode) =>
      delegate.describeExit(exitCode);

  @override
  Future<String?> findOnShellPath(
    String name, {
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    final candidate = p.join(fakeBinDir, hostPaths.executableName(name));
    return File(candidate).existsSync() ? candidate : null;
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
  }) {
    invocations.add(
      RecordedProcessInvocation(
        executable: executable,
        arguments: List<String>.unmodifiable(arguments),
      ),
    );
    return onStart(executable, arguments, workingDirectory, environment);
  }
}

@internal
final class FakeHostEnvironment implements HostEnvironmentInterface {
  const FakeHostEnvironment(this.inner, this.values);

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

@internal
final class FakePlatformHost implements PlatformHostInterface {
  FakePlatformHost(this.inner, this.processes, this.environment);

  final PlatformHostInterface inner;

  @override
  final HostProcessInterface processes;

  @override
  final HostEnvironmentInterface environment;

  @override
  String get architecture => inner.architecture;

  @override
  HostFileSystemInterface get fileSystem => inner.fileSystem;

  @override
  String get name => inner.name;

  @override
  HostPathsInterface get paths => inner.paths;
}

@internal
final class FakeDarwinToolchainLocations
    implements DarwinToolchainLocationsInterface {
  const FakeDarwinToolchainLocations();

  @override
  List<String> llvmToolDirectories() => const [];

  @override
  String get linkerInstallationHint => '';

  @override
  String get clangInstallationHint => '';
}

@internal
final class FakeAppleHostTools
    implements AppleHostTools<PlatformHostInterface> {
  const FakeAppleHostTools(this.host);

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

Future<String> _createMinimalSdkBundle(
  String root, {
  String sdkVersion = '',
  bool createCompilerRt = false,
}) async {
  final bundle = p.join(root, 'xcross-darwin.artifactbundle');
  for (final file in [
    p.join(bundle, 'info.json'),
    p.join(bundle, 'swift-sdk.json'),
    p.join(bundle, 'toolset.json'),
    p.join(
      bundle,
      'Developer',
      'Toolchains',
      'XcodeDefault.xctoolchain',
      'usr',
      'lib',
      'swift',
      'iphoneos',
      'layouts-arm64.yaml',
    ),
    p.join(
      bundle,
      'Developer',
      'Toolchains',
      'XcodeDefault.xctoolchain',
      'usr',
      'lib',
      'swift',
      'iphonesimulator',
      'layouts-arm64.yaml',
    ),
    p.join(
      bundle,
      'Developer',
      'Runtimes',
      'XcodeDefault.xctoolchain',
      'usr',
      'bin',
      'layouts-arm64.yaml',
    ),
  ]) {
    File(file)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{}');
  }
  for (final platform in ['iPhoneOS', 'iPhoneSimulator']) {
    final platformDir = p.join(
      bundle,
      'Developer',
      'Platforms',
      '$platform.platform',
    );
    final sdkDir = p.join(
      platformDir,
      'Developer',
      'SDKs',
      '$platform$sdkVersion.sdk',
    );
    File(
        p.join(
          sdkDir,
          'System',
          'Library',
          'Frameworks',
          'Foundation.framework',
          'Foundation.tbd',
        ),
      )
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('--- !tapi-tbd\n');
    final name = platform.toLowerCase();
    File(p.join(platformDir, 'Info.plist')).writeAsStringSync(
      '<plist version="1.0"><dict><key>Name</key><string>$name</string></dict></plist>',
    );
    File(p.join(sdkDir, 'SDKSettings.json')).writeAsStringSync(
      jsonEncode({
        'CanonicalName': name,
        'Version': sdkVersion.isEmpty ? '26.5' : sdkVersion,
      }),
    );
  }
  if (createCompilerRt) {
    final darwinDir = Directory(
      p.join(
        bundle,
        'Developer',
        'Toolchains',
        'XcodeDefault.xctoolchain',
        'usr',
        'lib',
        'clang',
        '21',
        'lib',
        'darwin',
      ),
    )..createSync(recursive: true);
    File(
      p.join(darwinDir.path, 'libclang_rt.ios.a'),
    ).writeAsStringSync('!<arch>\n');
    File(
      p.join(darwinDir.path, 'libclang_rt.iossim.a'),
    ).writeAsStringSync('!<arch>\n');
  }
  // Stamp TBD patch so TbdBundlePatch skips traversal.
  File(p.join(bundle, '.xcross-tbd-patch-v1')).writeAsStringSync('ok');
  return bundle;
}

SwiftPmRuntime<PlatformHostInterface> _createRecordingRuntime({
  required bool windowsPolicy,
  required PlatformHostInterface innerHost,
  required String sdkBundle,
  required String fakeBinDir,
  required RecordingHostProcesses Function(HostProcessInterface) wrapProcesses,
  required Map<String, String> environment,
  required void Function(RecordingHostProcesses) attachRecorder,
  SwiftPmBackend backend = const SwiftBuildBackend(),
  SwiftPmTargetPolicy<PlatformHostInterface> Function(PlatformHostInterface)?
  targetPolicy,
}) {
  final recorder = wrapProcesses(innerHost.processes);
  attachRecorder(recorder);
  final host = FakePlatformHost(
    innerHost,
    recorder,
    FakeHostEnvironment(innerHost.environment, environment),
  );
  final runner = ProcessRunner<PlatformHostInterface>(
    host,
    log: testSwiftPmLog(),
    stdinStream: const Stream<List<int>>.empty(),
    stdoutSink: stdout,
    stderrSink: stderr,
  );
  final repository = DarwinSdkRepository<PlatformHostInterface>(
    host,
    log: testSwiftPmLog(),
    installBundle: sdkBundle,
  );
  final toolchain = DarwinToolchainResolver<PlatformHostInterface>(
    runner,
    const FakeDarwinToolchainLocations(),
  );
  final policy =
      targetPolicy?.call(host) ??
      IPhoneFlutterTarget<PlatformHostInterface>(IPhoneTarget(host));
  final forwarder = File(
    p.join(fakeBinDir, host.paths.executableName('xcross')),
  )..writeAsStringSync('fixture');
  final tools = AppleToolShimResolver<PlatformHostInterface>(
    policy.target,
    runner,
    repository,
    toolchain,
    hostTools: FakeAppleHostTools(host),
    executable: forwarder.path,
  );
  final artifactFileSystem = PosixSwiftPmArtifactFileSystem(host);
  final parts = SwiftPmCheckoutAssemblyParts.prepare(
    runner: runner,
    fileSystem: artifactFileSystem,
  );
  const attributes = PosixSwiftPmCheckoutAttributes();
  final checkout = assembleSwiftPmCheckout(
    parts: parts,
    gitPolicy: const PosixSwiftPmCheckoutGitPolicy(),
    fallback: PosixSwiftPmCheckoutFallback(
      fileSystem: artifactFileSystem,
      filesystem: parts.filesystem,
      graph: parts.graph,
    ),
    attributes: attributes,
    linkCreator: PosixSwiftPmCheckoutLinkCreator(artifactFileSystem),
  );
  final normalizer = SwiftPmCheckoutManifestNormalizer(
    fileSystem: artifactFileSystem,
    filesystem: parts.filesystem,
    attributes: attributes,
    policy: PosixSwiftPmVendoredManifestPolicy(
      sourceNormalizer: parts.sourceNormalizer,
      sourceFallback: parts.sourceFallback,
    ),
  );
  // WindowsSwiftPmHostPolicy sets warmsImplicitModules: true so tests verify
  // allowModuleWarmup: false suppresses source-tree writes even when the host
  // policy requests warmup.
  final hostPolicy = windowsPolicy
      ? WindowsSwiftPmHostPolicy(
          runner,
          swiftEnvironment: const InheritedSwiftEnvironment(),
        )
      : const LinuxSwiftPmHostPolicy();
  const selectedIdentity = TestSwiftPmSdkIdentity();
  final coordinator = SwiftPmPublicationCoordinator(
    locks: FileSwiftPmPublicationLockProvider(artifactFileSystem),
    pathKey: host.paths.pathKey,
  );
  final transport = FixtureSwiftPmArchiveTransport([]);
  final copyPolicy = PosixSwiftPmArtifactCopyPolicy(artifactFileSystem);
  final librarianResolver = SwiftPmLibrarianResolver<PlatformHostInterface>(
    runner: runner,
    filesystem: parts.filesystem,
    lookup: FixtureSwiftPmLlvmToolLookup(
      runner: runner,
      find: (name) async {
        final candidate = p.join(
          fakeBinDir,
          innerHost.paths.executableName(name),
        );
        return File(candidate).existsSync() ? candidate : null;
      },
    ),
  );
  final hostBuildServices = WindowsSwiftPmHostBuildServices(
    target: policy.target,
    filesystem: parts.filesystem,
    sdkIdentity: selectedIdentity,
    runner: runner,
    sdkRepository: repository,
    toolchainResolver: toolchain,
    librarianResolver: librarianResolver,
  );
  final foundation = prepareSwiftPmFoundation(
    backend: backend,
    hostBuildServices: hostBuildServices,
    librarianResolver: librarianResolver,
    policy: policy,
    runner: runner,
    sdkRepository: repository,
    toolchainResolver: toolchain,
    tools: tools,
    hostPolicy: hostPolicy,
    artifactFileSystem: artifactFileSystem,
    sdkIdentity: selectedIdentity,
    publicationCoordinator: coordinator,
    transport: transport,
    copyPolicy: copyPolicy,
    filesystem: parts.filesystem,
    checkoutAttributes: attributes,
  );
  return SwiftPmRuntime<PlatformHostInterface>(
    policy,
    runner,
    repository,
    toolchain,
    tools,
    hostPolicy,
    artifactFileSystem,
    selectedIdentity,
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
    attributes,
    normalizer,
    foundation,
    PosixSwiftPmGatePlatform(fileSystem: artifactFileSystem),
  );
}

void main() {
  test('SwiftPmBuildConfiguration maps directory and manifest names', () {
    expect(SwiftPmBuildConfiguration.debug.directoryName, 'debug');
    expect(SwiftPmBuildConfiguration.debug.manifestName, 'debug.yaml');
    expect(SwiftPmBuildConfiguration.release.directoryName, 'release');
    expect(SwiftPmBuildConfiguration.release.manifestName, 'release.yaml');
  });

  test('the same Linux host policy supports either backend', () {
    const policy = LinuxSwiftPmHostPolicy();
    const native = NativeSwiftPmBackend();
    final defaultRuntime = testSwiftPmRuntime(hostPolicy: policy);
    final nativeRuntime = testSwiftPmRuntime(
      hostPolicy: policy,
      backend: native,
    );
    expect(defaultRuntime.hostPolicy, same(nativeRuntime.hostPolicy));
    expect(defaultRuntime.backend, isA<SwiftBuildBackend>());
    expect(nativeRuntime.backend, same(native));
    expect(nativeRuntime.buildPlan.backend, same(native));
    expect(native.libraryArguments('Plugins', 'LinkPlan'), [
      '--product',
      'Plugins',
    ]);
    expect(
      defaultRuntime.backend.libraryArguments('Plugins', 'LinkPlan'),
      isEmpty,
    );
    const release = SwiftPmBuildConfiguration.release;
    expect(
      native.cacheManifest('scratch', release),
      p.join('scratch', 'release.yaml'),
    );
    expect(defaultRuntime.backend.cacheManifest('scratch', release), isNull);
  });

  group('SwiftPmBuildPlan release and executable arguments', () {
    final runtime = testSwiftPmRuntime();

    test('framework paths reach the separate Xcode link task', () {
      const slice = '/engine cache/Flutter.xcframework/ios-arm64';
      final arguments = runtime.buildPlan.swiftBuildArguments(
        packageDir: '/plugins',
        scratchPath: '/scratch',
        setup: const SwiftPmBackendSetup(
          sdk: '/iPhoneOS.sdk',
          xcodeTarget: IosDeploymentTarget(
            '17.0',
            platform: IPhoneBuildPlatform(),
          ),
          arguments: [
            '--triple',
            'arm64-apple-ios17.0',
            '--sdk',
            '/iPhoneOS.sdk',
          ],
        ),
        frameworkSearchPaths: const [slice],
      );
      expect(arguments, containsAllInOrder(['-Xcc', '-F', '-Xcc', slice]));
      expect(
        arguments,
        containsAllInOrder(['-Xswiftc', '-F', '-Xswiftc', slice]),
      );
      final index = arguments.indexOf('-F$slice');
      expect(index, greaterThan(0));
      expect(arguments[index - 1], '-Xlinker');
    });

    test('emits --configuration and -debug-info-format none plus extras', () {
      final debugArgs = runtime.buildPlan.swiftBuildArguments(
        packageDir: '/pkg',
        scratchPath: '/scratch',
        setup: SwiftPmBackendSetup.installed(
          sdk: '/ios.sdk',
          swiftSdksPath: '/sdks',
          triple: 'arm64-apple-ios',
        ),
        frameworkSearchPaths: const [],
      );
      expect(debugArgs, containsAllInOrder(['--configuration', 'debug']));
      expect(debugArgs, containsAllInOrder(['-debug-info-format', 'none']));

      final releaseArgs = runtime.buildPlan.swiftBuildArguments(
        packageDir: '/pkg',
        scratchPath: '/scratch',
        setup: SwiftPmBackendSetup.installed(
          sdk: '/ios.sdk',
          swiftSdksPath: '/sdks',
          triple: 'arm64-apple-ios',
        ),
        frameworkSearchPaths: const ['/fw'],
        configuration: SwiftPmBuildConfiguration.release,
        extraSwiftBuildArguments: const ['--product', 'MyApp'],
      );
      expect(releaseArgs, containsAllInOrder(['--configuration', 'release']));
      expect(releaseArgs, containsAllInOrder(['-debug-info-format', 'none']));
      expect(releaseArgs, containsAllInOrder(['--product', 'MyApp']));
    });

    test('executableBuildArguments sets --product and safe rpaths', () {
      final defaultArgs = SwiftPmBuildPlan.executableBuildArguments(
        productName: 'MyApp',
      );
      expect(defaultArgs, [
        '--product',
        'MyApp',
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '-rpath',
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '@executable_path/Frameworks',
      ]);

      final customRpath = SwiftPmBuildPlan.executableBuildArguments(
        productName: 'MyExtension',
        extraLinkerArguments: const [
          '-application_extension',
          '-e',
          '_NSExtensionMain',
          '-rpath',
          '@executable_path/../../Frameworks',
        ],
      );
      expect(customRpath, containsAllInOrder(['--product', 'MyExtension']));
      expect(customRpath, isNot(contains('@executable_path/Frameworks')));
      expect(
        customRpath,
        containsAllInOrder([
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '-application_extension',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '-e',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '_NSExtensionMain',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '-rpath',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '@executable_path/../../Frameworks',
        ]),
      );

      final extraRpath = SwiftPmBuildPlan.executableBuildArguments(
        productName: 'AppWithExtraRpath',
        extraSwiftBuildArguments: const [
          '-Xlinker',
          '-rpath',
          '-Xlinker',
          '@loader_path/Frameworks',
        ],
      );
      expect(extraRpath, isNot(contains('@executable_path/Frameworks')));
    });

    test(
      'executableBuildArguments emits Darwin -arch, -platform_version, and compiler-rt',
      () {
        final deviceArgs = SwiftPmBuildPlan.executableBuildArguments(
          productName: 'MyDeviceApp',
          linkerPlatform: 'ios',
          minimumOsVersion: '17.0',
          sdkVersion: '26.5',
          compilerRtLibrary: '/sdk/libclang_rt.ios.a',
        );
        expect(deviceArgs, [
          '--product',
          'MyDeviceApp',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '-rpath',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '@executable_path/Frameworks',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '-arch',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          'arm64',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '-platform_version',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          'ios',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '17.0',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '26.5',
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          '/sdk/libclang_rt.ios.a',
        ]);

        final simulatorArgs = SwiftPmBuildPlan.executableBuildArguments(
          productName: 'MySimApp',
          linkerPlatform: 'ios-simulator',
          minimumOsVersion: '18.0',
          compilerRtLibrary: '/sdk/libclang_rt.iossim.a',
        );
        expect(
          simulatorArgs,
          containsAllInOrder([
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '-arch',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            'arm64',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '-platform_version',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            'ios-simulator',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '18.0',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            defaultDarwinSdkVersion,
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '/sdk/libclang_rt.iossim.a',
          ]),
        );
        expect(
          simulatorArgs.join(' '),
          isNot(contains('-Xswiftc -Xlinker -Xswiftc -Xlinker')),
        );
      },
    );

    test('argumentsForTarget strips --product and replaces --target', () {
      const base = [
        '--package-path',
        '/pkg',
        '--configuration',
        'release',
        '--product',
        'MyApp',
        '--target',
        'OldTarget',
        '--product=InlineApp',
        '--target=OldInline',
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '-rpath',
      ];
      expect(SwiftPmBuildPlan.argumentsForTarget(base, 'WarmTarget'), [
        '--package-path',
        '/pkg',
        '--configuration',
        'release',
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '-rpath',
        '--target',
        'WarmTarget',
      ]);
    });
  });

  group('SwiftPmPackageBuilder and SwiftPmAssembly release & executable', () {
    late Directory tmp;
    late SwiftPmRuntime<MacOSHost> runtime;
    late SwiftPmPackageBuilder<MacOSHost> builder;
    late SwiftPmWorkspace workspace;
    const target = IosDeploymentTarget('17.0', platform: IPhoneBuildPlatform());
    const simTarget = IosDeploymentTarget(
      '17.0',
      platform: SimulatorBuildPlatform(),
    );

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('swiftpm_exec_rel_');
      runtime = testSwiftPmRuntime(
        backend: const NativeSwiftPmBackend(),
        environment: {...Platform.environment, 'XCROSS_CACHE_DIR': tmp.path},
        currentDirectory: tmp.path,
      );
      builder = SwiftPmPackageBuilder(runtime);
      workspace = builder.workspaceFor(tmp.path);
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    test('targetOutputDirectory respects configuration and platform', () async {
      expect(
        await builder.targetOutputDirectory(workspace, target),
        p.join(workspace.scratch, 'arm64-apple-ios', 'debug'),
      );
      expect(
        await builder.targetOutputDirectory(
          workspace,
          target,
          configuration: SwiftPmBuildConfiguration.release,
        ),
        p.join(workspace.scratch, 'arm64-apple-ios', 'release'),
      );
      expect(
        await builder.targetOutputDirectory(
          workspace,
          simTarget,
          configuration: SwiftPmBuildConfiguration.release,
        ),
        p.join(workspace.scratch, 'arm64-apple-ios-simulator', 'release'),
      );
      expect(
        await builder.targetDebugDirectory(workspace, target),
        await builder.targetOutputDirectory(workspace, target),
      );
    });

    test('assemble picks release directory and release.yaml', () async {
      final debugDir = await builder.targetOutputDirectory(workspace, target);
      final releaseDir = await builder.targetOutputDirectory(
        workspace,
        target,
        configuration: SwiftPmBuildConfiguration.release,
      );
      Directory(debugDir).createSync(recursive: true);
      Directory(releaseDir).createSync(recursive: true);

      File(p.join(debugDir, 'libReleasePkg.dylib')).writeAsBytesSync(
        testMachOBinary(fileType: _mhDylib, idDylib: '/stale/debug.dylib'),
      );
      final releaseDylib = File(p.join(releaseDir, 'libReleasePkg.dylib'))
        ..writeAsBytesSync(
          testMachOBinary(
            fileType: _mhDylib,
            idDylib: '/build/libReleasePkg.dylib',
          ),
        );
      Directory(p.join(releaseDir, 'ReleasePkg_Target.bundle')).createSync();
      File(
        p.join(workspace.scratch, 'release.yaml'),
      ).writeAsStringSync('client:\n  name: basic\n');

      final result = await builder.assemble(
        workspace: workspace,
        productName: 'ReleasePkg',
        deploymentTarget: target,
        configuration: SwiftPmBuildConfiguration.release,
      );
      expect(result.dylibPaths, [p.absolute(releaseDylib.path)]);
      expect(result.resourceBundlePaths, [
        p.absolute(p.join(releaseDir, 'ReleasePkg_Target.bundle')),
      ]);
      expect(
        utf8.decode(releaseDylib.readAsBytesSync(), allowMalformed: true),
        contains('@rpath/ReleasePkg.framework/ReleasePkg'),
      );
    });

    test(
      'discoverExecutable fails clearly when executable is missing',
      () async {
        final releaseDir = await builder.targetOutputDirectory(
          workspace,
          target,
          configuration: SwiftPmBuildConfiguration.release,
        );
        Directory(releaseDir).createSync(recursive: true);

        await expectLater(
          () => builder.assembleExecutable(
            workspace: workspace,
            productName: 'MissingApp',
            deploymentTarget: target,
            configuration: SwiftPmBuildConfiguration.release,
          ),
          throwsA(
            isA<SwiftPmError>().having(
              (e) => e.message,
              'message',
              contains('MissingApp'),
            ),
          ),
        );

        File(p.join(releaseDir, 'EmptyApp')).writeAsBytesSync(const []);
        await expectLater(
          () => runtime.assembly.discoverExecutable(
            releaseDir,
            productName: 'EmptyApp',
            layout: runtime.backend.products,
          ),
          throwsA(isA<SwiftPmError>()),
        );
      },
    );

    test(
      'discoverExecutable works without product dylib, rewrites sibling '
      'dylibs & executable loads, and collects bundles/frameworks/modules',
      () async {
        final releaseDir = await builder.targetOutputDirectory(
          workspace,
          target,
          configuration: SwiftPmBuildConfiguration.release,
        );
        final packageDir = p.join(tmp.path, 'MyAppPkg');
        Directory(releaseDir).createSync(recursive: true);
        Directory(packageDir).createSync(recursive: true);
        File(p.join(packageDir, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
  name: "MyAppPkg",
  platforms: [.iOS(.v17)],
  products: [.executable(name: "MyAppProduct", targets: ["AppTarget"])],
  targets: [.executableTarget(name: "AppTarget", resources: [.copy("Assets")])]
)
''');

        final siblingDylibPath = p.join(releaseDir, 'libHelper.dylib');
        File(siblingDylibPath).writeAsBytesSync(
          testMachOBinary(
            fileType: _mhDylib,
            idDylib: p.absolute(siblingDylibPath),
          ),
        );
        final exePath = p.join(releaseDir, 'CustomExe');
        File(exePath).writeAsBytesSync(
          testMachOBinary(
            loads: ['/usr/lib/libSystem.B.dylib', p.absolute(siblingDylibPath)],
          ),
        );

        // Dynamic vs static framework.
        final dynamicFwDir = Directory(
          p.join(releaseDir, 'DynamicKit.framework'),
        )..createSync(recursive: true);
        File(
          p.join(dynamicFwDir.path, 'DynamicKit'),
        ).writeAsBytesSync(testMachOBinary(fileType: _mhDylib));
        final staticFwDir = Directory(p.join(releaseDir, 'StaticKit.framework'))
          ..createSync(recursive: true);
        File(
          p.join(staticFwDir.path, 'StaticKit'),
        ).writeAsBytesSync(utf8.encode('!<arch>\n'));

        // Resource bundles: one in releaseDir, one missed by build output dir
        // but discovered via executable link command in release.yaml.
        final appBundle = Directory(
          p.join(releaseDir, 'MyAppPkg_AppTarget.bundle'),
        )..createSync(recursive: true);
        Directory(p.join(releaseDir, 'AppTarget.build')).createSync();
        Directory(p.join(releaseDir, 'DepTarget.build')).createSync();
        final depResourceSource =
            File(
                p.join(
                  tmp.path,
                  'DepPkg',
                  'Sources',
                  'DepTarget',
                  'Info.plist',
                ),
              )
              ..parent.createSync(recursive: true)
              ..writeAsStringSync('<plist/>');
        final missingLinkedBundlePath = p.join(
          releaseDir,
          'DepPkg_DepTarget.bundle',
        );
        Directory(p.join(releaseDir, 'Modules')).createSync(recursive: true);
        final moduleMap =
            File(
                p.join(
                  workspace.scratch,
                  'checkouts',
                  'c-dep',
                  'include',
                  'module.modulemap',
                ),
              )
              ..parent.createSync(recursive: true)
              ..writeAsStringSync('module CDep {}\n');

        File(
          p.join(workspace.scratch, 'workspace-state.json'),
        ).writeAsStringSync(
          jsonEncode({
            'object': {
              'dependencies': [
                {
                  'packageRef': {'identity': 'my-app-pkg'},
                  'subpath': 'my-app-pkg',
                },
                {
                  'packageRef': {'identity': 'c-dep'},
                  'subpath': 'c-dep',
                },
              ],
            },
          }),
        );
        File(p.join(workspace.scratch, 'release.yaml')).writeAsStringSync('''
commands:
  "C.PackageStructure":
    tool: package-structure-tool
    inputs: ${jsonEncode([p.join(workspace.scratch, 'checkouts', 'c-dep', 'Package.swift'), p.join(packageDir, 'Package.swift'), '${p.join(packageDir, 'Sources')}${p.separator}'])}
    outputs: ["<PackageStructure>"]
  "C.CompileApp":
    tool: shell
    args: ${jsonEncode(['swiftc', '-target', 'arm64-apple-ios17.0', '-fmodule-map-file=${moduleMap.path}'])}
  "C.CopyDepRes":
    tool: copy-tool
    inputs: ${jsonEncode([depResourceSource.path])}
    outputs: ${jsonEncode([p.join(missingLinkedBundlePath, 'Info.plist')])}
  "C.CustomExe":
    tool: shell
    inputs: ${jsonEncode([p.join(releaseDir, 'AppTarget.build', 'main.swift.o'), p.join(releaseDir, 'DepTarget.build', 'Dep.swift.o')])}
    outputs: ${jsonEncode([exePath])}
''');

        final result = await builder.assembleExecutable(
          workspace: workspace,
          productName: 'MyAppProduct',
          executableName: 'CustomExe',
          deploymentTarget: target,
          configuration: SwiftPmBuildConfiguration.release,
          packageIdentities: const {'myapppkg': 'com.example.myapp'},
        );

        expect(result.executablePath, p.absolute(exePath));
        expect(result.dylibPaths, [p.absolute(siblingDylibPath)]);
        expect(
          utf8.decode(
            File(siblingDylibPath).readAsBytesSync(),
            allowMalformed: true,
          ),
          contains('@rpath/Helper.framework/Helper'),
        );
        expect(
          utf8.decode(File(exePath).readAsBytesSync(), allowMalformed: true),
          contains('@rpath/Helper.framework/Helper'),
        );
        expect(result.frameworkPaths, [p.absolute(dynamicFwDir.path)]);
        expect(
          result.frameworkPaths,
          isNot(contains(p.absolute(staticFwDir.path))),
        );
        expect(
          result.resourceBundlePaths,
          unorderedEquals([
            p.absolute(appBundle.path),
            p.absolute(missingLinkedBundlePath),
          ]),
        );
        final rootBundle = result.resourceBundles.singleWhere(
          (bundle) => bundle.bundlePath == p.absolute(appBundle.path),
        );
        expect(rootBundle.packageIdentity, 'com.example.myapp');
        expect(rootBundle.copyRules, ['Assets']);
        expect(rootBundle.minimumOsVersion, '17.0');
        expect(result.modulesPath, p.absolute(p.join(releaseDir, 'Modules')));
        expect(result.moduleMapFiles, [p.absolute(moduleMap.path)]);
      },
    );
  });

  test('parseSwiftPmRootPackageManifest ignores checkouts/<pkg>/Package.swift '
      'before root Package.swift', () {
    const posixManifest = '''
commands:
  "C.PackageStructure":
    tool: package-structure-tool
    inputs: ["/tmp/scratch/checkouts/some-dep/Package.swift", "/tmp/MyApp/Package.swift", "/tmp/MyApp/Sources/"]
    outputs: ["<PackageStructure>"]
''';
    expect(
      parseSwiftPmRootPackageManifest(posixManifest, p.posix),
      '/tmp/MyApp/Package.swift',
    );

    const windowsManifest = r'''
commands:
  "C.PackageStructure":
    tool: package-structure-tool
    inputs: ["C:\\scratch\\checkouts\\some-dep\\Package.swift", "C:\\MyApp\\Package.swift"]
    outputs: ["<PackageStructure>"]
''';
    expect(
      parseSwiftPmRootPackageManifest(windowsManifest, p.windows),
      r'C:\MyApp\Package.swift',
    );
  });

  test(
    'MachODylibRewriter rewrites LC_LOAD_DYLIB entries carrying Windows backslashes',
    () {
      final exeBytes = testMachOBinary(
        loads: [
          '/usr/lib/libSystem.B.dylib',
          r'C:\Users\runner\scratch\arm64-apple-ios\release\libHelper.dylib',
        ],
      );
      final changed = MachODylibRewriter.rewriteBytes(
        exeBytes,
        dylibName: 'CustomExe',
        producedDylibNames: const {'libHelper.dylib'},
        producedInstallNames: const {
          'libHelper.dylib': '@rpath/Helper.framework/Helper',
        },
      );
      expect(changed, isTrue);
      final decoded = utf8.decode(exeBytes, allowMalformed: true);
      expect(decoded, contains('@rpath/Helper.framework/Helper'));
      expect(decoded, isNot(contains(r'C:\Users\runner')));
    },
  );

  test('buildExecutable honors allowModuleWarmup: false and passes release & '
      'executable flags cleanly', () async {
    final tmp = Directory.systemTemp.createTempSync('swiftpm_warmup_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final innerHost = detectPlatformHost();
    final sdkBundle = await _createMinimalSdkBundle(tmp.path);
    final fakeBin = Directory(p.join(tmp.path, 'bin'))..createSync();
    for (final tool in [
      'swift',
      'swift-package',
      'swift-build',
      'swiftc',
      'clang',
      'clang++',
      'llvm-ar',
      'ar',
      'ld64.lld',
      'git',
    ]) {
      final path = p.join(fakeBin.path, innerHost.paths.executableName(tool));
      File(path).writeAsStringSync('#!/bin/sh\nexit 0\n');
      innerHost.fileSystem.makeExecutable(path);
    }
    final fakeMacro = File(p.join(tmp.path, 'fake-open-apple-macros'))
      ..writeAsStringSync('#!/bin/sh\nexit 0\n');
    innerHost.fileSystem.makeExecutable(fakeMacro.path);
    final macroBinDir = Directory(p.join(tmp.path, 'macro-bin'))..createSync();
    final macroServerPath = p.join(
      macroBinDir.path,
      innerHost.paths.executableName('OpenAppleMacrosServer'),
    );
    File(macroServerPath).writeAsStringSync('#!/bin/sh\nexit 0\n');
    innerHost.fileSystem.makeExecutable(macroServerPath);
    final clangResourceDir = Directory(p.join(tmp.path, 'clang-resource'))
      ..createSync(recursive: true);
    File(p.join(clangResourceDir.path, 'include', 'stdbool.h'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('#pragma once\n');

    final packageDir = Directory(p.join(tmp.path, 'UserAppPkg'))
      ..createSync(recursive: true);
    File(p.join(packageDir.path, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
  name: "UserAppPkg",
  platforms: [.iOS(.v17)],
  products: [.executable(name: "UserApp", targets: ["UserApp"])],
  targets: [.executableTarget(name: "UserApp", path: "Sources/UserApp")]
)
''');
    final mainSwift =
        File(p.join(packageDir.path, 'Sources', 'UserApp', 'main.swift'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('print("hi")\n');
    final packageFilesBefore = packageDir
        .listSync(recursive: true)
        .map((e) => p.relative(e.path, from: packageDir.path))
        .toSet();

    late RecordingHostProcesses recorder;
    final fakeProcesses = <FakeProcess>[];
    addTearDown(
      () => Future.wait(fakeProcesses.map((process) => process.dispose())),
    );
    FakeProcess track(FakeProcess process) {
      fakeProcesses.add(process);
      return process;
    }

    final existingPath = innerHost.environment.lookup(
      innerHost.environment.values,
      'PATH',
    );
    final env = innerHost.environment.overlay(innerHost.environment.values, {
      'PATH': innerHost.environment.joinPathList([
        fakeBin.path,
        if (existingPath != null && existingPath.isNotEmpty) existingPath,
      ]),
      'XCROSS_CACHE_DIR': p.join(tmp.path, 'cache'),
      'XCROSS_OPEN_APPLE_MACROS': fakeMacro.path,
    });
    late SwiftPmWorkspace workspace;
    const target = IosDeploymentTarget('17.0', platform: IPhoneBuildPlatform());
    final runtime = _createRecordingRuntime(
      windowsPolicy: true,
      innerHost: innerHost,
      sdkBundle: sdkBundle,
      fakeBinDir: fakeBin.path,
      environment: env,
      attachRecorder: (r) => recorder = r,
      wrapProcesses: (delegate) => RecordingHostProcesses(
        delegate,
        fakeBin.path,
        innerHost.paths,
        (executable, arguments, workingDirectory, environment) async {
          final tool = innerHost.paths.toolNameKey(
            p.basenameWithoutExtension(executable),
          );
          if (tool == 'clang' || tool == 'clang++' || tool == 'swiftc') {
            if (arguments.contains('-print-resource-dir')) {
              return track(
                FakeProcess(stdoutText: '${clangResourceDir.path}\n'),
              );
            }
            if (arguments.contains('-print-target-info')) {
              return track(
                FakeProcess(
                  stdoutText: jsonEncode({
                    'compilerVersion': '6.0',
                    'paths': {'runtimeResourcePath': tmp.path},
                  }),
                ),
              );
            }
            if (arguments.contains('--version')) {
              return track(FakeProcess(stdoutText: 'clang version 19.0.0\n'));
            }
            return track(FakeProcess());
          }
          final isSwiftDriver = tool == 'swift' || tool == 'swift-build';
          if (isSwiftDriver && arguments.contains('--show-bin-path')) {
            return track(FakeProcess(stdoutText: '${macroBinDir.path}\n'));
          }
          if (tool == 'swift-package' ||
              (tool == 'swift' && arguments.contains('package'))) {
            return track(
              FakeProcess(
                stdoutText: jsonEncode({
                  'name': 'UserAppPkg',
                  'platforms': [
                    {'platformName': 'ios', 'version': '17.0'},
                  ],
                  'products': [
                    {
                      'name': 'UserApp',
                      'targets': ['UserApp'],
                      'type': {'executable': null},
                    },
                  ],
                  'targets': [
                    {
                      'name': 'UserApp',
                      'type': 'executable',
                      'path': 'Sources/UserApp',
                      'dependencies': <Object>[],
                      'resources': <Object>[],
                    },
                  ],
                }),
              ),
            );
          }
          if (isSwiftDriver &&
              arguments.contains('UserApp') &&
              arguments.contains('--product') &&
              !arguments.contains('--target')) {
            final platforms = innerHost.environment
                .splitPathList(environment!['XCODE_EXTRA_PLATFORM_FOLDERS']!)
                .first;
            expect(p.basename(platforms), 'Platforms');
            expect(p.isWithin(sdkBundle, platforms), isFalse);
            final projected = p.join(
              platforms,
              'iPhoneOS.platform',
              'Developer',
              'SDKs',
              'iPhoneOS.sdk',
            );
            final settings =
                jsonDecode(
                      File(
                        p.join(projected, 'SDKSettings.json'),
                      ).readAsStringSync(),
                    )
                    as Map<String, dynamic>;
            for (final section in ['DefaultProperties', 'CustomProperties']) {
              final properties = settings[section] as Map<String, dynamic>;
              expect(properties['ENABLE_ON_DEMAND_RESOURCES'], 'NO');
              expect(
                properties['ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS'],
                'NO',
              );
              for (final (setting, tool) in const [
                ('IBC_EXEC', 'xcross-ibtool'),
                ('ASSETCATALOG_EXEC', 'xcross-actool'),
              ]) {
                final adapter = p.join(
                  p.dirname(platforms),
                  innerHost.paths.executableName(tool),
                );
                expect(File(adapter).existsSync(), isTrue, reason: adapter);
                expect(properties[setting], adapter.replaceAll(r'\', '/'));
              }
            }
            expect(arguments, isNot(contains('--swift-sdk')));
            expect(
              arguments,
              containsAllInOrder([
                '--triple',
                'arm64-apple-ios17.0',
                '--sdk',
                projected,
              ]),
            );
            final releaseDir = p.join(
              workspace.scratch,
              'out',
              'Products',
              'Release-iphoneos',
            );
            Directory(releaseDir).createSync(recursive: true);
            File(
              p.join(releaseDir, 'UserApp'),
            ).writeAsBytesSync(testMachOBinary());
          }
          return track(FakeProcess());
        },
      ),
    );
    final builder = SwiftPmPackageBuilder(runtime);
    workspace = builder.workspaceFor(tmp.path, environment: env);

    final result = await builder.buildExecutable(
      workspace: workspace,
      packageDir: packageDir.path,
      productName: 'UserApp',
      deploymentTarget: target,
      configuration: SwiftPmBuildConfiguration.release,
      allowModuleWarmup: false,
      extraLinkerArguments: const ['-application_extension'],
    );

    expect(
      result.executablePath,
      p.absolute(
        p.join(
          workspace.scratch,
          'out',
          'Products',
          'Release-iphoneos',
          'UserApp',
        ),
      ),
    );
    expect(mainSwift.existsSync(), isTrue);
    // Source tree must remain completely untouched when allowModuleWarmup is false.
    final packageFilesAfter = packageDir
        .listSync(recursive: true)
        .map((e) => p.relative(e.path, from: packageDir.path))
        .toSet();
    expect(packageFilesAfter, packageFilesBefore);
    expect(
      Directory(p.join(workspace.scratch, 'XcrossModuleWarmup')).existsSync(),
      isFalse,
    );

    final swiftBuildInvocations = recorder.invocations.where((call) {
      final tool = innerHost.paths.toolNameKey(
        p.basenameWithoutExtension(call.executable),
      );
      return call.arguments.contains('--package-path') &&
          call.arguments.contains(packageDir.path) &&
          (tool == 'swift-build' ||
              (tool == 'swift' && call.arguments.contains('build')));
    });
    expect(swiftBuildInvocations, isNotEmpty);
    expect(
      swiftBuildInvocations.any(
        (call) => call.arguments.contains('XcrossModuleWarmup'),
      ),
      isFalse,
    );
    expect(
      recorder.invocations.expand((call) => call.arguments),
      isNot(contains('__xcross_plan_only__')),
    );
    final mainBuildCall = swiftBuildInvocations.singleWhere(
      (call) => call.arguments.contains('--product'),
    );
    expect(
      mainBuildCall.arguments,
      containsAllInOrder(['--build-system', 'swiftbuild']),
    );
    expect(
      mainBuildCall.arguments,
      containsAllInOrder(['--configuration', 'release']),
    );
    expect(
      mainBuildCall.arguments,
      containsAllInOrder(['--product', 'UserApp']),
    );
    expect(
      mainBuildCall.arguments,
      containsAllInOrder([
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '-application_extension',
      ]),
    );
    expect(
      mainBuildCall.arguments,
      containsAllInOrder([
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '-rpath',
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '@executable_path/Frameworks',
      ]),
    );

    // Enabling allowModuleWarmup on the same Windows host policy runs warmup
    // and strips --product when building XcrossModuleWarmup.
    recorder.invocations.clear();
    Directory(
      p.join(packageDir.path, 'Sources', 'XcrossModuleWarmup'),
    ).createSync(recursive: true);
    await builder.buildExecutable(
      workspace: workspace,
      packageDir: packageDir.path,
      productName: 'UserApp',
      deploymentTarget: target,
      configuration: SwiftPmBuildConfiguration.release,
    );
    expect(
      File(
        p.join(
          packageDir.path,
          'Sources',
          'XcrossModuleWarmup',
          'Warmup.swift',
        ),
      ).existsSync(),
      isTrue,
    );
    final warmupCall = recorder.invocations.firstWhere(
      (call) =>
          call.arguments.contains(packageDir.path) &&
          call.arguments.contains('XcrossModuleWarmup'),
    );
    expect(warmupCall.arguments, isNot(contains('--product')));
    expect(
      warmupCall.arguments,
      containsAllInOrder(['--configuration', 'release']),
    );
  });

  test(
    'buildExecutable emits Darwin -arch, -platform_version, and compiler-rt '
    'for device and simulator while keeping library dylib builds unchanged',
    () async {
      for (final scenario in [
        (
          label: 'device',
          deployment: const IosDeploymentTarget(
            '17.0',
            platform: IPhoneBuildPlatform(),
          ),
          targetPolicy: (PlatformHostInterface host) =>
              IPhoneSwiftPmTarget<PlatformHostInterface>(IPhoneTarget(host)),
          expectedRt: 'libclang_rt.ios.a',
          expectedLinkerPlatform: 'ios',
          expectedTriple: 'arm64-apple-ios',
        ),
        (
          label: 'simulator',
          deployment: const IosDeploymentTarget(
            '18.0',
            platform: SimulatorBuildPlatform(),
          ),
          targetPolicy: (PlatformHostInterface host) =>
              SimulatorSwiftPmTarget<PlatformHostInterface>(
                SimulatorTarget(host),
              ),
          expectedRt: 'libclang_rt.iossim.a',
          expectedLinkerPlatform: 'ios-simulator',
          expectedTriple: 'arm64-apple-ios-simulator',
        ),
      ]) {
        final fixture = await _createExecutableDriverFixture(
          createCompilerRt: true,
          sdkVersion: '26.5',
          targetPolicy: scenario.targetPolicy,
          targetTriple: scenario.expectedTriple,
          productName: 'SampleApp',
        );
        final workspace = fixture.builder.workspaceFor(
          fixture.tmp.path,
          environment: fixture.env,
        );
        fixture.attachWorkspace(workspace);

        await fixture.builder.buildExecutable(
          workspace: workspace,
          packageDir: fixture.packageDir.path,
          productName: 'SampleApp',
          deploymentTarget: scenario.deployment,
          configuration: SwiftPmBuildConfiguration.release,
          allowModuleWarmup: false,
        );

        final planRecordCall = fixture.recorder.invocations.firstWhere(
          (call) => call.arguments.contains('__xcross_plan_only__'),
        );
        expect(planRecordCall.arguments, isNot(contains('--product')));
        expect(
          planRecordCall.arguments,
          containsAllInOrder(['--swift-sdk', scenario.expectedTriple]),
        );
        expect(
          planRecordCall.arguments,
          containsAllInOrder([
            '--build-system',
            'native',
            '--configuration',
            'release',
            '--target',
            '__xcross_plan_only__',
          ]),
        );
        final execBuildCall = fixture.recorder.invocations.firstWhere(
          (call) =>
              call.arguments.contains('--package-path') &&
              call.arguments.contains('--product') &&
              call.arguments.contains('SampleApp'),
        );
        final expectedRtPath = p.join(
          fixture.sdkBundle,
          'Developer',
          'Toolchains',
          'XcodeDefault.xctoolchain',
          'usr',
          'lib',
          'clang',
          '21',
          'lib',
          'darwin',
          scenario.expectedRt,
        );
        expect(
          execBuildCall.arguments,
          containsAllInOrder([
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '-arch',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            'arm64',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '-platform_version',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            scenario.expectedLinkerPlatform,
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            scenario.deployment.version,
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '26.5',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            expectedRtPath,
          ]),
          reason: scenario.label,
        );
        expect(
          execBuildCall.arguments.join(' '),
          isNot(contains('-Xswiftc -Xlinker -Xswiftc -Xlinker')),
          reason: scenario.label,
        );

        // Library dylib builds (`builder.build`) keep their existing arguments.
        fixture.recorder.invocations.clear();
        await fixture.builder.build(
          workspace: workspace,
          packageDir: fixture.packageDir.path,
          productName: 'SampleLib',
          deploymentTarget: scenario.deployment,
          configuration: SwiftPmBuildConfiguration.release,
          allowModuleWarmup: false,
        );
        final libBuildCall = fixture.recorder.invocations.firstWhere(
          (call) =>
              call.arguments.contains('--package-path') &&
              call.arguments.contains('--build-system') &&
              !call.arguments.contains('--target'),
        );
        expect(
          libBuildCall.arguments,
          isNot(contains('-platform_version')),
          reason: scenario.label,
        );
        expect(
          libBuildCall.arguments,
          isNot(contains(expectedRtPath)),
          reason: scenario.label,
        );
      }
    },
  );

  test(
    'buildExecutable with allowModuleWarmup: false cleans up newly created '
    'Package.resolved on success and failure while preserving existing lockfiles',
    () async {
      const target = IosDeploymentTarget(
        '17.0',
        platform: IPhoneBuildPlatform(),
      );

      // 1) Missing beforehand + allowModuleWarmup: false -> created during resolve,
      //    available during swift build, and deleted in finally.
      var sawResolvedDuringBuild = false;
      final cleanFixture = await _createExecutableDriverFixture(
        createCompilerRt: true,
        sdkVersion: '26.5',
        targetTriple: 'arm64-apple-ios',
        productName: 'SampleApp',
        onResolve: (packageDir) {
          File(
            p.join(packageDir, 'Package.resolved'),
          ).writeAsStringSync('{"version":3}\n');
        },
        onMainBuild: (packageDir) {
          sawResolvedDuringBuild = File(
            p.join(packageDir, 'Package.resolved'),
          ).existsSync();
        },
      );
      final cleanWorkspace = cleanFixture.builder.workspaceFor(
        cleanFixture.tmp.path,
        environment: cleanFixture.env,
      );
      cleanFixture.attachWorkspace(cleanWorkspace);

      await cleanFixture.builder.buildExecutable(
        workspace: cleanWorkspace,
        packageDir: cleanFixture.packageDir.path,
        productName: 'SampleApp',
        deploymentTarget: target,
        configuration: SwiftPmBuildConfiguration.release,
        allowModuleWarmup: false,
      );
      expect(sawResolvedDuringBuild, isTrue);
      expect(
        File(
          p.join(cleanFixture.packageDir.path, 'Package.resolved'),
        ).existsSync(),
        isFalse,
      );

      // 2) Missing beforehand + allowModuleWarmup: false + build failure -> still deleted.
      final failingFixture = await _createExecutableDriverFixture(
        createCompilerRt: true,
        sdkVersion: '26.5',
        targetTriple: 'arm64-apple-ios',
        productName: 'SampleApp',
        onResolve: (packageDir) {
          File(
            p.join(packageDir, 'Package.resolved'),
          ).writeAsStringSync('{"version":3}\n');
        },
        mainBuildExitCode: 1,
      );
      final failingWorkspace = failingFixture.builder.workspaceFor(
        failingFixture.tmp.path,
        environment: failingFixture.env,
      );
      failingFixture.attachWorkspace(failingWorkspace);

      await expectLater(
        () => failingFixture.builder.buildExecutable(
          workspace: failingWorkspace,
          packageDir: failingFixture.packageDir.path,
          productName: 'SampleApp',
          deploymentTarget: target,
          configuration: SwiftPmBuildConfiguration.release,
          allowModuleWarmup: false,
        ),
        throwsA(anything),
      );
      expect(
        File(
          p.join(failingFixture.packageDir.path, 'Package.resolved'),
        ).existsSync(),
        isFalse,
      );

      // 3) Pre-existing Package.resolved + allowModuleWarmup: false -> preserved.
      final existingFixture = await _createExecutableDriverFixture(
        createCompilerRt: true,
        sdkVersion: '26.5',
        targetTriple: 'arm64-apple-ios',
        productName: 'SampleApp',
      );
      final existingResolved = File(
        p.join(existingFixture.packageDir.path, 'Package.resolved'),
      )..writeAsStringSync('{"pins":[{"identity":"kept"}]}\n');
      final existingWorkspace = existingFixture.builder.workspaceFor(
        existingFixture.tmp.path,
        environment: existingFixture.env,
      );
      existingFixture.attachWorkspace(existingWorkspace);

      await existingFixture.builder.buildExecutable(
        workspace: existingWorkspace,
        packageDir: existingFixture.packageDir.path,
        productName: 'SampleApp',
        deploymentTarget: target,
        configuration: SwiftPmBuildConfiguration.release,
        allowModuleWarmup: false,
      );
      expect(existingResolved.existsSync(), isTrue);
      expect(
        existingResolved.readAsStringSync(),
        '{"pins":[{"identity":"kept"}]}\n',
      );

      // 4) Missing beforehand + default allowModuleWarmup (true) -> kept.
      final warmupFixture = await _createExecutableDriverFixture(
        createCompilerRt: true,
        sdkVersion: '26.5',
        targetTriple: 'arm64-apple-ios',
        productName: 'SampleApp',
        onResolve: (packageDir) {
          File(
            p.join(packageDir, 'Package.resolved'),
          ).writeAsStringSync('{"version":3}\n');
        },
      );
      final warmupWorkspace = warmupFixture.builder.workspaceFor(
        warmupFixture.tmp.path,
        environment: warmupFixture.env,
      );
      warmupFixture.attachWorkspace(warmupWorkspace);
      Directory(
        p.join(warmupFixture.packageDir.path, 'Sources', 'XcrossModuleWarmup'),
      ).createSync(recursive: true);

      await warmupFixture.builder.buildExecutable(
        workspace: warmupWorkspace,
        packageDir: warmupFixture.packageDir.path,
        productName: 'SampleApp',
        deploymentTarget: target,
        configuration: SwiftPmBuildConfiguration.release,
      );
      expect(
        File(
          p.join(warmupFixture.packageDir.path, 'Package.resolved'),
        ).existsSync(),
        isTrue,
      );
    },
  );
}

Future<
  ({
    Directory tmp,
    String sdkBundle,
    Directory packageDir,
    Map<String, String> env,
    RecordingHostProcesses recorder,
    SwiftPmPackageBuilder<PlatformHostInterface> builder,
    void Function(SwiftPmWorkspace) attachWorkspace,
  })
>
_createExecutableDriverFixture({
  required String sdkVersion,
  required bool createCompilerRt,
  required String targetTriple,
  required String productName,
  SwiftPmTargetPolicy<PlatformHostInterface> Function(PlatformHostInterface)?
  targetPolicy,
  void Function(String packageDir)? onResolve,
  void Function(String packageDir)? onMainBuild,
  int mainBuildExitCode = 0,
}) async {
  final tmp = Directory.systemTemp.createTempSync('swiftpm_exec_driver_');
  addTearDown(() => tmp.deleteSync(recursive: true));

  final innerHost = detectPlatformHost();
  final sdkBundle = await _createMinimalSdkBundle(
    tmp.path,
    sdkVersion: sdkVersion,
    createCompilerRt: createCompilerRt,
  );
  final fakeBin = Directory(p.join(tmp.path, 'bin'))..createSync();
  for (final tool in [
    'swift',
    'swift-package',
    'swift-build',
    'swiftc',
    'clang',
    'clang++',
    'llvm-ar',
    'ar',
    'ld64.lld',
    'git',
  ]) {
    final path = p.join(fakeBin.path, innerHost.paths.executableName(tool));
    File(path).writeAsStringSync('#!/bin/sh\nexit 0\n');
    innerHost.fileSystem.makeExecutable(path);
  }
  final fakeMacro = File(p.join(tmp.path, 'fake-open-apple-macros'))
    ..writeAsStringSync('#!/bin/sh\nexit 0\n');
  innerHost.fileSystem.makeExecutable(fakeMacro.path);
  final macroBinDir = Directory(p.join(tmp.path, 'macro-bin'))..createSync();
  final macroServerPath = p.join(
    macroBinDir.path,
    innerHost.paths.executableName('OpenAppleMacrosServer'),
  );
  File(macroServerPath).writeAsStringSync('#!/bin/sh\nexit 0\n');
  innerHost.fileSystem.makeExecutable(macroServerPath);
  final clangResourceDir = Directory(p.join(tmp.path, 'clang-resource'))
    ..createSync(recursive: true);
  File(p.join(clangResourceDir.path, 'include', 'stdbool.h'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('#pragma once\n');

  final packageDir = Directory(p.join(tmp.path, '${productName}Pkg'))
    ..createSync(recursive: true);
  File(p.join(packageDir.path, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
  name: "${productName}Pkg",
  platforms: [.iOS(.v17)],
  products: [.executable(name: "$productName", targets: ["$productName"])],
  targets: [.executableTarget(name: "$productName", path: "Sources/$productName")]
)
''');
  File(p.join(packageDir.path, 'Sources', productName, 'main.swift'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('print("hi")\n');

  late RecordingHostProcesses recorder;
  final fakeProcesses = <FakeProcess>[];
  addTearDown(
    () => Future.wait(fakeProcesses.map((process) => process.dispose())),
  );
  FakeProcess track(FakeProcess process) {
    fakeProcesses.add(process);
    return process;
  }

  final existingPath = innerHost.environment.lookup(
    innerHost.environment.values,
    'PATH',
  );
  final env = innerHost.environment.overlay(innerHost.environment.values, {
    'PATH': innerHost.environment.joinPathList([
      fakeBin.path,
      if (existingPath != null && existingPath.isNotEmpty) existingPath,
    ]),
    'XCROSS_CACHE_DIR': p.join(tmp.path, 'cache'),
    'XCROSS_OPEN_APPLE_MACROS': fakeMacro.path,
  });

  SwiftPmWorkspace? workspace;
  final runtime = _createRecordingRuntime(
    windowsPolicy: false,
    backend: const NativeSwiftPmBackend(),
    innerHost: innerHost,
    sdkBundle: sdkBundle,
    fakeBinDir: fakeBin.path,
    environment: env,
    targetPolicy: targetPolicy,
    attachRecorder: (r) => recorder = r,
    wrapProcesses: (delegate) => RecordingHostProcesses(
      delegate,
      fakeBin.path,
      innerHost.paths,
      (executable, arguments, workingDirectory, environment) async {
        final tool = innerHost.paths.toolNameKey(
          p.basenameWithoutExtension(executable),
        );
        if (tool == 'clang' || tool == 'clang++' || tool == 'swiftc') {
          if (arguments.contains('-print-resource-dir')) {
            return track(FakeProcess(stdoutText: '${clangResourceDir.path}\n'));
          }
          if (arguments.contains('-print-target-info')) {
            return track(
              FakeProcess(
                stdoutText: jsonEncode({
                  'compilerVersion': '6.0',
                  'paths': {'runtimeResourcePath': tmp.path},
                }),
              ),
            );
          }
          if (arguments.contains('--version')) {
            return track(FakeProcess(stdoutText: 'clang version 19.0.0\n'));
          }
          return track(FakeProcess());
        }
        final isSwiftDriver = tool == 'swift' || tool == 'swift-build';
        if (isSwiftDriver && arguments.contains('--show-bin-path')) {
          return track(FakeProcess(stdoutText: '${macroBinDir.path}\n'));
        }
        if ((tool == 'swift-package' ||
                (tool == 'swift' && arguments.contains('package'))) &&
            arguments.contains('resolve')) {
          onResolve?.call(packageDir.path);
          return track(FakeProcess());
        }
        if (tool == 'swift-package' ||
            (tool == 'swift' && arguments.contains('package'))) {
          return track(
            FakeProcess(
              stdoutText: jsonEncode({
                'name': '${productName}Pkg',
                'platforms': [
                  {'platformName': 'ios', 'version': '17.0'},
                ],
                'products': [
                  {
                    'name': productName,
                    'targets': [productName],
                    'type': {'executable': null},
                  },
                ],
                'targets': [
                  {
                    'name': productName,
                    'type': 'executable',
                    'path': 'Sources/$productName',
                    'dependencies': <Object>[],
                    'resources': <Object>[],
                  },
                ],
              }),
            ),
          );
        }
        final activeWorkspace = workspace;
        if (activeWorkspace != null &&
            isSwiftDriver &&
            arguments.contains(packageDir.path) &&
            arguments.contains('--target')) {
          final releaseDir = p.join(
            activeWorkspace.scratch,
            targetTriple,
            'release',
          );
          Directory(releaseDir).createSync(recursive: true);
          File(p.join(releaseDir, 'description.json')).writeAsStringSync(
            jsonEncode({'swiftCommands': <String, Object>{}}),
          );
          File(
            p.join(activeWorkspace.scratch, 'release.yaml'),
          ).writeAsStringSync('client:\n  name: basic\n');
        }
        if (activeWorkspace != null &&
            isSwiftDriver &&
            arguments.contains(packageDir.path) &&
            !arguments.contains('--target')) {
          onMainBuild?.call(packageDir.path);
          if (mainBuildExitCode != 0) {
            return track(
              FakeProcess(
                stderrText: 'error: simulated build failure\n',
                code: mainBuildExitCode,
              ),
            );
          }
          final releaseDir = p.join(
            activeWorkspace.scratch,
            targetTriple,
            'release',
          );
          Directory(releaseDir).createSync(recursive: true);
          File(
            p.join(releaseDir, productName),
          ).writeAsBytesSync(testMachOBinary());
          File(
            p.join(releaseDir, 'libSampleLib.dylib'),
          ).writeAsBytesSync(testMachOBinary(fileType: _mhDylib));
          File(
            p.join(activeWorkspace.scratch, 'release.yaml'),
          ).writeAsStringSync('client:\n  name: basic\n');
        }
        return track(FakeProcess());
      },
    ),
  );

  return (
    tmp: tmp,
    sdkBundle: sdkBundle,
    packageDir: packageDir,
    env: env,
    recorder: recorder,
    builder: SwiftPmPackageBuilder(runtime),
    attachWorkspace: (SwiftPmWorkspace ws) => workspace = ws,
  );
}
