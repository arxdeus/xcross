// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/composition/cli/swift_backend_option.dart';
import 'package:xcross/src/composition/cli/swift_build_command.dart';
import 'package:xcross/src/composition/cli/swift_simulator.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcworkspace_reader.dart';
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_watch_session.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_precheck.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';

part 'swift_run_command.g.dart';

@internal
typedef SwiftRunDevice =
    Future<void> Function({
      required PackResult pack,
      required String? selector,
      required DeviceSearchMode mode,
      required CoreDeviceLaunchProfile launchProfile,
      Future<bool> Function()? onRestartRequested,
    });

@internal
typedef SwiftRunPrecheck =
    Future<PrecheckedDevice?> Function({
      required DeviceSearchMode mode,
      String? selector,
    });

/// Caches the prechecked device across the initial `xcross swift run` pass
/// while clearing it afterwards so `--watch` restarts re-resolve fresh.
@internal
final class SwiftDeviceSession {
  Future<DeviceRunOperation>? operation;
  PrecheckedDevice? prechecked;

  Future<PrecheckedDevice> precheck({
    required Future<DeviceRunOperation> Function() resolveOperation,
    required DeviceSearchMode mode,
    String? selector,
  }) async {
    final op = await (operation ??= resolveOperation());
    return prechecked = await op.precheck(selector: selector, mode: mode);
  }

  Future<void> run({
    required Future<DeviceRunOperation> Function() resolveOperation,
    required PackResult pack,
    required String? selector,
    required DeviceSearchMode mode,
    required CoreDeviceLaunchProfile launchProfile,
    Future<bool> Function()? onRestartRequested,
  }) async {
    final op = await (operation ??= resolveOperation());
    final cached = prechecked;
    prechecked = null;
    await op.run(
      pack: pack,
      selector: selector,
      mode: mode,
      launchProfile: launchProfile,
      onRestartRequested: onRestartRequested,
      prechecked: cached,
    );
  }
}

/// Options for `xcross swift run`.
@internal
@CliOptions()
final class SwiftRunArgs {
  @CliOption(
    defaultsTo: 'iphone',
    allowed: ['iphone', 'simulator'],
    help: 'Target platform. Simulator requires --udid of a booted simulator.',
  )
  late String targetPlatform;

  @swiftBackendOption
  late String? swiftBackend;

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

