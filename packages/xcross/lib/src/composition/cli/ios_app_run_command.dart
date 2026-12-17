// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/ios_app_build_command.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/models/hot_reload_config.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_precheck.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';

part 'ios_app_run_command.g.dart';

@internal
typedef FlutterRunPack =
    Future<PackResult> Function(FlutterBuildOptions options);

@internal
typedef FlutterRunDevice =
    Future<void> Function({
      required PackResult pack,
      required String? selector,
      required DeviceSearchMode mode,
      required CoreDeviceLaunchProfile launchProfile,
    });

@internal
typedef FlutterRunPrecheck =
    Future<PrecheckedDevice?> Function({
      required DeviceSearchMode mode,
      String? selector,
    });

/// Shared iOS app run options.
@internal
@CliOptions()
final class FlutterRunArgs extends CommonFlutterArgs {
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

  @CliOption(help: 'Initial route the app navigates to on launch.')
  late String? route;

  @CliOption(abbr: 'a', help: 'Pass arguments to the app main() (repeatable).')
  late List<String> dartEntrypointArgs;

  @CliOption(abbr: 'v', help: 'Verbose output.', negatable: false)
  late bool verbose;

  @CliOption(negatable: false, help: 'Run a debug (JIT) build (default).')
  late bool debug;

  @CliOption(
    negatable: false,
    help: 'Run an ahead-of-time compiled profile build, without hot reload.',
  )
  late bool profile;

  @CliOption(
    negatable: false,
    help: 'Run an ahead-of-time compiled release build, without hot reload.',
  )
  late bool release;
}

