// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/errors.dart';

/// Every macro module the OpenAppleMacros server implements, as its
/// generated umbrella (`allModules`) lists them. A test keeps the two equal,
/// so a revision bump that adds a module cannot leave it unregistered.
///
/// Apple-only modules the server does not implement yet (SwiftData,
/// AppIntents, TipKit, ...) still expand on hosts that can run the Darwin
/// SDK's own plugins; see [OpenAppleMacrosBuild.sdkPlugins].
@internal
const List<String> openAppleMacroModules = [
  'FoundationModelsMacros',
  'PreviewsMacros',
  'SwiftUIMacros',
];

/// Repository the release CI and the source fallback build the server from.
@internal
const String openAppleMacrosRepository =
    'https://github.com/xtool-org/OpenAppleMacros';

/// Revision of [openAppleMacrosRepository] this xcross was built against.
///
/// Keep in sync with the `third_party/OpenAppleMacros` submodule; a test pins
/// the two together.
@internal
const String openAppleMacrosRevision =
    'b29af51df1f1d6d4168c73955ad247ca1d1866ad';

/// Product name of the compiler plugin server executable.
@internal
const String openAppleMacrosProduct = 'OpenAppleMacrosServer';

/// Where the Swift toolchain keeps its own (open-source) macro plugins.
@internal
abstract interface class ToolchainPluginLayoutInterface {
  String pluginDirectory(p.Context paths, String runtimeResourcePath);

  /// The toolchain's `swift-plugin-server`, which hosts macro plugin
  /// libraries out of process.
  String pluginServer(p.Context paths, String runtimeResourcePath);

  /// File extension of the macro plugin libraries this host can load
  /// (`.dylib`, `.so`, `.dll`).
  String get pluginLibraryExtension;
}

/// Apple's own macro plugin libraries from the Darwin SDK's platform
/// (`<platform>/Developer/usr/lib/swift/host/plugins`), hosted by the
/// compiler's `swift-plugin-server`.
@internal
final class SdkMacroPlugins {
  const SdkMacroPlugins({required this.directory, required this.server});
  final String directory;
  final String server;

  /// The platform plugin directory for the SDK at [sdkPath]
  /// (`<platform>/Developer/SDKs/<name>.sdk`).
  static String directoryFor(p.Context paths, String sdkPath) => paths.join(
    paths.dirname(paths.dirname(paths.normalize(sdkPath))),
    'usr',
    'lib',
    'swift',
    'host',
    'plugins',
  );
}

/// `swift -print-target-info` command, optionally behind a launcher prefix.
@internal
final class SwiftToolCommand {
  const SwiftToolCommand(this.executable, [this.prefix = const []]);
  final String executable;
  final List<String> prefix;

  Map<String, Object> toJson() => {'executable': executable, 'prefix': prefix};
}

/// A ready server plus the toolchain plugin directory it must follow.
@internal
final class OpenAppleMacrosBuild {
  const OpenAppleMacrosBuild({
    required this.executable,
    required this.toolchainPluginDirectory,
    this.modules = openAppleMacroModules,
    this.sdkPlugins,
  });
  final String executable;
  final String toolchainPluginDirectory;
  final List<String> modules;

  /// Apple's plugins from the Darwin SDK, when this host can load them.
  final SdkMacroPlugins? sdkPlugins;

  /// The compiler resolves each macro module from the first option that
  /// provides it:
  ///
  /// 1. the toolchain's plugins, so the open-source `SwiftMacros`,
  ///    `ObservationMacros` and `FoundationMacros` match the compiler;
  /// 2. the server, for the Apple modules it implements, the same on every
  ///    host;
  /// 3. Apple's plugins from the SDK, for every other Apple module
  ///    (`SwiftDataMacros`, `AppIntentsMacros`, `TipKitMacros`, ...).
  ///
  /// The driver's own `-external-plugin-path` for the SDK names a
  /// `swift-plugin-server` inside the SDK bundle, which the bundle does not
  /// ship; the entry here comes first and uses the toolchain's instead.
  List<String> get swiftcArguments => [
    '-plugin-path',
    toolchainPluginDirectory,
    '-load-plugin-executable',
    '$executable#${modules.join(',')}',
    if (sdkPlugins case final sdk?) ...[
      '-external-plugin-path',
      '${sdk.directory}#${sdk.server}',
    ],
  ];

  List<String> get swiftBuildArguments => [
    for (final argument in swiftcArguments) ...['-Xswiftc', argument],
  ];
}