  @CliOption(
    defaultsTo: SwiftConfiguration.debug,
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

  @CliOption(abbr: 'a', help: 'Pass arguments to the app main() (repeatable).')
  late List<String> appArgument;

  @CliOption(
    abbr: 'w',
    help:
        'Watch Swift/Xcode sources and rebuild, reinstall, and relaunch on "r".',
    negatable: false,
  )
  late bool watch;

  @CliOption(abbr: 'v', help: 'Verbose output.', negatable: false)
  late bool verbose;
}

/// `xcross swift run` — build, install, and run a SwiftPM or Xcode iOS app on
/// a connected device.
@internal
final class SwiftRunCommand<T extends PlatformHostInterface>
    extends ParsedCommand<SwiftRunArgs, void> {
  SwiftRunCommand(
    XcrossRuntime<T> runtime,
    Pymd pymd, {
    required DeviceSockets sockets,
  }) : this._withRuntime(runtime, pymd, sockets, SwiftDeviceSession());

  SwiftRunCommand._withRuntime(
    XcrossRuntime<T> runtime,
    Pymd pymd,
    DeviceSockets sockets,
    SwiftDeviceSession session,
  ) : this.withSeams(
        log: runtime.log,
        simctl: simulatorTool(runtime.runner),
        files: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
        projectRoot: runtime.host.paths.context.current,
        packOperation: ({required options, required targetPlatform}) =>
            composeBuildFeatures(
              targetPlatform,
              runtime,
              swiftBackend: options.swiftBackend,
            ).swiftAppOperation.pack(options: options),
        runDevice:
            ({
              required pack,
              required selector,
              required mode,
              required launchProfile,
              onRestartRequested,
            }) => session.run(
              resolveOperation: () => DeviceRunOperation.resolve(
                pymd,
                sockets: sockets,
                httpClients: runtime.signingHttpClients,
                connector: runtime.vmConnector,
                vmOutput: runtime.vmOutput,
                hostServices: runtime.appleHostServices,
                prompt: runtime.commandPrompt,
              ),
              pack: pack,
              selector: selector,
              mode: mode,
              launchProfile: launchProfile,
              onRestartRequested: onRestartRequested,
            ),
        precheck: ({required mode, selector}) => session.precheck(
          resolveOperation: () => DeviceRunOperation.resolve(
            pymd,
            sockets: sockets,
            httpClients: runtime.signingHttpClients,
            connector: runtime.vmConnector,
            vmOutput: runtime.vmOutput,
            hostServices: runtime.appleHostServices,
            prompt: runtime.commandPrompt,
          ),
          selector: selector,
          mode: mode,
        ),
      );

  @visibleForTesting
  factory SwiftRunCommand.withDeviceOperation({
    required Log log,
    required HostFileSystemInterface files,
    required p.Context paths,
    required String projectRoot,
    required SwiftCliPackOperation packOperation,
    required Future<DeviceRunOperation> Function() resolveOperation,
    SwiftDeviceSession? session,
  }) {
    final deviceSession = session ?? SwiftDeviceSession();
    return SwiftRunCommand.withSeams(
      log: log,
      files: files,
      paths: paths,
      projectRoot: projectRoot,
      packOperation: packOperation,
      runDevice:
          ({
            required pack,
            required selector,
            required mode,
            required launchProfile,
            onRestartRequested,
          }) => deviceSession.run(
            resolveOperation: resolveOperation,
            pack: pack,
            selector: selector,
            mode: mode,
            launchProfile: launchProfile,
            onRestartRequested: onRestartRequested,
          ),
      precheck: ({required mode, selector}) => deviceSession.precheck(
        resolveOperation: resolveOperation,
        mode: mode,
        selector: selector,
      ),
    );
  }

  SwiftRunCommand.withSeams({
    required this.log,
    required this.files,
    required this.paths,
    required this.projectRoot,
    required SwiftCliPackOperation packOperation,
    required SwiftRunDevice runDevice,
    SwiftRunPrecheck? precheck,
    Simctl? simctl,
  }) : _simctl = simctl,
       _packOperation = packOperation,
       _runDevice = runDevice,
       _precheck = precheck;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateSwiftRunArgsParser(parser);

  @override
  SwiftRunArgs parseOptions(ArgResults results) =>
      _$parseSwiftRunArgsResult(results);

  final HostFileSystemInterface files;
  final p.Context paths;
  final String projectRoot;
  final Log log;
  final SwiftCliPackOperation _packOperation;
  final Simctl? _simctl;
  final SwiftRunDevice _runDevice;
  final SwiftRunPrecheck? _precheck;

  @override
  String get name => 'run';

  @override
  String get description =>
      'Build, install, and run a SwiftPM or Xcode iOS app on a device or simulator.';

  String? get _deviceSelector => options.udid ?? options.deviceId;

  DeviceSearchMode get _searchMode => deviceSearchMode(
    usb: options.usb,
    wifi: options.wifi,
    deviceConnection: options.deviceConnection,
  );

  @override
  Future<void> run() async {
    if (options.verbose) log.setVerbose();
    final simulator = options.targetPlatform == 'simulator';
    String? simulatorId;
    if (simulator) {
      simulatorId = await checkSimulator(argResults!, _simctl!, usageException);
    } else {
      await _precheck?.call(selector: _deviceSelector, mode: _searchMode);
    }
    final buildOptions = SwiftBuildOptions(
      configuration: options.configuration,
      swiftBackend: options.swiftBackend,
      projectPath: options.project,
      scheme: options.scheme,
      product: options.product,
      bundleId: options.bundleId,
      appName: options.appName,
    );
    final pack = await _packOperation(
      options: buildOptions,
      targetPlatform: options.targetPlatform,
    );
    if (simulatorId != null) {
      await _simctl!(['install', simulatorId, pack.appPath]);
      await _simctl([
        'launch',
        '--terminate-running-process',
        simulatorId,
        pack.bundleId,
        ...options.appArgument,
      ]);
      log.logDone('Launched ${pack.bundleId} on simulator $simulatorId');
      return;
    }
    log.logInfo(
      'App',
      '${pack.bundleId} '
          '${log.dim('${options.configuration.name}, native, attached via CoreDevice')}',
    );
    final profile = CoreDeviceLaunchProfile.native(
      arguments: options.appArgument,
    );
    if (!options.watch) {
      await _runDevice(
        pack: pack,
        selector: _deviceSelector,
        mode: _searchMode,
        launchProfile: profile,
      );
      return;
    }

    log.logInfo(
      'Watching',
      'Swift/Xcode sources '
          '${log.dim('press r to rebuild and restart, q to quit')}',
    );
    final watchRoot = paths.normalize(pack.projectRoot ?? projectRoot);
    final session = SwiftWatchSession(
      log: log,
      watcher: SwiftSourceWatcher(
        watchRoot,
        fileSystem: files,
        paths: paths,
        searchRoots: _watchSearchRoots(watchRoot),
      ),
      rebuild: () =>
          _packOperation(options: buildOptions, targetPlatform: 'iphone'),
      runSession: ({required pack, required onRestartRequested}) => _runDevice(
        pack: pack,
        selector: _deviceSelector,
        mode: _searchMode,
        launchProfile: profile,
        onRestartRequested: onRestartRequested,
      ),
    );
    await session.run(pack);
  }

  List<String>? _watchSearchRoots(String watchRoot) {
    final rawProject = options.project?.trim();
    if (rawProject == null || rawProject.isEmpty) return null;

    final resolved = paths.isAbsolute(rawProject)
        ? paths.normalize(rawProject)
        : paths.normalize(paths.join(watchRoot, rawProject));
    final lowerBase = paths.basename(resolved).toLowerCase();
    final isBundleOrManifest =
        lowerBase == 'package.swift' ||
        (lowerBase.startsWith('package@swift-') &&
            lowerBase.endsWith('.swift')) ||
        lowerBase.endsWith('.xcodeproj') ||
        lowerBase.endsWith('.xcworkspace');

    final containerDir =
        (isBundleOrManifest || files.file(resolved).existsSync())
        ? paths.dirname(resolved)
        : resolved;

    final watchCanonical = paths.canonicalize(watchRoot);
    final roots = <String>[watchRoot];
    final seenCanonical = <String>{watchCanonical};

    void addIfOutsideWatchRoot(String candidateDir) {
      final normalized = paths.normalize(candidateDir);
      final canonical = paths.canonicalize(normalized);
      if (canonical == watchCanonical ||
          paths.isWithin(watchCanonical, canonical)) {
        return;
      }
      if (seenCanonical.add(canonical)) {
        roots.add(normalized);
      }
    }

    addIfOutsideWatchRoot(containerDir);
    if (lowerBase.endsWith('.xcworkspace')) {
      final ws = XcworkspaceReader(files, paths).tryRead(resolved);
      if (ws != null) {
        for (final projPath in ws.xcodeprojPaths) {
          addIfOutsideWatchRoot(paths.dirname(projPath));
        }
      }
    }

    return roots.length == 1 ? null : roots;
  }
}
