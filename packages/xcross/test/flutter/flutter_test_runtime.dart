// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/host/linux/linux_darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/swiftpm/swiftpm_checkout.dart';
import 'package:xcross/src/composition/swiftpm/swiftpm_foundation.dart';
import 'package:xcross/src/host/linux/flutter/native_host_tools.dart';
import 'package:xcross/src/host/linux/swiftpm/host_build_services.dart';
import 'package:xcross/src/host/linux/swiftpm/swiftpm_host_policy.dart';
import 'package:xcross/src/host/shared/flutter/apple_tool_shim_renderer_posix.dart';
import 'package:xcross/src/host/shared/flutter/flutter_sdk_host_policy.dart';
import 'package:xcross/src/host/shared/flutter/posix_flutter_sdk_policy.dart';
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
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugin_package.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/artifact_publication_coordinator.dart';
import 'package:xcross/src/shared/swiftpm/artifact_transport.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/checkout_manifest_normalizer.dart';
import 'package:xcross/src/shared/swiftpm/librarian_resolver.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';
import 'package:xcross/src/target/iphone/flutter/iphone_flutter_target.dart';
import 'package:xcross/src/target/shared/flutter/flutter_target_build_policy.dart';
import 'package:xcross/src/target/simulator/flutter/simulator_flutter_target.dart';

import 'flutter_test_log.dart';

@internal
FlutterBuildRuntime<LinuxHost> testIPhoneRuntime({
  FlutterSdkHostPolicy<LinuxHost>? sdkHostPolicy,
  FlutterResolutionConfiguration resolution =
      const FlutterResolutionConfiguration(executable: '/xcross'),
  Map<String, String> environment = const {},
  List<String>? llvmToolDirectories,
  Log? log,
  IosAotCompilerLocator? aotCompilers,
  SwiftPmBackend backend = const SwiftBuildBackend(),
  CommandLineSpiller? commandLineSpiller,
}) {
  final host = LinuxHost(
    architecture: 'arm64',
    environment: environment,
    currentDirectory: Directory.current.path,
    temporaryDirectory: Directory.systemTemp.path,
  );
  return testFlutterRuntime(
    IPhoneFlutterTarget(IPhoneTarget(host)),
    backend: backend,
    resolution: resolution,
    sdkHostPolicy: sdkHostPolicy,
    llvmToolDirectories: llvmToolDirectories,
    log: log,
    aotCompilers: aotCompilers,
    commandLineSpiller: commandLineSpiller,
  );
}

@internal
FlutterBuildRuntime<LinuxHost> testSimulatorRuntime({
  FlutterResolutionConfiguration resolution =
      const FlutterResolutionConfiguration(executable: '/xcross'),
  SwiftPmBackend backend = const SwiftBuildBackend(),
  CommandLineSpiller? commandLineSpiller,
}) {
  final host = LinuxHost(
    architecture: 'arm64',
    currentDirectory: Directory.current.path,
    temporaryDirectory: Directory.systemTemp.path,
  );
  return testFlutterRuntime(
    SimulatorFlutterTarget(SimulatorTarget(host)),
    backend: backend,
    resolution: resolution,
    commandLineSpiller: commandLineSpiller,
  );
}

