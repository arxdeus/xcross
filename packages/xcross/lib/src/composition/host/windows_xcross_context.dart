// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:ffi';
import 'dart:io';

import 'package:apple_developer_kit/composition/apple_host.dart';
import 'package:cli_kit/host/windows/windows_privileges.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/http/local_http.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/host/windows/windows_device_host.dart';
import 'package:dart_mobile_device/shared/console/device_console.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/host/windows/windows_darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/composition/flutter/host_flutter_feature_services.dart';
import 'package:xcross/src/composition/flutter/ios_gen_snapshot.dart';
import 'package:xcross/src/composition/host_operations.dart';
import 'package:xcross/src/composition/swiftpm/swiftpm_checkout.dart';
import 'package:xcross/src/composition/swiftpm/windows_swiftpm_services.dart';
import 'package:xcross/src/composition/xcross_application.dart';
import 'package:xcross/src/composition/xcross_host_context.dart';
import 'package:xcross/src/host/shared/swiftpm/artifact_publication_lock.dart';
import 'package:xcross/src/host/windows/config/windows_config_host.dart';
import 'package:xcross/src/host/windows/flutter/apple_tool_shim_renderer.dart';
import 'package:xcross/src/host/windows/flutter/native_host_tools.dart';
import 'package:xcross/src/host/windows/flutter/windows_flutter_sdk_policy.dart';
import 'package:xcross/src/host/windows/runtime/compose_host_provider.dart';
import 'package:xcross/src/host/windows/sdk/materialized_sdk_archive_links.dart';
import 'package:xcross/src/host/windows/swiftpm/artifact_copy_policy.dart';
import 'package:xcross/src/host/windows/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/host/windows/swiftpm/checkout_attributes.dart';
import 'package:xcross/src/host/windows/swiftpm/checkout_link_creator.dart';
import 'package:xcross/src/host/windows/swiftpm/checkout_link_policy.dart';
import 'package:xcross/src/host/windows/swiftpm/checkout_manifest_policy.dart';
import 'package:xcross/src/host/windows/swiftpm/swiftpm_host_policy.dart';
import 'package:xcross/src/host/windows/tools/windows_swiftpm_gate.dart';
import 'package:xcross/src/shared/cli/basic/sdk_install.dart';
import 'package:xcross/src/shared/cli/command_prompt.dart';
import 'package:xcross/src/shared/config/config_host.dart';
import 'package:xcross/src/shared/config/runtime_config.dart';
import 'package:xcross/src/shared/device/signing_http_client_factory.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
import 'package:xcross/src/shared/flutter/vm_service_connector.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/setup/host_operations.dart';
import 'package:xcross/src/shared/swiftpm/artifact_copy_policy.dart';
import 'package:xcross/src/shared/swiftpm/artifact_publication_coordinator.dart';
import 'package:xcross/src/shared/swiftpm/artifact_transport.dart';
import 'package:xcross/src/shared/swiftpm/checkout.dart';
import 'package:xcross/src/shared/swiftpm/checkout_manifest_normalizer.dart';
import 'package:xcross/src/shared/swiftpm/manifest_compiler.dart';
import 'package:xcross/src/shared/swiftpm/sdk_install_identity.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_binary_artifact_preparer.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_binary_artifact_store.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_binary_target.dart';
import 'package:xcross/src/shared/tool/tool_alias_operation.dart';
import 'package:xcross/src/shared/tools/swiftpm_gate_operation.dart';
import 'package:xcross/src/shared/update/release_lookup.dart';
import 'package:xcross/src/shared/xcrun/cross_xcrun.dart';
import 'package:xcross/src/shared/xcrun/xcrun_operation.dart';
import 'package:xcross/src/target/iphone/sdk/iphone_sdk_metadata_platform.dart';
import 'package:xcross/src/target/iphone/swiftpm/iphone_swiftpm_target.dart';
import 'package:xcross/src/target/shared/swiftpm/swiftpm_target_policy.dart';
import 'package:xcross/src/target/simulator/sdk/simulator_sdk_metadata_platform.dart';
import 'package:xcross/src/target/simulator/swiftpm/simulator_swiftpm_target.dart';

