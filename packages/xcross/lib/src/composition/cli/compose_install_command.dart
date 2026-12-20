// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/compose_build_command.dart';
import 'package:xcross/src/composition/cli/swift_backend_option.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/compose/models/compose_build_options.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';

part 'compose_install_command.g.dart';

@internal
typedef ComposeInstallDevice =
    Future<DeviceInstallResult> Function({
      required String appPath,
      required String bundleId,
      required String? projectRoot,
      required String? selector,
      required DeviceSearchMode mode,
    });

/// Options for `xcross compose install`.
@internal
@CliOptions()
final class ComposeInstallArgs {
  @swiftBackendOption
  late String? swiftBackend;

  @CliOption(
    valueHelp: 'path',
    help:
        'Install an existing .app bundle instead of building the current '
        'Compose project.',
  )
  late String? app;

  @CliOption(
    defaultsTo: ComposeConfiguration.release,
    help: 'Build configuration: debug or release.',
  )
  late ComposeConfiguration configuration;

  @CliOption(
    help:
        'Override CFBundleIdentifier. An App ID your team already owns is '
        'signed as-is, keeping Sign in with Apple, passkeys and push.',
  )
  late String? bundleId;

  @CliOption(help: 'Override the iOS product name.')
  late String? appName;

  @CliOption(
    defaultsTo: ComposeEntryPreference.auto,
    help:
        'App entry point: auto (the SwiftUI @main host in the iOS app folder '
        'when present, else the Kotlin ComposeUIViewController), swift, or '
        'kotlin.',
  )
  late ComposeEntryPreference entry;

  @CliOption(
    valueHelp: 'path',
    help:
        'The iOS app folder (Xcode project, SwiftUI host, Info.plist), '
        'relative to the project root. Defaults to the ios_app_dir project '
        'setting, then iosApp or a single <dir>/iosApp.',
  )
  late String? iosAppDir;

  @CliOption(abbr: 'd', help: 'Target device id or name (flutter-style).')
  late String? deviceId;

  @CliOption(abbr: 'u', help: 'Target device UDID.')
  late String? udid;

  @CliOption(help: 'Search USB devices only.', negatable: false)
  late bool usb;

  @CliOption(help: 'Search Wi-Fi devices only.', negatable: false)
  late bool wifi;

  @CliOption(
    defaultsTo: DeviceConnection.both,
    help: 'Discovery: attached (USB), wireless (Wi-Fi), or both.',
  )
  late DeviceConnection deviceConnection;

  @CliOption(abbr: 'v', help: 'Verbose output.', negatable: false)
  late bool verbose;
}

