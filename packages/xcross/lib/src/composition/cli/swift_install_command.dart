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
import 'package:xcross/src/composition/cli/swift_backend_option.dart';
import 'package:xcross/src/composition/cli/swift_build_command.dart';
import 'package:xcross/src/composition/cli/swift_simulator.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/inspect/plist_reader.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';

part 'swift_install_command.g.dart';

@internal
typedef SwiftInstallDevice =
    Future<DeviceInstallResult> Function({
      required String appPath,
      required String bundleId,
      required String? projectRoot,
      required String? selector,
      required DeviceSearchMode mode,
    });

/// Options for `xcross swift install`.
@internal
@CliOptions()
final class SwiftInstallArgs {
  @CliOption(
    defaultsTo: 'iphone',
    allowed: ['iphone', 'simulator'],
    help: 'Target platform. Simulator requires --udid of a booted simulator.',
  )
  late String targetPlatform;

  @swiftBackendOption
  late String? swiftBackend;

  @CliOption(
    valueHelp: 'path',
    help:
        'Install an existing .app bundle instead of building the current '
        'Swift/Xcode project.',
  )
  late String? app;

  @CliOption(
    defaultsTo: SwiftConfiguration.release,
    help: 'Build configuration: debug or release.',
  )
  late SwiftConfiguration configuration;

  @CliOption(
    valueHelp: 'path',
    help: 'Path to .xcodeproj, .xcworkspace, or Package.swift.',
  )
  late String? project;

  @CliOption(help: 'Xcode scheme name to build (.xcodeproj or .xcworkspace).')
  late String? scheme;

  @CliOption(help: 'SwiftPM product or Xcode target name to build.')
  late String? product;

  @CliOption(help: 'Override CFBundleIdentifier.')
  late String? bundleId;

  @CliOption(help: 'Override the iOS product name.')
  late String? appName;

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

/// `xcross swift install` — build (default: release), sign, and install a
/// Swift/Xcode iOS app onto a connected device without launching a CoreDevice
/// debugger session.
@internal
final class SwiftInstallCommand<T extends PlatformHostInterface>
    extends ParsedCommand<SwiftInstallArgs, void> {
  SwiftInstallCommand(this.runtime, this.pymd)
    : _simctl = simulatorTool(runtime.runner),
      _packOverride = null,
      _installOverride = null;

  /// Replaces the build and device install, so tests can observe what the
  /// command hands to each without a Swift toolchain, Apple account, or device.
  @visibleForTesting
  SwiftInstallCommand.withSeams(
    this.runtime,
    this.pymd, {
    required SwiftCliPackOperation packOperation,
    required SwiftInstallDevice installDevice,
    Simctl? simctl,
  }) : _simctl = simctl ?? simulatorTool(runtime.runner),
       _packOverride = packOperation,
       _installOverride = installDevice;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateSwiftInstallArgsParser(parser);

  @override
  SwiftInstallArgs parseOptions(ArgResults results) =>
      _$parseSwiftInstallArgsResult(results);

  final XcrossRuntime<T> runtime;
  final Pymd pymd;
  final Simctl _simctl;
  final SwiftCliPackOperation? _packOverride;
  final SwiftInstallDevice? _installOverride;

  @override
  String get name => 'install';

  @override
  String get description =>
      'Install a Swift/Xcode iOS app on a device or simulator.';

  String? get _deviceSelector => options.udid ?? options.deviceId;

  DeviceSearchMode get _searchMode => deviceSearchMode(
    usb: options.usb,
    wifi: options.wifi,
    deviceConnection: options.deviceConnection,
  );

  Future<PackResult> _pack(SwiftBuildOptions buildOptions) =>
      _packOverride?.call(
        options: buildOptions,
        targetPlatform: options.targetPlatform,
      ) ??
      composeBuildFeatures(
        options.targetPlatform,
        runtime,
        swiftBackend: buildOptions.swiftBackend,
      ).swiftAppOperation.pack(options: buildOptions);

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
    final parsed = readPlist(await infoPlist.readAsBytes());
    final rawId = parsed?.dictionary?['CFBundleIdentifier'];
    final bundleId = rawId is String ? rawId.trim() : null;
    if (bundleId == null || bundleId.isEmpty) {
      throw XcrossError(
        'Could not read CFBundleIdentifier from "${infoPlist.path}".',
      );
    }
    return (appPath: appPath, bundleId: bundleId);
  }

  @override
  Future<void> run() async {
    if (options.verbose) runtime.log.setVerbose();

    final simulatorId = options.targetPlatform == 'simulator'
        ? await checkSimulator(argResults!, _simctl, usageException)
        : null;
    final projectRoot = runtime.host.paths.context.current;
    final String appPath;
    final String bundleId;
    final String installProjectRoot;

    if (options.app case final prebuilt?) {
      final buildOnlyFlags = <String>[
        if (argResults!.wasParsed('swift-backend')) '--swift-backend',
        if (argResults!.wasParsed('configuration')) '--configuration',
        if (argResults!.wasParsed('project')) '--project',
        if (argResults!.wasParsed('scheme')) '--scheme',
        if (argResults!.wasParsed('product')) '--product',
        if (argResults!.wasParsed('bundle-id')) '--bundle-id',
        if (argResults!.wasParsed('app-name')) '--app-name',
      ];
      if (buildOnlyFlags.isNotEmpty) {
        usageException(
          '${buildOnlyFlags.join(', ')} cannot be used with --app.',
        );
      }
      final resolved = await _resolvePrebuiltApp(prebuilt, projectRoot);
      appPath = resolved.appPath;
      bundleId = resolved.bundleId;
      installProjectRoot = projectRoot;
      runtime.log.logInfo(
        'App',
        '$bundleId ${runtime.log.dim('prebuilt .app')}',
      );
    } else {
      final pack = await _pack(
        SwiftBuildOptions(
          configuration: options.configuration,
          swiftBackend: options.swiftBackend,
          projectPath: options.project,
          scheme: options.scheme,
          product: options.product,
          bundleId: options.bundleId,
          appName: options.appName,
        ),
      );
      appPath = pack.appPath;
      bundleId = pack.bundleId;
      installProjectRoot = pack.projectRoot ?? projectRoot;
      runtime.log.logInfo(
        'App',
        '$bundleId ${runtime.log.dim(options.configuration.name)}',
      );
    }

    if (simulatorId != null) {
      await _simctl(['install', simulatorId, appPath]);
      runtime.log.logDone('Installed $bundleId on simulator $simulatorId');
      return;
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
