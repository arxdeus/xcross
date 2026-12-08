// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/tui/tui.dart';
import 'package:completion/completion.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/target/iphone/device/device_prepare.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd_devices.dart';
import 'package:dart_mobile_device/target/iphone/diagnostics/pymd_device_diagnostics.dart';
import 'package:darwin_sdk_kit/shared/errors/errors.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/cache_command.dart';
import 'package:xcross/src/composition/cli/compose_command.dart';
import 'package:xcross/src/composition/cli/doctor_sections.dart';
import 'package:xcross/src/composition/cli/flutter_command.dart';
import 'package:xcross/src/composition/cli/install_command.dart';
import 'package:xcross/src/composition/cli/sign_command.dart';
import 'package:xcross/src/composition/cli/upload_command.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/composition/xcross_application.dart';
import 'package:xcross/src/shared/cli/basic/auth_command.dart';
import 'package:xcross/src/shared/cli/basic/completion_command.dart';
import 'package:xcross/src/shared/cli/basic/config_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_environment_checks.dart';
import 'package:xcross/src/shared/cli/basic/inspect_command.dart';
import 'package:xcross/src/shared/cli/basic/sdk_command.dart';
import 'package:xcross/src/shared/cli/basic/setup_command.dart';
import 'package:xcross/src/shared/cli/basic/update_command.dart';
import 'package:xcross/src/shared/cli/ide/ide_command.dart';
import 'package:xcross/src/shared/cli/ide/xcross_executable.dart';
import 'package:xcross/src/shared/cli/internal/xcross_runner.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/config/config_path_shadow.dart';
import 'package:xcross/src/shared/config/config_store.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/update/install_layout.dart';
import 'package:xcross/src/shared/update/self_update.dart';
import 'package:xcross/src/shared/update/update_check.dart';
import 'package:xcross/src/target/iphone/cli/basic/tunnel_command.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/ddi_locator.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/iphone/device/legacy_device_launcher.dart';