@internal
final class WindowsXcrossHostContext
    extends XcrossHostContext<WindowsHostInterface> {
  WindowsXcrossHostContext(
    this.host, {
    required this.releaseLookup,
    required this.outputHasTerminal,
    required this.createHttpClient,
    required this.abi,
    required this.commandPrompt,
    required this.executable,
    required this.log,
    required this.stdinStream,
    required this.stdoutSink,
    required this.stderrSink,
    required this.downloader,
    required this.deviceConsole,
    required this.deviceSockets,
    required this.signingHttpClients,
    required this.createAppleHttpClient,
    required this.createLocalHttpClient,
    required this.vmOutput,
    this.processorCount = 1,
    this.hostname = 'xcross',
    this.localeName = 'en_US',
  });
  @override
  final WindowsHostInterface host;
  @override
  final Abi abi;
  @override
  final Log log;
  @override
  final Stream<List<int>> stdinStream;
  @override
  final IOSink stdoutSink;
  @override
  final IOSink stderrSink;
  @override
  final int processorCount;
  @override
  final Downloader downloader;
  @override
  final DeviceConsole deviceConsole;
  @override
  final DeviceSockets deviceSockets;
  @override
  final SigningHttpClientFactory signingHttpClients;
  @override
  @override
  final ReleaseLookup releaseLookup;
  @override
  final bool outputHasTerminal;
  @override
  final http.Client Function() createHttpClient;
  @override
  final CommandPrompt commandPrompt;
  @override
  final http.Client Function() createAppleHttpClient;
  @override
  final HttpClient Function() createLocalHttpClient;
  @override
  final VmServiceOutput vmOutput;
  @override
  final String executable;
  @override
  final String hostname;
  @override
  final String localeName;
  @override
  ConfigHostInterface get configPolicy => const WindowsConfigHost();
  @override
  DarwinToolchainLocationsInterface get toolchainLocations =>
      WindowsDarwinToolchainLocations(host);
  @override
  SwiftPmGateOperation get swiftPmGate => WindowsSwiftPmGate(this);

  @override
  XcrunOperation get xcrun => CrossXcrunOperation(
    this,
    host: host,
    executable: executable,
    output: stdoutSink,
    errors: stderrSink,
  );

  @override
  SwiftPmManifestCompiler manifestCompiler(
    ProcessRunner<WindowsHostInterface> runner,
    ToolAliasRun run, {
    void Function(String line)? log,
  }) {
    final artifactFileSystem = WindowsSwiftPmArtifactFileSystem(host, runner);
    final parts = SwiftPmCheckoutAssemblyParts<WindowsHostInterface>.prepare(
      runner: runner,
      fileSystem: artifactFileSystem,
    );
    return SwiftPmManifestCompiler(
      fileSystem: artifactFileSystem,
      policy: WindowsSwiftPmVendoredManifestPolicy(
        sourceNormalizer: parts.sourceNormalizer,
        sourceFallback: parts.sourceFallback,
      ),
      sourceNormalizer: parts.sourceNormalizer,
      run: run,
      storeBinaryTarget: (target, configuration) =>
          _storeBinaryTarget(runner, artifactFileSystem, target, configuration),
      log: log,
    );
  }

  Future<String> _storeBinaryTarget(
    ProcessRunner<WindowsHostInterface> runner,
    WindowsSwiftPmArtifactFileSystem artifactFileSystem,
    SwiftPmRemoteBinaryTarget target,
    SwiftPmManifestCompilerConfiguration configuration,
  ) async {
    final directory = configuration.binaryArtifactDirectory!;
    final policies = <SwiftPmTargetPolicy<WindowsHostInterface>>[
      IPhoneSwiftPmTarget(IPhoneTarget(host)),
      SimulatorSwiftPmTarget(SimulatorTarget(host)),
    ];
    final preparer = SwiftPmBinaryArtifactPreparer(
      policy: policies.singleWhere(
        (policy) => policy.binaryArtifactDirectory == directory,
      ),
      transport: HttpSwiftPmArchiveTransport(
        createClient: LocalHttp(
          host,
          createClient: createLocalHttpClient,
        ).client,
      ),
      copyPolicy: WindowsSwiftPmArtifactCopyPolicy(
        fileSystem: artifactFileSystem,
        startProcess: (executable, arguments) async =>
            RunnerBinaryCopyProcess(await runner.start(executable, arguments)),
      ),
      store: SwiftPmBinaryArtifactStore(
        p.join(configuration.cacheRoot, 'swiftpm', directory),
        host: host,
        publicationCoordinator: SwiftPmPublicationCoordinator(
          locks: FileSwiftPmPublicationLockProvider(artifactFileSystem),
          pathKey: host.paths.pathKey,
        ),
        fileSystem: artifactFileSystem,
      ),
    );
    final prepared = await preparer.prepare(target);
    return prepared.entry.artifactPath;
  }

  @override
  XcrossApplication<WindowsHostInterface> bind(
    XcrossRuntimeConfig config,
    ProcessRunner<WindowsHostInterface> runner,
    DarwinSdkRepository<WindowsHostInterface> repository,
    DarwinToolchainResolver<WindowsHostInterface> toolchain,
  ) {
    final localHttp = LocalHttp(host, createClient: createLocalHttpClient);
    final vmConnector = LocalVmServiceConnector(localHttp);
    final resolvedExecutable = config.roots?.xcross ?? executable;
    final pymd = _createPymd(runner, localHttp, resolvedExecutable);
    final operations = windowsHostOperations(
      host,
      runner,
      WindowsPrivileges(runner),
    );
    final installer = _createSdkInstall(runner, repository, operations);
    final resolution = flutterResolution(config);
    final flutter = _createFlutterServices(
      runner: runner,
      repository: repository,
      toolchain: toolchain,
      localHttp: localHttp,
      installer: installer,
      operations: operations,
      resolution: resolution,
      config: config,
    );
    final runtime = _createRuntime(
      config: config,
      runner: runner,
      repository: repository,
      toolchain: toolchain,
      flutter: flutter,
      resolvedExecutable: resolvedExecutable,
      operations: operations,
      localHttp: localHttp,
      vmConnector: vmConnector,
      installer: installer,
    );
    return XcrossApplication(
      runtime: runtime,
      pymd: pymd,
      sockets: deviceSockets,
    );
  }

  Pymd _createPymd(
    ProcessRunner<WindowsHostInterface> runner,
    LocalHttp<WindowsHostInterface> localHttp,
    String resolvedExecutable,
  ) {
    return Pymd(
      installHint: pymobiledevice3InstallHint,
      localHttp: localHttp,
      console: deviceConsole,
      runner,
      privileges: WindowsPrivileges(runner),
      hostPolicy: WindowsDeviceHost(runner),
      hostname: hostname,
      executable: resolvedExecutable,
      pairingHome: pairingHome(runner),
    );
  }

  SdkInstall<WindowsHostInterface> _createSdkInstall(
    ProcessRunner<WindowsHostInterface> runner,
    DarwinSdkRepository<WindowsHostInterface> repository,
    HostOperations operations,
  ) {
    return SdkInstall(
      runner,
      repository,
      links: MaterializedSdkArchiveLinks(host),
      swiftToolchain: operations.swiftToolchain,
      swiftBuildTools: const ['swift-package', 'swift-build', 'swiftc'],
      metadataPlatforms: [
        const IPhoneSdkMetadataPlatform<WindowsHostInterface>(),
        const SimulatorSdkMetadataPlatform<WindowsHostInterface>(),
      ],
    );
  }

  HostFlutterFeatureServices<WindowsHostInterface> _createFlutterServices({
    required ProcessRunner<WindowsHostInterface> runner,
    required DarwinSdkRepository<WindowsHostInterface> repository,
    required DarwinToolchainResolver<WindowsHostInterface> toolchain,
    required LocalHttp<WindowsHostInterface> localHttp,
    required SdkInstall<WindowsHostInterface> installer,
    required HostOperations operations,
    required FlutterResolutionConfiguration resolution,
    required XcrossRuntimeConfig config,
  }) {
    final artifactFileSystem = WindowsSwiftPmArtifactFileSystem(host, runner);
    final publicationCoordinator = SwiftPmPublicationCoordinator(
      locks: FileSwiftPmPublicationLockProvider(artifactFileSystem),
      pathKey: host.paths.pathKey,
    );
    final transport = HttpSwiftPmArchiveTransport(
      createClient: localHttp.client,
    );
    final copyPolicy = WindowsSwiftPmArtifactCopyPolicy(
      fileSystem: artifactFileSystem,
      startProcess: (executable, arguments) async =>
          RunnerBinaryCopyProcess(await runner.start(executable, arguments)),
    );
    final checkoutParts =
        SwiftPmCheckoutAssemblyParts<WindowsHostInterface>.prepare(
          runner: runner,
          fileSystem: artifactFileSystem,
        );
    final checkoutAttributes = WindowsSwiftPmCheckoutAttributes(
      runner,
      fileSystem: artifactFileSystem,
    );
    final checkout = _assembleCheckout(
      runner,
      checkoutParts,
      artifactFileSystem,
      checkoutAttributes,
    );
    final checkoutManifestNormalizer =
        SwiftPmCheckoutManifestNormalizer<WindowsHostInterface>(
          fileSystem: artifactFileSystem,
          filesystem: checkoutParts.filesystem,
          attributes: checkoutAttributes,
          policy: WindowsSwiftPmVendoredManifestPolicy(
            sourceNormalizer: checkoutParts.sourceNormalizer,
            sourceFallback: checkoutParts.sourceFallback,
          ),
        );
    final hostTools = WindowsNativeHostTools(host, runner);
    final swiftPm = WindowsSwiftPmServices<WindowsHostInterface>(
      checkout: checkout,
      checkoutAttributes: checkoutAttributes,
      checkoutManifestNormalizer: checkoutManifestNormalizer,
      runner: runner,
      repository: repository,
      toolchain: toolchain,
      hostTools: hostTools,
      hostPolicy: WindowsSwiftPmHostPolicy(
        runner,
        swiftEnvironment: operations.swiftEnvironment,
      ),
      artifactFileSystem: artifactFileSystem,
      publicationCoordinator: publicationCoordinator,
      transport: transport,
      copyPolicy: copyPolicy,
      sdkIdentity: SdkInstallSwiftPmIdentity(
        installer,
        platformIdentity: '${host.name}-${host.architecture}',
      ),
      resolution: resolution.appleTools,
    );
    return HostFlutterFeatureServices<WindowsHostInterface>(
      createHttpClient: createHttpClient,
      swiftPm: swiftPm,
      repository: repository,
      toolchain: toolchain,
      downloader: downloader,
      hostTools: hostTools,
      renderer: WindowsAppleToolShimRenderer(host),
      sdkPolicy: WindowsFlutterSdkPolicy(),
      resolution: resolution,
      commandLineSpiller: operations.commandLineSpiller,
      aotCompilers: composeIosAotCompilerLocator(
        runner: runner,
        downloader: downloader,
        createHttpClient: createHttpClient,
        config: config,
      ),
    );
  }

  SwiftPmCheckout<WindowsHostInterface> _assembleCheckout(
    ProcessRunner<WindowsHostInterface> runner,
    SwiftPmCheckoutAssemblyParts<WindowsHostInterface> checkoutParts,
    WindowsSwiftPmArtifactFileSystem artifactFileSystem,
    WindowsSwiftPmCheckoutAttributes checkoutAttributes,
  ) {
    late final nativeLinks = WindowsSwiftPmNativeLinkApi(
      DynamicLibrary.open('kernel32.dll'),
    );
    return assembleSwiftPmCheckout<WindowsHostInterface>(
      parts: checkoutParts,
      gitPolicy: const WindowsSwiftPmCheckoutGitPolicy(),
      fallback: WindowsSwiftPmCheckoutFallback(
        runner: runner,
        fileSystem: artifactFileSystem,
        filesystem: checkoutParts.filesystem,
        stamps: checkoutParts.stamps,
        graph: checkoutParts.graph,
      ),
      attributes: checkoutAttributes,
      linkCreator: WindowsSwiftPmCheckoutLinkCreator(
        fileSystem: artifactFileSystem,
        createLink: (link, target, flags) =>
            nativeLinks.createLink(link, target, flags),
        lastError: () => nativeLinks.lastError(),
      ),
    );
  }

  XcrossRuntime<WindowsHostInterface> _createRuntime({
    required XcrossRuntimeConfig config,
    required ProcessRunner<WindowsHostInterface> runner,
    required DarwinSdkRepository<WindowsHostInterface> repository,
    required DarwinToolchainResolver<WindowsHostInterface> toolchain,
    required HostFlutterFeatureServices<WindowsHostInterface> flutter,
    required String resolvedExecutable,
    required HostOperations operations,
    required LocalHttp<WindowsHostInterface> localHttp,
    required VmServiceConnector vmConnector,
    required SdkInstall<WindowsHostInterface> installer,
  }) {
    return XcrossRuntime(
      commandPrompt: commandPrompt,
      releaseLookup: releaseLookup,
      outputHasTerminal: outputHasTerminal,
      createHttpClient: createHttpClient,

      input: stdinStream,
      output: stdoutSink,
      errors: stderrSink,
      config: config,
      processorCount: processorCount,
      runner: runner,
      sdkRepository: repository,
      darwinToolchain: toolchain,
      flutter: flutter,
      swiftPm: flutter.swiftPm,
      composeHostProvider: WindowsComposeHostProvider(host, resolvedExecutable),
      executable: resolvedExecutable,
      operations: operations,
      appleHostServices: createWindowsAppleHostServices(
        host,
        localeName: localeName,
        runner: runner,
      ),
      localHttp: localHttp,
      downloader: downloader,
      signingHttpClients: signingHttpClients,
      createAppleHttpClient: createAppleHttpClient,
      vmConnector: vmConnector,
      vmOutput: vmOutput,
      sdkInstall: installer,
      configPolicy: configPolicy,
    );
  }
}