/// Finds the OpenAppleMacros compiler plugin server.
///
/// Release bundles ship a prebuilt server in `lib/` next to xcross's native
/// libraries, built by the release workflow from the pinned
/// [openAppleMacrosRevision]. The compiler talks to it over the versioned
/// plugin message protocol, so one build serves every host Swift toolchain.
///
/// Builds without a bundled server (`dart run`, `dart pub global activate`)
/// fall back to fetching the pinned revision and building it once with the
/// host toolchain, then reuse the cached result.
@internal
final class OpenAppleMacrosServer<T extends PlatformHostInterface> {
  OpenAppleMacrosServer({
    required this.runner,
    required this.layout,
    required this.executable,
    this.launcher,
    this.configured,
  });

  final ProcessRunner<T> runner;
  final ToolchainPluginLayoutInterface layout;

  /// The running xcross (or the Dart VM for a source checkout).
  final String executable;

  /// A configured xcross launcher, whose `lib/` is checked first.
  final String? launcher;

  /// An explicit server path from `tools.OpenAppleMacrosServer`.
  final String? configured;

  T get host => runner.host;
  p.Context get _paths => host.paths.context;
  String get _name => host.paths.executableName(openAppleMacrosProduct);

  Future<OpenAppleMacrosBuild> ensure({
    required String cacheRoot,
    required SwiftToolCommand swiftDriver,
    required SwiftToolCommand swiftBuild,
    String? sdkPath,
    Map<String, String>? environment,
  }) async {
    final targetInfo = await _targetInfo(swiftDriver, environment);
    final pluginDirectory = layout.pluginDirectory(
      _paths,
      targetInfo.resourcePath,
    );
    final server =
        bundledServer() ??
        await _buildFromSource(
          cacheRoot: cacheRoot,
          targetInfo: targetInfo,
          swiftBuild: swiftBuild,
          environment: environment,
        );
    return OpenAppleMacrosBuild(
      executable: server,
      toolchainPluginDirectory: pluginDirectory,
      sdkPlugins: sdkPath == null
          ? null
          : sdkPlugins(sdkPath, targetInfo.resourcePath),
    );
  }

  /// Apple's macro plugins in the Darwin SDK at [sdkPath], when they are
  /// libraries this host can load and the toolchain at
  /// [runtimeResourcePath] has a `swift-plugin-server` to host them. The
  /// SDK ships them as Mach-O dylibs, so in practice only macOS hosts use
  /// them; elsewhere the server alone covers the Apple modules.
  @visibleForTesting
  SdkMacroPlugins? sdkPlugins(String sdkPath, String runtimeResourcePath) {
    final directory = SdkMacroPlugins.directoryFor(_paths, sdkPath);
    final server = layout.pluginServer(_paths, runtimeResourcePath);
    final files = host.fileSystem;
    if (!files.file(server).existsSync()) return null;
    final plugins = files.directory(directory);
    if (!plugins.existsSync()) return null;
    final extension = layout.pluginLibraryExtension;
    final loadable = plugins.listSync().any((entry) {
      final name = _paths.basename(entry.path);
      return entry is File && name.endsWith('Macros$extension');
    });
    return loadable
        ? SdkMacroPlugins(directory: directory, server: server)
        : null;
  }

  /// The configured or bundled server, if one exists.
  @visibleForTesting
  String? bundledServer() {
    if (configured case final path? when path.isNotEmpty) {
      if (!host.fileSystem.file(path).existsSync()) {
        throw SwiftPmError(
          'Configured $openAppleMacrosProduct does not exist: $path',
        );
      }
      return path;
    }
    for (final binary in [?launcher, executable]) {
      // `<prefix>/bin/xcross` loads its native libraries from `<prefix>/lib`;
      // the server ships alongside them.
      final candidate = _paths.join(
        _paths.dirname(_paths.dirname(binary)),
        'lib',
        _name,
      );
      if (host.fileSystem.file(candidate).existsSync()) return candidate;
    }
    return null;
  }