/// Namespace for building and running the xcross CLI.
@internal
abstract final class XcrossCli {
  static CommandRunner<void> buildRunner<T extends PlatformHostInterface>(
    XcrossApplication<T> application, {
    required TuiTerminal configTerminal,
    Iterable<String> excludedCommands = const [],
  }) {
    final runtime = application.runtime;
    final pymd = application.pymd;
    final excluded = excludedCommands
        .map((command) => command.trim().toLowerCase())
        .toSet();
    final runner = XcrossRunner(
      runtime.log,
      'xcross',
      'Build and run Flutter and Compose Multiplatform iOS apps without Xcode.',
    );
    final physical = composePhysicalFeatures(runtime);
    final environmentChecks = DoctorEnvironmentChecks(
      createAppleHttpClient: runtime.createAppleHttpClient,
      hostPlatform: runtime.host,
      runner: runtime.runner,
      repository: runtime.sdkRepository,
      toolchain: runtime.darwinToolchain,
      deviceDiagnostics: PymdDeviceDiagnostics(pymd),
      buildPlatform: physical.target.buildPlatform,
      appleHostServices: runtime.appleHostServices,
      sdkMismatch: runtime.sdkInstall.hostToolchainMismatch,
      sdkToolchainIdentity: runtime.sdkInstall.hostToolchainIdentity,
      minimumSwift: runtime.operations.minimumSwift,
      swiftInstallGuidance: runtime.operations.swiftInstallGuidance,
      swiftEnvironmentChecks: runtime.operations.swiftEnvironment.doctorChecks,
    );
    final doctor = DoctorSections(runtime, environment: environmentChecks);
    final ideLauncher = XcrossIdeLauncher(
      host: runtime.host,
      log: runtime.log,
      executable: runtime.executable,
      configPath: runtime.config.configPath,
      flutterRoot:
          runtime.config.roots?.flutterSdk ??
          runtime.config.config?.environment['FLUTTER_ROOT'] as String?,
      declarative: runtime.config.isConfigured,
    );
    final commands = <Command<void>>[
      SignCommand(
        fileSystem: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
        temporaryRoot: runtime.host.paths.temporaryRoot,
        write: runtime.log.output.write,
        connectedDevices: () async => [
          for (final device in await PymdDevices(
            pymd,
          ).devices(mode: DeviceSearchMode.usb))
            device.udid,
        ],
        signApp:
            ({
              required appPath,
              required bundleId,
              required deviceUdids,
            }) async {
              final operation = await DeviceRunOperation.resolve(
                pymd,
                sockets: application.sockets,
                httpClients: runtime.signingHttpClients,
                connector: runtime.vmConnector,
                vmOutput: runtime.vmOutput,
                hostServices: runtime.appleHostServices,
                prompt: runtime.commandPrompt,
              );
              final signedId = await operation.backend.signForDevices(
                appPath,
                deviceUdids: deviceUdids,
                bundleId: bundleId,
              );
              return signedId;
            },
      ),
      InstallCommand(
        fileSystem: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
        temporaryRoot: runtime.host.paths.temporaryRoot,
        installOnDevice:
            ({
              required appPath,
              required bundleId,
              required udid,
              required ddiDirectory,
              required launch,
              required resign,
            }) async {
              final operation = await DeviceRunOperation.resolve(
                pymd,
                sockets: application.sockets,
                httpClients: runtime.signingHttpClients,
                connector: runtime.vmConnector,
                vmOutput: runtime.vmOutput,
                hostServices: runtime.appleHostServices,
                prompt: runtime.commandPrompt,
              );
              final legacyLauncher = LegacyDeviceLauncher(
                run: pymd.run,
                log: runtime.log,
              );
              final ddiLocator = DdiLocator(
                fileSystem: runtime.host.fileSystem,
                paths: runtime.host.paths.context,
                environment: runtime.runner.effectiveEnvironment,
              );
              if (resign && launch) {
                await operation.run(
                  pack: PackResult(outputPath: appPath, bundleId: bundleId),
                  selector: udid,
                  mode: DeviceSearchMode.usb,
                  launchProfile: const CoreDeviceLaunchProfile.native(),
                  legacyLauncher: legacyLauncher,
                  ddiLocator: ddiLocator,
                  ddiDirectory: ddiDirectory,
                );
                return;
              }
              final device = await operation.backend.resolveDevice(
                selector: udid,
                mode: DeviceSearchMode.usb,
              );
              if (resign) {
                await operation.backend.install(
                  appPath,
                  device: device,
                  bundleId: bundleId,
                );
              } else {
                await PymdDevices(pymd).install(
                  appPath,
                  udid: device.udid,
                  overTunnel: device.source == DeviceSource.tunneld,
                );
                if (launch) {
                  await operation.launchInstalled(
                    device: device,
                    bundleId: bundleId,
                    profile: const CoreDeviceLaunchProfile.native(),
                    legacyLauncher: legacyLauncher,
                    ddiLocator: ddiLocator,
                    ddiDirectory: ddiDirectory,
                  );
                  return;
                }
              }
              runtime.log.logInfo(
                'Installed',
                '$bundleId (open it from its icon)',
              );
            },
      ),
      FlutterCommand(
        runtime,
        pymd,
        application.sockets,
        doctorCommand: DoctorCommand(
          framework: 'Flutter',
          sections: doctor.flutter,
          log: runtime.log,
        ),
      ),
      ComposeCommand(
        runtime,
        pymd,
        application.sockets,
        doctorCommand: DoctorCommand(
          framework: 'Compose',
          sections: doctor.compose,
          log: runtime.log,
        ),
      ),
      TunnelCommand(DevicePrepare(pymd)),
      ConfigCommand(
        terminal: configTerminal,
        writeLine: runtime.log.output.stdout,
        store: XcrossConfigStore(runtime.host, policy: runtime.configPolicy),
        validateWarnings: ConfigPathShadowCheck(
          runner: runtime.runner,
          toolchain: runtime.darwinToolchain,
          iosSysroot: () async {
            final sdk = runtime.sdkRepository.current();
            return sdk == null
                ? null
                : runtime.sdkRepository.iosSdk(
                    sdk,
                    target: physical.target.buildPlatform,
                  );
          },
        ).warnings,
        writeWarning: runtime.log.logWarn,
      ),
      SetupCommand(
        host: runtime.host,
        runner: runtime.runner,
        scriptHost: runtime.operations.setupScript,
        createHttpClient: runtime.createHttpClient,
        commandPrompt: runtime.commandPrompt,
        configStore: XcrossConfigStore(
          runtime.host,
          policy: runtime.configPolicy,
        ),
        setupSource: runtime.config.config?.setup,
        manifestSource: runtime.config.config?.setupManagers,
      ),
      AuthCommand(
        commandPrompt: runtime.commandPrompt,
        createHttpClient: runtime.createAppleHttpClient,
        log: runtime.log,
        hostServices: runtime.appleHostServices,
      ),
      UploadCommand(
        log: runtime.log,
        hostServices: runtime.appleHostServices,
        createHttpClient: runtime.createAppleHttpClient,
      ),
      SdkCommand(runtime.sdkInstall),
      composeCacheCommand(runtime),
      IdeCommand(ideLauncher),
      UpdateCommand(runtime),
      CompletionCommand(write: runtime.log.output.write),
      InspectCommand(
        fileSystem: runtime.host.fileSystem,
        write: runtime.log.output.write,
      ),
    ];
    for (final command in commands) {
      if (!excluded.contains(command.name.toLowerCase())) {
        runner.addCommand(command);
      }
    }
    return runner;
  }