@internal
FlutterBuildRuntime<LinuxHost> testFlutterRuntime(
  FlutterTargetBuildPolicy<LinuxHost> policy, {
  FlutterSdkHostPolicy<LinuxHost>? sdkHostPolicy,
  FlutterResolutionConfiguration resolution =
      const FlutterResolutionConfiguration(executable: '/xcross'),
  List<String>? llvmToolDirectories,
  Log? log,
  IosAotCompilerLocator? aotCompilers,
  SwiftPmBackend backend = const SwiftBuildBackend(),
  CommandLineSpiller? commandLineSpiller,
}) {
  final host = policy.target.host;
  final runner = ProcessRunner(
    host,
    log: log ?? testFlutterLog(),
    stdinStream: const Stream<List<int>>.empty(),
    stdoutSink: stdout,
    stderrSink: stderr,
  );
  final repository = DarwinSdkRepository(host, log: runner.log);
  final toolchain = DarwinToolchainResolver(
    runner,
    llvmToolDirectories == null
        ? LinuxDarwinToolchainLocations(host)
        : FixedLlvmToolLocations(llvmToolDirectories),
  );
  final hostTools = LinuxNativeHostTools(host, runner);
  final renderer = PosixAppleToolShimRenderer(host);
  final tools = AppleToolShimResolver(
    policy.target,
    runner,
    repository,
    toolchain,
    hostTools: hostTools,
    executable: resolution.executable,
  );
  final artifactFileSystem = PosixSwiftPmArtifactFileSystem(host);
  const hostPolicy = LinuxSwiftPmHostPolicy();
  const sdkIdentity = TestSwiftPmSdkIdentity();
  const transport = HttpSwiftPmArchiveTransport(createClient: HttpClient.new);
  final copyPolicy = PosixSwiftPmArtifactCopyPolicy(artifactFileSystem);
  final publicationCoordinator = SwiftPmPublicationCoordinator(
    locks: FileSwiftPmPublicationLockProvider(artifactFileSystem),
    pathKey: host.paths.pathKey,
  );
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
  final librarianResolver = SwiftPmLibrarianResolver(
    runner: runner,
    filesystem: parts.filesystem,
    lookup: DarwinSwiftPmLlvmToolLookup(toolchain),
  );
  final hostBuildServices = LinuxSwiftPmHostBuildServices(
    target: policy.target,
    filesystem: parts.filesystem,
    sdkIdentity: sdkIdentity,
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
    sdkIdentity: sdkIdentity,
    publicationCoordinator: publicationCoordinator,
    transport: transport,
    copyPolicy: copyPolicy,
    checkoutAttributes: attributes,
    filesystem: parts.filesystem,
  );
  final plugins = GeneratedPluginsPackage(
    policy,
    createHttpClient: http.Client.new,
    runner: runner,
    sdkRepository: repository,
    toolchain: toolchain,
    tools: tools,
    hostPolicy: hostPolicy,
    artifactFileSystem: artifactFileSystem,
    transport: transport,
    copyPolicy: copyPolicy,
    publicationCoordinator: publicationCoordinator,
    sdkIdentity: sdkIdentity,
    foundation: foundation,
    gatePlatform: PosixSwiftPmGatePlatform(fileSystem: artifactFileSystem),
    checkout: checkout,
    checkoutAttributes: attributes,
    checkoutManifestNormalizer: normalizer,
    buildExecution: PosixSwiftPmBuildExecution(runner: runner),
    dependencyPreparation: PosixSwiftPmDependencyPreparation<LinuxHost>(
      runner: runner,
      processPolicy: foundation.processPolicy,
      networkRetry: foundation.networkRetry,
    ),
  );
  return FlutterBuildRuntime(
    policy: policy,
    runner: runner,
    sdkRepository: repository,
    toolchain: toolchain,
    hostTools: hostTools,
    toolShimRenderer: renderer,
    sdkHostPolicy: sdkHostPolicy ?? PosixFlutterSdkPolicy(),
    plugins: plugins,
    downloader: Downloader(createClient: HttpClient.new, log: runner.log),
    resolution: resolution,
    commandLineSpiller:
        commandLineSpiller ?? const PassthroughCommandLineSpiller(),
    aotCompilers: aotCompilers,
  );
}

@internal
final class FixedLlvmToolLocations
    implements DarwinToolchainLocationsInterface {
  const FixedLlvmToolLocations(this.directories);
  final List<String> directories;
  @override
  List<String> llvmToolDirectories() => directories;
  @override
  String get linkerInstallationHint => '';
  @override
  String get clangInstallationHint => '';
}

@internal
final class TestSwiftPmSdkIdentity implements SwiftPmSdkIdentity {
  const TestSwiftPmSdkIdentity();
  @override
  String get platformIdentity => 'test-linux-arm64';
  @override
  Future<Map<String, Object>> hostToolchainIdentity() async => const {};
  @override
  Future<Map<String, Object>> sdkBuildIdentity(String sdkRoot) async =>
      const {};
  @override
  Future<String?> hostToolchainMismatch(String sdkRoot) async => null;
  @override
  String mismatchGuidance(String? detail) => detail ?? '';
  @override
  Future<Map<String, Object>> swiftPmBuildToolchainIdentity({
    required String cCompilerPath,
    required String cxxCompilerPath,
    required String linkerPath,
    required String librarianPath,
  }) async => const {};
}