/// `xcross compose install` — build (default: release), sign, and install a
/// Compose Multiplatform iOS app onto a connected device without launching a
/// CoreDevice debugger session.
@internal
final class ComposeInstallCommand<T extends PlatformHostInterface>
    extends ParsedCommand<ComposeInstallArgs, void> {
  ComposeInstallCommand(this.runtime, this.pymd)
    : _packOverride = null,
      _installOverride = null;

  /// Replaces the build and device install, so tests can observe what the
  /// command hands to each without a Kotlin/Native toolchain, Apple account,
  /// or device.
  @visibleForTesting
  ComposeInstallCommand.withSeams(
    this.runtime,
    this.pymd, {
    required ComposeCliPackOperation packOperation,
    required ComposeInstallDevice installDevice,
  }) : _packOverride = packOperation,
       _installOverride = installDevice;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateComposeInstallArgsParser(parser);

  @override
  ComposeInstallArgs parseOptions(ArgResults results) =>
      _$parseComposeInstallArgsResult(results);

  final XcrossRuntime<T> runtime;
  final Pymd pymd;
  final ComposeCliPackOperation? _packOverride;
  final ComposeInstallDevice? _installOverride;

  @override
  String get name => 'install';

  @override
  String get description =>
      'Build, sign, and install a persistent Compose Multiplatform iOS app on '
      'a device.';

  String? get _deviceSelector => options.udid ?? options.deviceId;

  DeviceSearchMode get _searchMode => deviceSearchMode(
    usb: options.usb,
    wifi: options.wifi,
    deviceConnection: options.deviceConnection,
  );

  Future<PackResult> _pack(ComposeBuildOptions buildOptions) =>
      _packOverride?.call(
        options: buildOptions,
        requireRunnableApp: true,
        targetPlatform: 'iphone',
      ) ??
      composeBuildFeatures(
        'iphone',
        runtime,
        swiftBackend: buildOptions.swiftBackend,
      ).composeOperation.pack(options: buildOptions, requireRunnableApp: true);

  Future<DeviceInstallResult> _install({
    required String appPath,
    required String bundleId,
    required String? projectRoot,
  }) =>
      _installOverride?.call(
        appPath: appPath,
        bundleId: bundleId,
        projectRoot: projectRoot,
        selector: _deviceSelector,
        mode: _searchMode,
      ) ??
      installBundleOnDevice(
        runtime,
        pymd,
        appPath: appPath,
        bundleId: bundleId,
        projectRoot: projectRoot,
        selector: _deviceSelector,
        mode: _searchMode,
      );

  Future<({String appPath, String bundleId})> _resolvePrebuiltApp(
    String rawPath,
    String projectRoot,
  ) async {
    final paths = runtime.host.paths.context;
    final appPath = paths.isAbsolute(rawPath)
        ? rawPath
        : paths.normalize(paths.join(projectRoot, rawPath));
    final dir = runtime.host.fileSystem.directory(appPath);
    if (!appPath.endsWith('.app') || !dir.existsSync()) {
      throw XcrossError(
        '--app must point to an existing .app directory: "$rawPath".',
      );
    }
    final infoPlist = runtime.host.fileSystem.file(
      paths.join(appPath, 'Info.plist'),
    );
    if (!infoPlist.existsSync()) {
      throw XcrossError('Missing Info.plist in "$appPath".');
    }
    final bundleId = PlistMutations.readBundleIdentifier(
      BundlePlist.decode(await infoPlist.readAsBytes()).xml,
    );
    if (bundleId == null || bundleId.trim().isEmpty) {
      throw XcrossError(
        'Could not read CFBundleIdentifier from "${infoPlist.path}".',
      );
    }
    return (appPath: appPath, bundleId: bundleId.trim());
  }

  @override
  Future<void> run() async {
    if (options.verbose) runtime.log.setVerbose();

    final projectRoot = runtime.host.paths.context.current;
    final String appPath;
    final String bundleId;
    final String installProjectRoot;

    if (options.app case final prebuilt?) {
      final buildOnlyFlags = <String>[
        if (argResults!.wasParsed('swift-backend')) '--swift-backend',
        if (argResults!.wasParsed('configuration')) '--configuration',
        if (argResults!.wasParsed('app-name')) '--app-name',
        if (argResults!.wasParsed('entry')) '--entry',
        if (argResults!.wasParsed('ios-app-dir')) '--ios-app-dir',
      ];
      if (buildOnlyFlags.isNotEmpty) {
        usageException(
          '${buildOnlyFlags.join(', ')} cannot be used with --app.',
        );
      }
      final resolved = await _resolvePrebuiltApp(prebuilt, projectRoot);
      appPath = resolved.appPath;
      final overrideId = options.bundleId?.trim();
      bundleId = (overrideId != null && overrideId.isNotEmpty)
          ? overrideId
          : resolved.bundleId;
      installProjectRoot = projectRoot;
      runtime.log.logInfo(
        'App',
        '$bundleId ${runtime.log.dim('prebuilt .app')}',
      );
    } else {
      final pack = await _pack(
        ComposeBuildOptions(
          swiftBackend: options.swiftBackend,
          configuration: options.configuration,
          bundleId: options.bundleId,
          appName: options.appName,
          entry: options.entry,
          iosAppDir: options.iosAppDir,
        ),
      );
      if (pack.kind != PackOutputKind.app) {
        throw XcrossError(
          'xcross compose install needs an app, but this project built a '
          'framework.',
        );
      }
      appPath = pack.appPath;
      bundleId = pack.bundleId;
      installProjectRoot = pack.projectRoot ?? projectRoot;
      runtime.log.logInfo(
        'App',
        '$bundleId ${runtime.log.dim('${options.configuration.name}/AOT')}',
      );
    }

    final installed = await _install(
      appPath: appPath,
      bundleId: bundleId,
      projectRoot: installProjectRoot,
    );
    runtime.log.logDone(
      'Installed ${installed.bundleId} on ${installed.deviceName}',
    );
  }
}