  /// Entry point used by `bin/xcross.dart`.
  static Future<int> run<T extends PlatformHostInterface>(
    List<String> args,
    XcrossApplication<T> application, {
    required TuiTerminal configTerminal,
  }) async {
    final runtime = application.runtime;
    final excludedCommands =
        runtime.config.config?.excludedCommands ?? const <String>{};
    final runner = buildRunner(
      application,
      configTerminal: configTerminal,
      excludedCommands: excludedCommands,
    );
    _completeArgs(args, runner);
    final ownsStdout = ownsMachineStdout(args, runner);
    if (!ownsStdout) _printCredits(runtime.log);

    final updateCheck = UpdateCheck(
      runtime.host,
      log: runtime.log,
      releaseLookup: runtime.releaseLookup,
      outputHasTerminal: runtime.outputHasTerminal,
    );
    final checkUpdates = updateCheck.isEnabled(ownsStdout: ownsStdout);
    if (checkUpdates) updateCheck.printHintFromCache();

    try {
      await runner.run(args);
      return 0;
    } on UsageException catch (e) {
      runtime.log.output.stderr('$e');
      return 64;
    } on Object catch (error, stackTrace) {
      runtime.log.output.stderr(formatFailure(error, stackTrace));
      return 1;
    } finally {
      // After the command, never before: neither of these is worth a millisecond
      // of startup latency, and the sweep is deliberately not tied to the
      // update-check opt-out, which says nothing about disk hygiene.
      try {
        if (!SelfUpdate.isVerificationProcess(
          runtime.runner.effectiveEnvironment,
        )) {
          SelfUpdate(
            host: runtime.host,
            runner: runtime.runner,
            policy: runtime.operations.update,
            downloader: runtime.downloader,
          ).sweepStaleBackups(
            InstallLayout.resolve(runtime.executable, host: runtime.host),
          );
        }
      } on Object {
        // Best effort cleanup. Update completion should not be blocked by stale backup cleanup.
      }
      if (checkUpdates) await updateCheck.refreshIfStale();
    }
  }

  /// Intercepts the shell-driven `xcross completion -- ...` hook and prints
  /// suggestions; calls `exit()` internally and never returns in that case.
  static void _completeArgs(List<String> args, CommandRunner<void> runner) {
    try {
      tryArgsCompletion(args, runner.argParser);
    } on FormatException {
      // Swallow so `runner.run` reports the bad flag as a UsageException
      // instead of a raw stack trace.
    }
  }

  /// Both completion and DAP own stdout as a machine protocol; a credits line
  /// corrupts either stream.
  static bool ownsMachineStdout(List<String> args, CommandRunner<void> runner) {
    try {
      final command = runner.argParser.parse(args).command;
      return command?.name == 'completion' ||
          command?.name == 'flutter' && command?.command?.name == 'dap' ||
          command?.name == 'inspect' && command?['json'] == true;
    } on FormatException {
      return false;
    }
  }

  /// One-line credits banner printed before every command dispatch.
  static void _printCredits(Log log) {
    if (!log.ansi.useAnsi) return;
    final a = log.ansi;
    // log.dim (SGR 2) instead of Ansi.subtle: cli_util's gray (`1;30`) maps to
    // the background color on many dark palettes and rendered invisible.
    log.logStatus(
      '${a.bold}${a.magenta}xcross${a.none}'
      ' ${log.dim('· github.com/arxdeus/xcross')}'
      '\n',
    );
  }

  /// Formats errors consistently for the CLI entrypoint and command runner.
  /// User-facing errors omit a Dart stack trace; unexpected failures retain it.
  static String formatFailure(Object error, StackTrace stackTrace) {
    return switch (error) {
      CliError(:final message) ||
      AppleError(:final message) ||
      DarwinSdkError(:final message) ||
      TunnelError(:final message) ||
      XcrossBuildError(:final message) ||
      XcrossError(:final message) => 'error: $message',
      XcrossConfigException(:final message, :final path) =>
        'error: ${path == null ? message : '$path: $message'}',
      _ => 'error: $error\n$stackTrace',
    };
  }
}