  Future<String> _buildFromSource({
    required String cacheRoot,
    required _TargetInfo targetInfo,
    required SwiftToolCommand swiftBuild,
    Map<String, String>? environment,
  }) async {
    final identity = sha256
        .convert(
          utf8.encode(
            jsonEncode({
              'revision': openAppleMacrosRevision,
              'toolchain': targetInfo.compilerVersion,
              'build': swiftBuild.toJson(),
              'host': host.name,
              'architecture': host.architecture,
            }),
          ),
        )
        .toString();
    final root = _paths.join(
      cacheRoot,
      'open-apple-macros',
      identity.substring(0, 16),
    );
    final publishedPath = _paths.join(root, _name);
    final published = host.fileSystem.file(publishedPath);
    final stamp = host.fileSystem.file(_paths.join(root, 'identity.json'));
    if (await _matches(published, stamp, identity)) return publishedPath;

    runner.log.logInfo(
      'Building $openAppleMacrosProduct from source (one time); release '
      'bundles ship it prebuilt.',
    );
    final source = await _sourceCheckout(root, environment);
    final arguments = [
      ...swiftBuild.prefix,
      '--package-path',
      source,
      '--configuration',
      'release',
      '--scratch-path',
      _paths.join(root, 'build'),
    ];
    await runner.runTool(
      swiftBuild.executable,
      [...arguments, '--product', openAppleMacrosProduct],
      environment: environment,
      label: 'build open apple macros server',
    );
    final binPath = await runner.run(swiftBuild.executable, [
      ...arguments,
      '--show-bin-path',
    ], environment: environment);
    final lines = const LineSplitter()
        .convert(binPath.stdout)
        .where((line) => line.trim().isNotEmpty);
    if (binPath.exitCode != 0 || lines.isEmpty) {
      throw SwiftPmError(
        'Could not locate the built $openAppleMacrosProduct: '
        '${binPath.stderr.trim()}',
      );
    }
    final builtPath = _paths.join(lines.last.trim(), _name);
    final built = host.fileSystem.file(builtPath);
    if (!built.existsSync() || await built.length() == 0) {
      throw SwiftPmError('Swift build did not produce $builtPath');
    }
    await _publish(built, published, stamp, identity);
    return publishedPath;
  }

  /// A shallow checkout of [openAppleMacrosRevision] under [root].
  Future<String> _sourceCheckout(
    String root,
    Map<String, String>? environment,
  ) async {
    final checkout = _paths.join(root, 'src');
    final manifest = host.fileSystem.file(
      _paths.join(checkout, 'Package.swift'),
    );
    if (manifest.existsSync() &&
        await _headRevision(checkout, environment) == openAppleMacrosRevision) {
      return checkout;
    }
    final directory = host.fileSystem.directory(checkout);
    if (directory.existsSync()) await directory.delete(recursive: true);
    await directory.create(recursive: true);
    final git = await runner.locateTool('git');
    for (final command in [
      ['init', '--quiet'],
      ['remote', 'add', 'origin', openAppleMacrosRepository],
      ['fetch', '--quiet', '--depth', '1', 'origin', openAppleMacrosRevision],
      ['checkout', '--quiet', '--detach', 'FETCH_HEAD'],
    ]) {
      await runner.runTool(
        git,
        command,
        workingDirectory: checkout,
        environment: environment,
        label: 'fetch open apple macros sources',
      );
    }
    return checkout;
  }

  Future<String?> _headRevision(
    String checkout,
    Map<String, String>? environment,
  ) async {
    final result = await runner.run(
      await runner.locateTool('git'),
      ['rev-parse', 'HEAD'],
      workingDirectory: checkout,
      environment: environment,
    );
    return result.exitCode == 0 ? result.stdout.trim() : null;
  }

  Future<_TargetInfo> _targetInfo(
    SwiftToolCommand swiftDriver,
    Map<String, String>? environment,
  ) async {
    final result = await runner.run(swiftDriver.executable, [
      ...swiftDriver.prefix,
      '-print-target-info',
    ], environment: environment);
    final decoded = result.exitCode == 0 ? _decode(result.stdout) : null;
    if (decoded case {
      'compilerVersion': final Object? version,
      'paths': {'runtimeResourcePath': final String resourcePath},
    }) {
      return (compilerVersion: '${version ?? ''}', resourcePath: resourcePath);
    }
    throw SwiftPmError(
      'Could not read the Swift toolchain layout from '
      '`${swiftDriver.executable} -print-target-info`: '
      '${result.stderr.trim().isEmpty ? result.stdout.trim() : result.stderr.trim()}',
    );
  }

  Object? _decode(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  Future<bool> _matches(File executable, File stamp, String identity) async {
    if (!executable.existsSync() || !stamp.existsSync()) return false;
    final recorded = _decode(await stamp.readAsString());
    return recorded is Map &&
        recorded['identity'] == identity &&
        recorded['digest'] == await _digest(executable);
  }

  Future<String> _digest(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<void> _publish(
    File built,
    File executable,
    File stamp,
    String identity,
  ) async {
    await executable.parent.create(recursive: true);
    final staging = await executable.parent.createTemp('publish-');
    try {
      final staged = await built.copy(
        _paths.join(staging.path, _paths.basename(executable.path)),
      );
      runner.makeExecutable(staged.path);
      final digest = await _digest(staged);
      final stampDraft = host.fileSystem.file(
        _paths.join(staging.path, 'identity.json'),
      );
      await stampDraft.writeAsString(
        jsonEncode({'identity': identity, 'digest': digest}),
      );
      await staged.rename(executable.path);
      await stampDraft.rename(stamp.path);
    } finally {
      if (staging.existsSync()) await staging.delete(recursive: true);
    }
  }
}

typedef _TargetInfo = ({String compilerVersion, String resourcePath});
