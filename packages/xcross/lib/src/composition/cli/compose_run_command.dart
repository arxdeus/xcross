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
import 'package:xcross/src/composition/cli/compose_build_command.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/compose/models/compose_build_options.dart';
import 'package:xcross/src/shared/compose/watch/compose_watch_session.dart';
import 'package:xcross/src/shared/compose/watch/kotlin_source_watcher.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_precheck.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';

part 'compose_run_command.g.dart';

@internal
typedef ComposeRunDevice =
    Future<void> Function({
      required PackResult pack,
      required String? selector,
      required DeviceSearchMode mode,
      required CoreDeviceLaunchProfile launchProfile,
      Future<bool> Function()? onRestartRequested,
    });

@internal
typedef ComposeRunPrecheck =
    Future<PrecheckedDevice?> Function({
      required DeviceSearchMode mode,
      String? selector,
    });

@internal
final class ComposeDeviceSession {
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

@internal
@CliOptions()
final class ComposeRunArgs {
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
    help:
        'Override CFBundleIdentifier. An App ID your team already owns is '
        'signed as-is, keeping Sign in with Apple, passkeys and push.',
  )
  late String? bundleId;

  @CliOption(abbr: 'a', help: 'Pass arguments to the app main() (repeatable).')
  late List<String> appArgument;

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

  @CliOption(
    help:
        'Watch Kotlin sources and rebuild, reinstall, and relaunch on "r". '
        'Kotlin/Native is AOT-compiled, so this is a fast restart, not an '
        'in-place hot reload.',
    negatable: false,
  )
  late bool watch;

  @CliOption(abbr: 'v', help: 'Verbose output.', negatable: false)
  late bool verbose;
}

@internal
final class ComposeRunCommand<T extends PlatformHostInterface>
    extends ParsedCommand<ComposeRunArgs, void> {
  ComposeRunCommand(
    XcrossRuntime<T> runtime,
    Pymd pymd, {
    required DeviceSockets sockets,
  }) : this._withRuntime(
         runtime,
         pymd,
         sockets,
         composePhysicalFeatures(runtime),
         ComposeDeviceSession(),
       );

  ComposeRunCommand._withRuntime(
    XcrossRuntime<T> runtime,
    Pymd pymd,
    DeviceSockets sockets,
    XcrossBuildFeatures<T> features,
    ComposeDeviceSession session,
  ) : this.withSeams(
        log: runtime.log,
        files: runtime.host.fileSystem,
        projectRoot: runtime.host.paths.context.current,
        packOperation:
            ({
              required options,
              required requireRunnableApp,
              required targetPlatform,
            }) => features.composeOperation.pack(
              options: options,
              requireRunnableApp: requireRunnableApp,
            ),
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
  factory ComposeRunCommand.withDeviceOperation({
    required Log log,
    required HostFileSystemInterface files,
    required String projectRoot,
    required ComposeCliPackOperation packOperation,
    required Future<DeviceRunOperation> Function() resolveOperation,
    ComposeDeviceSession? session,
  }) {
    final deviceSession = session ?? ComposeDeviceSession();
    return ComposeRunCommand.withSeams(
      log: log,
      files: files,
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

  ComposeRunCommand.withSeams({
    required this.log,
    required this.files,
    required this.projectRoot,
    required ComposeCliPackOperation packOperation,
    required ComposeRunDevice runDevice,
    ComposeRunPrecheck? precheck,
  }) : _packOperation = packOperation,
       _runDevice = runDevice,
       _precheck = precheck;
  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateComposeRunArgsParser(parser);
  @override
  ComposeRunArgs parseOptions(ArgResults results) =>
      _$parseComposeRunArgsResult(results);

  final HostFileSystemInterface files;
  final String projectRoot;
  final Log log;
  final ComposeCliPackOperation _packOperation;
  final ComposeRunDevice _runDevice;
  final ComposeRunPrecheck? _precheck;

  @override
  String get name => 'run';

  @override
  String get description =>
      'Build, install, and run a Compose Multiplatform iOS app on a device.';

  String? get _deviceSelector => options.udid ?? options.deviceId;

  DeviceSearchMode get _searchMode => deviceSearchMode(
    usb: options.usb,
    wifi: options.wifi,
    deviceConnection: options.deviceConnection,
  );

  @override
  Future<void> run() async {
    if (options.verbose) log.setVerbose();
    await _precheck?.call(selector: _deviceSelector, mode: _searchMode);
    final pack = await _packOperation(
      options: ComposeBuildOptions(
        bundleId: options.bundleId,
        entry: options.entry,
        iosAppDir: options.iosAppDir,
      ),
      requireRunnableApp: true,
      targetPlatform: 'iphone',
    );
    log.logInfo(
      'App',
      '${pack.bundleId} ${log.dim('native, attached via CoreDevice')}',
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
      'Kotlin sources '
          '${log.dim('press r to rebuild and restart, q to quit')}',
    );
    final session = ComposeWatchSession(
      log: log,
      watcher: KotlinSourceWatcher(
        pack.projectRoot ?? projectRoot,
        files: files,
        iosAppDir: options.iosAppDir,
      ),
      rebuild: () => _packOperation(
        options: ComposeBuildOptions(
          bundleId: options.bundleId,
          entry: options.entry,
          iosAppDir: options.iosAppDir,
        ),
        requireRunnableApp: true,
        targetPlatform: 'iphone',
      ),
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
}
