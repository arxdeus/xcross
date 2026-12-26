// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/manifest_compiler.dart';

@internal
final class SwiftPmProcessPolicy<T extends PlatformHostInterface> {
  SwiftPmProcessPolicy({
    required this.host,
    required this.hostPolicy,
    required this.runner,
    required this.tools,
    this.binaryArtifactDirectory,
  });
  final T host;
  final SwiftPmHostPolicy hostPolicy;
  final ProcessRunner<T> runner;
  final AppleToolShimResolver<T> tools;

  /// The target's artifact store directory (see
  /// `SwiftPmTargetPolicy.binaryArtifactDirectory`).
  final String? binaryArtifactDirectory;

  /// Environment for iOS package builds, excluding host tools.
  Map<String, String> swiftBuildEnvironment(
    String? platforms,
    Map<String, String> environment,
  ) {
    if (platforms == null) return environment;
    const key = 'XCODE_EXTRA_PLATFORM_FOLDERS';
    final inherited = host.environment.lookup(
      host.environment.overlay(runner.effectiveEnvironment, environment),
      key,
    );
    return host.environment.overlay(environment, {
      key: host.environment.joinPathList({
        platforms,
        if (inherited != null && inherited.isNotEmpty)
          ...host.environment.splitPathList(inherited),
      }),
    });
  }

  /// Disables interactive Git prompts during package resolution.
  static const Map<String, String> nonInteractiveGitEnvironment = {
    'GIT_TERMINAL_PROMPT': '0',
    'GIT_ASKPASS': '',
    'SSH_ASKPASS': '',
    'SSH_ASKPASS_REQUIRE': 'never',
    'GCM_INTERACTIVE': 'never',
    'GCM_PROVIDER': 'none',
    'GIT_SSH_COMMAND':
        'ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new',
  };

  /// Line-ending settings for every git command that writes a SwiftPM
  /// checkout, as key/value pairs.
  ///
  /// `core.autocrlf=true` is the Git for Windows default, and with it a
  /// checkout turns every LF text file into CRLF, so resources copied from
  /// the checkout into the app differ from what Xcode ships. Disabling it
  /// and setting `core.eol=lf` reproduces a macOS clone exactly: blobs land
  /// byte for byte, and only paths a repository's `.gitattributes` marks
  /// `eol=crlf` are converted, as they are on macOS too.
  static const checkoutLineEndingConfiguration = [
    'core.autocrlf',
    'false',
    'core.eol',
    'lf',
  ];

  /// [checkoutLineEndingConfiguration] as `git -c` arguments.
  static List<String> get checkoutLineEndingArguments => [
    for (
      var index = 0;
      index < checkoutLineEndingConfiguration.length;
      index += 2
    ) ...[
      '-c',
      [
        checkoutLineEndingConfiguration[index],
        checkoutLineEndingConfiguration[index + 1],
      ].join('='),
    ],
  ];