/// Shared iOS app build, device precheck, and launch lifecycle.
@internal
abstract base class IosAppRunCommand<T extends PlatformHostInterface>
    extends ParsedCommand<FlutterRunArgs, void> {
  IosAppRunCommand(this.runtime, this.pymd, {required this.sockets})
    : features = composePhysicalFeatures(runtime),
      _packOverride = null,
      _runDeviceOverride = null,
      _precheckOverride = null,
      _deviceOperationOverride = null;

  /// Replaces the build and the device run, so tests can observe what the
  /// command hands to each without a Flutter SDK or a device.
  @protected
  IosAppRunCommand.withSeams(
    this.runtime,
    this.pymd, {
    required this.sockets,
    required FlutterRunPack pack,
    FlutterRunDevice? runDevice,
    FlutterRunPrecheck? precheck,
    Future<DeviceRunOperation> Function()? deviceOperation,
  }) : features = composePhysicalFeatures(runtime),
       _packOverride = pack,
       _runDeviceOverride = runDevice,
       _precheckOverride =
           precheck ?? (deviceOperation == null ? _noPrecheck : null),
       _deviceOperationOverride = deviceOperation;

  static Future<PrecheckedDevice?> _noPrecheck({
    required DeviceSearchMode mode,
    String? selector,
  }) async => null;
  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateFlutterRunArgsParser(parser);
  @override
  FlutterRunArgs parseOptions(ArgResults results) =>
      _$parseFlutterRunArgsResult(results);

  final XcrossBuildFeatures<T> features;

  final XcrossRuntime<T> runtime;
  final Pymd pymd;
  final DeviceSockets sockets;
  final FlutterRunPack? _packOverride;
  final FlutterRunDevice? _runDeviceOverride;
  final FlutterRunPrecheck? _precheckOverride;
  final Future<DeviceRunOperation> Function()? _deviceOperationOverride;
  Future<DeviceRunOperation>? _operation;
  PrecheckedDevice? _prechecked;
  @override
  String get name => 'run';

  String? get _deviceSelector => options.udid ?? options.deviceId;

  /// `--usb`/`--wifi` win over `--device-connection`; changing that precedence
  /// changes which device an existing user command line targets.
  DeviceSearchMode get _searchMode => deviceSearchMode(
    usb: options.usb,
    wifi: options.wifi,
    deviceConnection: options.deviceConnection,
  );

  /// App-level arguments passed to the launched binary (`--route`, then any
  /// `--dart-entrypoint-args`).
  List<String> get _appArguments => [
    if (options.route case final route?) '--route=$route',
    ...options.dartEntrypointArgs,
  ];

  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  );

  Future<HotReloadConfig?> hotReloadConfig(
    FlutterBuildRuntime<T> buildRuntime,
    PackResult pack,
    FlutterBuildOptions buildOptions, {
    required bool verbose,
  });

  Future<void> _runDevice({
    required PackResult pack,
    required CoreDeviceLaunchProfile launchProfile,
  }) => (_runDeviceOverride ?? _runOnDevice)(
    pack: pack,
    selector: _deviceSelector,
    mode: _searchMode,
    launchProfile: launchProfile,
  );

  Future<DeviceRunOperation> _deviceOperation() => _operation ??=
      _deviceOperationOverride?.call() ??
      DeviceRunOperation.resolve(
        pymd,
        sockets: sockets,
        httpClients: runtime.signingHttpClients,
        connector: runtime.vmConnector,
        vmOutput: runtime.vmOutput,
        hostServices: runtime.appleHostServices,
        prompt: runtime.commandPrompt,
      );

  Future<PrecheckedDevice?> _precheckOnDevice({
    required DeviceSearchMode mode,
    String? selector,
  }) => _deviceOperation().then(
    (operation) => operation.precheck(selector: selector, mode: mode),
  );

  Future<void> _runOnDevice({
    required PackResult pack,
    required String? selector,
    required DeviceSearchMode mode,
    required CoreDeviceLaunchProfile launchProfile,
  }) async {
    final operation = await _deviceOperation();
    final prechecked = _prechecked;
    _prechecked = null;
    await operation.run(
      pack: pack,
      selector: selector,
      mode: mode,
      launchProfile: launchProfile,
      prechecked: prechecked,
    );
  }

  @override
  Future<void> run() async {
    final rest = argResults!.rest;
    if (rest.isNotEmpty) {
      usageException(
        'Unexpected arguments: ${rest.join(' ')}. '
        'Use --target to select the entry point.',
      );
    }
    if (options.verbose) runtime.log.setVerbose();

    final buildMode = flutterBuildModeOf(
      debug: options.debug,
      profile: options.profile,
      release: options.release,
      usageException: usageException,
    );
    final buildRuntime = features.flutterRuntime;
    final buildOptions = await buildRuntime.options.resolve(
      target: options.target,
      dartDefine: options.dartDefine,
      dartDefineFromFile: options.dartDefineFromFile,
      pub: options.pub,
      flavor: options.flavor,
      buildMode: buildMode,
    );
    final prechecked = await (_precheckOverride ?? _precheckOnDevice)(
      selector: _deviceSelector,
      mode: _searchMode,
    );
    _prechecked = prechecked;
    final pack =
        await (_packOverride?.call(buildOptions) ??
            packApp(
              buildRuntime,
              runtime.host.paths.context.current,
              buildOptions,
            ));

    final hotReload = buildMode.isPrecompiled
        ? null
        : await hotReloadConfig(
            buildRuntime,
            pack,
            buildOptions,
            verbose: options.verbose,
          );
    if (hotReload == null &&
        buildMode.isJit &&
        runtime.runner.effectiveEnvironment['XCROSS_DAP'] == '1') {
      throw XcrossError(
        'DAP launch requires the Flutter frontend_server artifacts '
        'needed for hot reload.',
      );
    }

    final mode = buildMode.isPrecompiled
        ? '${buildMode.name}/AOT'
        : hotReload != null
        ? 'debug/JIT, hot reload'
        : 'debug/JIT, attached via CoreDevice';
    runtime.log.logInfo('App', '${pack.bundleId} ${runtime.log.dim(mode)}');

    await _runDevice(
      pack: pack,
      launchProfile: CoreDeviceLaunchProfile.flutter(
        buildMode: buildMode,
        arguments: _appArguments,
        hotReload: hotReload,
      ),
    );
  }
}
