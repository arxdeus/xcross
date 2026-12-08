// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/flutter_build_command.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/build/hot_reload_setup.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/sim/sim_locator.dart';
import 'package:xcross/src/shared/sim/sim_run.dart';
import 'package:xcross/src/shared/sim/sim_window.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';

part 'flutter_run_command.g.dart';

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
typedef FlutterRunSim = Future<void> Function(SimRunRequest request);

/// Options for `xcross flutter run`.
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

  @CliOption(help: 'Run the iOS release build in the simulator on this PC.')
  late String? sim;

  @CliOption(
    help: 'With --sim: run this .app or .ipa (full path) instead of building.',
  )
  late String? useApplicationBinary;

  @CliOption(help: 'Development: the simulator head folder.')
  late String? simHome;

  @CliOption(help: 'The simulator data folder.')
  late String? simData;
}

/// `xcross flutter run` — build, sign, install, launch, and hot-reload a
/// Flutter app on a connected iOS 17+ device.
///
/// Debug builds (the default) launch with hot reload; `--profile` and
/// `--release` run ahead-of-time compiled code without it.
@internal
final class FlutterRunCommand<T extends PlatformHostInterface>
    extends ParsedCommand<FlutterRunArgs, void> {
  FlutterRunCommand(this.runtime, this.pymd, {required this.sockets})
    : features = composePhysicalFeatures(runtime),
      _packOverride = null,
      _runDeviceOverride = null,
      _runSimOverride = null;

  /// Replaces the build and the device run, so tests can observe what the
  /// command hands to each without a Flutter SDK or a device.
  @visibleForTesting
  FlutterRunCommand.withSeams(
    this.runtime,
    this.pymd, {
    required this.sockets,
    required FlutterRunPack pack,
    required FlutterRunDevice runDevice,
    FlutterRunSim? runSim,
  }) : features = composePhysicalFeatures(runtime),
       _packOverride = pack,
       _runDeviceOverride = runDevice,
       _runSimOverride = runSim;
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
  final FlutterRunSim? _runSimOverride;
  static bool shouldUseCoreDevice(int? osMajor) =>
      osMajor == null || osMajor >= 17;

  @override
  String get name => 'run';

  @override
  String get description =>
      'Build, install, and run a Flutter iOS app on a device.';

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

  Future<PackResult> _pack(FlutterBuildOptions buildOptions) =>
      _packOverride?.call(buildOptions) ??
      FlutterPackOperation.pack(
        projectRoot: runtime.host.paths.context.current,
        runtime: features.flutterRuntime,
        options: buildOptions,
      );

  Future<void> _runDevice({
    required PackResult pack,
    required CoreDeviceLaunchProfile launchProfile,
  }) => (_runDeviceOverride ?? _runOnDevice)(
    pack: pack,
    selector: _deviceSelector,
    mode: _searchMode,
    launchProfile: launchProfile,
  );

  Future<void> _runOnDevice({
    required PackResult pack,
    required String? selector,
    required DeviceSearchMode mode,
    required CoreDeviceLaunchProfile launchProfile,
  }) async {
    final operation = await DeviceRunOperation.resolve(
      pymd,
      sockets: sockets,
      httpClients: runtime.signingHttpClients,
      connector: runtime.vmConnector,
      vmOutput: runtime.vmOutput,
      hostServices: runtime.appleHostServices,
      prompt: runtime.commandPrompt,
    );
    await operation.run(
      pack: pack,
      selector: selector,
      mode: mode,
      launchProfile: launchProfile,
    );
  }

  @override
  Future<void> run() async {
    if (options.verbose) runtime.log.setVerbose();
    if (options.sim case final device?) {
      await _runSimulator(device);
      return;
    }
    if (options.useApplicationBinary != null) {
      usageException('--use-application-binary works with --sim only.');
    }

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
    final pack = await _pack(buildOptions);

    final hotReload = buildMode.isPrecompiled
        ? null
        : await HotReloadSetup.buildHotReloadConfig(
            projectRoot: runtime.host.paths.context.current,
            runtime: buildRuntime,
            target: buildOptions.target,
            dartDefines: pack.dartDefines,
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

  Future<void> _runSimulator(String device) async {
    if (options.debug || options.profile) {
      usageException(
        'The simulator runs release builds for now. Debug (hot reload) and '
        'profile builds come in a later version. Remove '
        '${options.debug ? '--debug' : '--profile'}.',
      );
    }
    if (_deviceSelector != null || options.usb || options.wifi) {
      usageException(
        '--sim does not use a connected iPhone. Remove --device-id, --udid, '
        '--usb and --wifi.',
      );
    }
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$').hasMatch(device)) {
      usageException('"$device" is not a device profile id. Use A or B.');
    }
    final paths = runtime.host.paths.context;
    final binary = options.useApplicationBinary;
    if (binary != null && !paths.isAbsolute(binary)) {
      usageException('--use-application-binary needs the full path.');
    }
    final runSim = _runSimOverride;
    final SimInstall? install;
    final locator = _simLocator();
    try {
      install = runSim == null ? locator.locate() : null;
    } on SimUnavailable catch (error) {
      throw XcrossCommandError(error.message, exitCode: 5);
    }

    final String app;
    if (binary != null) {
      app = binary;
    } else {
      final buildOptions = await features.flutterRuntime.options.resolve(
        target: options.target,
        dartDefine: options.dartDefine,
        dartDefineFromFile: options.dartDefineFromFile,
        pub: options.pub,
        flavor: options.flavor,
        buildMode: FlutterBuildMode.release,
      );
      app = (await _pack(buildOptions)).appPath;
    }
    final request = SimRunRequest(
      app: app,
      device: device,
      dataFolder: locator.dataFolder(
        option: options.simData,
        cacheRoot: runtime.host.paths.cacheRoot,
      ),
      background: locator.background,
    );
    try {
      await (runSim ?? (request) => _runInSimulator(install!, request))(
        request,
      );
    } on SimRunFailed catch (error) {
      throw XcrossCommandError(error.message, exitCode: error.exitCode);
    }
  }

  SimLocator _simLocator() => SimLocator(
    fileSystem: runtime.host.fileSystem,
    paths: runtime.host.paths.context,
    environment: runtime.runner.effectiveEnvironment,
    executable: runtime.executable,
    supported: runtime.host is WindowsHostInterface,
    homeOption: options.simHome,
  );

  Future<void> _runInSimulator(SimInstall install, SimRunRequest request) {
    runtime.log.logInfo('Simulator', '${install.window} (${install.layout})');
    final runner = SimSessionRunner(
      install: install,
      start: (window, arguments) async => IoSimWindowProcess(
        await runtime.host.processes.start(window, arguments),
      ),
      event: _simEmit,
    );
    return runner.run(
      request,
      input: runtime.runner.sharedStdin
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter()),
      interrupts: ProcessSignal.sigint.watch().map((_) {}),
    );
  }

  void _simEmit(String type, Map<String, Object?> fields) {
    if (_simEventsEnabled) {
      runtime.log.output.write(
        '${jsonEncode({'v': 1, 'type': type, ...fields})}\n',
      );
      return;
    }
    if (simDescribe(type, fields) case final line?) {
      runtime.log.logInfo('Simulator', line);
    }
  }

  bool get _simEventsEnabled =>
      runtime.runner.effectiveEnvironment['XCROSS_EVENTS'] == 'ndjson';
}