  /// Git settings applied through `GIT_CONFIG_*`, in order.
  ///
  /// Resetting `credential.helper` closes the last door: a helper
  /// configured system-wide — Git Credential Manager on the Windows
  /// runners, `osxkeychain` on a developer's Mac — is consulted before any
  /// prompt setting applies, and it can block on its own UI. Clearing the
  /// list leaves Git with nobody to ask.
  ///
  /// The value is `""`, not the empty string: Git parses `GIT_CONFIG_VALUE_*`
  /// the way it parses a config file, and rejects a genuinely empty one with
  /// "missing config value ... fatal: unable to parse command-line config",
  /// which would fail every git command this build runs rather than only the
  /// ones that need credentials. Two quotes are the config-file spelling of
  /// an empty value, and an empty `credential.helper` is what resets the
  /// list.
  ///
  /// [checkoutLineEndingConfiguration] pins the line endings a checkout
  /// gets to the ones a macOS clone gets, whatever the user's global
  /// `core.autocrlf` says.
  ///
  /// `core.symlinks=false` keeps Windows checkouts on placeholder files
  /// that [materializeGitCheckoutSymlinks] converts afterwards.
  List<({String key, String value})> gitConfigEntries() => [
    (key: 'credential.helper', value: '""'),
    (key: 'credential.interactive', value: 'false'),
    (key: 'http.lowSpeedLimit', value: '1024'),
    (key: 'http.lowSpeedTime', value: '60'),
    for (
      var index = 0;
      index < checkoutLineEndingConfiguration.length;
      index += 2
    )
      (
        key: checkoutLineEndingConfiguration[index],
        value: checkoutLineEndingConfiguration[index + 1],
      ),
    for (var index = 0; index < hostPolicy.gitConfiguration.length; index += 2)
      (
        key: hostPolicy.gitConfiguration[index],
        value: hostPolicy.gitConfiguration[index + 1],
      ),
  ];
  bool get sourceFallbackActive =>
      host.environment.lookup(
        host.environment.overlay(
          runner.effectiveEnvironment,
          _processEnvironment(),
        ),
        'EXPERIMENTAL_SPM_BUILDS',
      ) !=
      null;
  Future<Map<String, String>> swiftProcessEnvironment({
    String? executable,
    Map<String, String>? environment,
    Map<String, Set<String>> consumedProducts = const {},
  }) async => {
    ...await hostPolicy.hostEnvironment(),
    ..._processEnvironment(executable: executable, environment: environment),
    ...await manifestCompilerEnvironment(consumedProducts: consumedProducts),
  };
  Future<({String forwarder, SwiftPmManifestCompilerConfiguration base})?>?
  _manifestCompiler;
  final Map<String, Future<Map<String, String>>> _manifestCompilerShims = {};
  Future<Map<String, String>> manifestCompilerEnvironment({
    Map<String, Set<String>> consumedProducts = const {},
  }) async {
    final installation = await (_manifestCompiler ??=
        _resolveManifestCompiler());
    if (installation == null) return const {};
    final products = {
      for (final identity in consumedProducts.keys.toList()..sort())
        if (consumedProducts[identity]!.isNotEmpty)
          identity: consumedProducts[identity]!.toList()..sort(),
    };
    final base = installation.base;
    final digest = manifestCompilerEnvironmentDigest(base.policy, products);
    final shimEnvironment = await (_manifestCompilerShims[digest] ??=
        _installManifestCompiler(
          forwarder: installation.forwarder,
          digest: digest,
          configuration: SwiftPmManifestCompilerConfiguration(
            compiler: base.compiler,
            cacheRoot: base.cacheRoot,
            policy: base.policy,
            consumedProducts: products,
            binaryArtifactDirectory: base.binaryArtifactDirectory,
          ),
        ));
    return shimEnvironment;
  }

  Future<Map<String, String>> _installManifestCompiler({
    required String forwarder,
    required String digest,
    required SwiftPmManifestCompilerConfiguration configuration,
  }) async {
    try {
      final shim = await hostPolicy.installSwiftPmTool(
        host,
        name: manifestCompilerName,
        variable: manifestCompilerVariable,
        directory: host.paths.context.join(
          configuration.cacheRoot,
          'manifest-compiler',
          'bin-${digest.substring(0, 16)}',
        ),
        executable: forwarder,
        configuration: jsonEncode(configuration.toJson()),
      );
      return {'SWIFT_EXEC_MANIFEST': shim, manifestPolicyVariable: digest};
    } on FileSystemException catch (error) {
      runner.log.logTrace('manifest compiler unavailable: $error');
      return const {};
    }
  }

