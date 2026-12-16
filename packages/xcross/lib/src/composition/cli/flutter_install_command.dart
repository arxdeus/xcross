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
import 'package:xcross/src/composition/cli/ios_app_build_command.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';

part 'flutter_install_command.g.dart';

@internal
typedef FlutterInstallPack =
    Future<PackResult> Function(FlutterBuildOptions options);

@internal
typedef FlutterInstallDevice =
    Future<({String bundleId, String deviceName})> Function({
      required String appPath,
      required String bundleId,
      required String? projectRoot,
      required String? selector,
      required DeviceSearchMode mode,
    });

/// Options for `xcross flutter install`.
@internal
@CliOptions()
final class FlutterInstallArgs extends CommonFlutterArgs {
  @CliOption(
    help:
        'Install an existing .app bundle instead of building the current '
        'Flutter project.',
  )
  late String? app;

  @CliOption(
    negatable: false,
    help: 'Build and install an ahead-of-time compiled release app (default).',
  )
  late bool release;

  @CliOption(
    negatable: false,
    help: 'Build and install an ahead-of-time compiled profile app.',
  )
  late bool profile;

  @CliOption(
    negatable: false,
    help:
        'Build and install a debug (JIT) app (cannot launch without a '
        'debugger attached).',
  )
  late bool debug;

  @CliOption(help: 'Version name (CFBundleShortVersionString).')
  late String? buildName;

  @CliOption(help: 'Version code (CFBundleVersion).')
  late String? buildNumber;

  @CliOption(
    defaultsTo: true,
    help:
        'Tree shake icon fonts so that only glyphs used by the application '
        'remain. Applies to profile and release builds.',
  )
  late bool treeShakeIcons;

  @CliOption(
    help:
        'Write Dart debug symbols to this directory instead of the app. '
        'Applies to profile and release builds.',
  )
  late String? splitDebugInfo;

  @CliOption(
    negatable: false,
    help:
        'Obfuscate Dart symbol names. Requires --split-debug-info; applies '
        'to profile and release builds.',
  )
  late bool obfuscate;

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

/// `xcross flutter install` — build (default: release AOT), sign, and install
/// a Flutter iOS app onto a connected device without attaching a debugger.
@internal
final class FlutterInstallCommand<T extends PlatformHostInterface>
    extends ParsedCommand<FlutterInstallArgs, void> {
  FlutterInstallCommand(this.runtime, this.pymd)
    : features = composePhysicalFeatures(runtime),
      _packOverride = null,
      _installOverride = null;

  /// Replaces the build and device install, so tests can observe what the
  /// command hands to each without a Flutter SDK, Apple account, or device.
  @visibleForTesting
  FlutterInstallCommand.withSeams(
    this.runtime,
    this.pymd, {
    required FlutterInstallPack pack,
    required FlutterInstallDevice installDevice,
  }) : features = composePhysicalFeatures(runtime),
       _packOverride = pack,
       _installOverride = installDevice;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateFlutterInstallArgsParser(parser);

  @override
  FlutterInstallArgs parseOptions(ArgResults results) =>
      _$parseFlutterInstallArgsResult(results);

  final XcrossBuildFeatures<T> features;
  final XcrossRuntime<T> runtime;
  final Pymd pymd;
  final FlutterInstallPack? _packOverride;
  final FlutterInstallDevice? _installOverride;

  @override
  String get name => 'install';

  @override
  String get description =>
      'Build, sign, and install a persistent Flutter iOS app on a device.';

  String? get _deviceSelector => options.udid ?? options.deviceId;

  DeviceSearchMode get _searchMode => deviceSearchMode(
    usb: options.usb,
    wifi: options.wifi,
    deviceConnection: options.deviceConnection,
  );

  Future<PackResult> _pack(FlutterBuildOptions buildOptions) =>
      _packOverride?.call(buildOptions) ??
      FlutterPackOperation.pack(
        projectRoot: runtime.host.paths.context.current,
        runtime: features.flutterRuntime,
        options: buildOptions,
      );

  Future<({String bundleId, String deviceName})> _install({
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

    if (options.app case final prebuilt?) {
      if (options.debug || options.profile || options.release) {
        usageException(
          '--debug, --profile, and --release cannot be used with --app.',
        );
      }
      final resolved = await _resolvePrebuiltApp(prebuilt, projectRoot);
      appPath = resolved.appPath;
      bundleId = resolved.bundleId;
      runtime.log.logInfo(
        'App',
        '$bundleId ${runtime.log.dim('prebuilt .app')}',
      );
    } else {
      final buildMode = flutterBuildModeOf(
        debug: options.debug,
        profile: options.profile,
        release: options.release,
        defaultMode: FlutterBuildMode.release,
        usageException: usageException,
      );
      if (buildMode.isJit) {
        runtime.log.logWarn(
          'Debug (JIT) builds cannot launch on iOS without an attached '
          'debugger. Use --release (the default) or --profile for a '
          'standalone app.',
        );
      }
      final buildRuntime = features.flutterRuntime;
      final buildOptions = await buildRuntime.options.resolve(
        target: options.target,
        dartDefine: options.dartDefine,
        dartDefineFromFile: options.dartDefineFromFile,
        pub: options.pub,
        buildName: options.buildName,
        buildNumber: options.buildNumber,
        flavor: options.flavor,
        buildMode: buildMode,
        treeShakeIcons: options.treeShakeIcons,
        splitDebugInfo: options.splitDebugInfo,
        obfuscate: options.obfuscate,
        projectRoot: projectRoot,
      );
      final pack = await _pack(buildOptions);
      appPath = pack.appPath;
      bundleId = pack.bundleId;
      runtime.log.logInfo(
        'App',
        '$bundleId ${runtime.log.dim('${buildMode.name}/${buildMode.isPrecompiled ? 'AOT' : 'JIT'}')}',
      );
    }

    final installed = await _install(
      appPath: appPath,
      bundleId: bundleId,
      projectRoot: projectRoot,
    );
    runtime.log.logDone(
      'Installed ${installed.bundleId} on ${installed.deviceName}',
    );
  }
}