  Future<({String forwarder, SwiftPmManifestCompilerConfiguration base})?>
  _resolveManifestCompiler() async {
    final paths = host.paths.context;
    final String forwarder;
    final String swift;
    try {
      forwarder = await tools.resolveNativeAssetToolForwarder(tools.executable);
      swift = await runner.locateTool(hostPolicy.packageTool);
    } on Object {
      return null;
    }
    final forwarderFile = host.fileSystem.file(host.paths.ioPath(forwarder));
    final forwarderName = paths
        .basenameWithoutExtension(forwarder)
        .toLowerCase();
    if (forwarderName != 'xcross' || !forwarderFile.existsSync()) {
      return null;
    }
    final inherited = host.environment.lookup(
      runner.effectiveEnvironment,
      'SWIFT_EXEC_MANIFEST',
    );
    final compiler =
        inherited != null &&
            inherited.isNotEmpty &&
            paths.basenameWithoutExtension(inherited) != manifestCompilerName
        ? inherited
        : paths.join(paths.dirname(swift), runner.hostExecutableName('swiftc'));
    if (!host.fileSystem.file(host.paths.ioPath(compiler)).existsSync()) {
      return null;
    }
    final configured = host.environment.lookup(
      runner.effectiveEnvironment,
      'XCROSS_CACHE_DIR',
    );
    final cacheRoot = configured != null && configured.isNotEmpty
        ? configured
        : paths.join(host.paths.cacheRoot, 'xcross');
    final artifactDirectory =
        hostPolicy.storesBinaryTargets && !sourceFallbackActive
        ? binaryArtifactDirectory
        : null;
    final String? artifactStore;
    try {
      artifactStore = artifactDirectory == null
          ? null
          : await _binaryStoreIdentity(
              paths.join(cacheRoot, 'swiftpm', artifactDirectory),
            );
    } on FileSystemException catch (error) {
      runner.log.logTrace('manifest compiler unavailable: $error');
      return null;
    }
    final stat = forwarderFile.statSync();
    final policy = manifestCompilerPolicyDigest({
      'host': host.name,
      'executable': [
        forwarder,
        stat.size,
        stat.modified.millisecondsSinceEpoch,
      ],
      'compiler': compiler,
      'manifestArguments': hostPolicy.manifestArguments,
      'binaryArtifacts': ?artifactDirectory,
      'binaryArtifactStore': ?artifactStore,
    });
    return (
      forwarder: forwarder,
      base: SwiftPmManifestCompilerConfiguration(
        compiler: compiler,
        cacheRoot: cacheRoot,
        policy: policy,
        binaryArtifactDirectory: artifactDirectory,
      ),
    );
  }

  /// Identifies one lifetime of the artifact store at [directory].
  ///
  /// SwiftPM caches evaluated manifests outside xcross's cache, and they
  /// name paths in the store. Deleting the store has to invalidate them.
  Future<String> _binaryStoreIdentity(String directory) async {
    final file = host.fileSystem.file(
      host.paths.ioPath(host.paths.context.join(directory, 'store-id')),
    );
    if (!file.existsSync()) {
      await writeManifestCompilerFile(
        host,
        host.paths.context.join(directory, 'store-id'),
        '${DateTime.now().microsecondsSinceEpoch}-$pid',
      );
    }
    final identity = await file.readAsString();
    return identity;
  }

  Map<String, String> _processEnvironment({
    String? executable,
    Map<String, String>? environment,
  }) {
    final config = gitConfigEntries();
    return {
      ...nonInteractiveGitEnvironment,
      'GIT_CONFIG_COUNT': '${config.length}',
      for (final (index, entry) in config.indexed) ...{
        'GIT_CONFIG_KEY_$index': entry.key,
        'GIT_CONFIG_VALUE_$index': entry.value,
      },
      ...hostPolicy.sourceEnvironment,
      ...hostPolicy.bundledToolEnvironment(
        executable ?? tools.executable,
        environment ?? runner.effectiveEnvironment,
      ),
    };
  }

  /// Resolves Windows dependencies before tracked symlink placeholders are
  /// materialized and automatic resolution is disabled for the build.
  List<String> swiftResolveArguments({
    required String packageDir,
    required String scratchPath,
    required String? swiftSdksPath,
    required String? toolsetPath,
    String? xcodeSdk,
    String swiftSdkTriple = 'arm64-apple-ios',
  }) => [
    ...hostPolicy.packagePrefix,
    ...hostManifestArguments(),
    '--package-path',
    packageDir,
    '--scratch-path',
    scratchPath,
    if (xcodeSdk != null) ...[
      '--triple',
      swiftSdkTriple,
      '--sdk',
      xcodeSdk,
    ] else ...[
      '--swift-sdks-path',
      swiftSdksPath!,
      '--swift-sdk',
      swiftSdkTriple,
      '--toolset',
      toolsetPath!,
    ],
    'resolve',
  ];

  /// Supply the Windows C runtime to host manifests, including remote manifests
  /// SwiftPM evaluates before creating a checkout. Swift 6 replaced MSVCRT with
  /// CRT, so old conditional imports otherwise leave C APIs such as getenv
  /// unavailable. These flags affect host manifests, never iOS target sources.
  List<String> hostManifestArguments() => hostPolicy.manifestArguments;
}
