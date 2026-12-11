// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/tui/tui.dart';
import 'package:completion/completion.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/target/iphone/device/device_prepare.dart';
import 'package:dart_mobile_device/target/iphone/diagnostics/pymd_device_diagnostics.dart';
import 'package:darwin_sdk_kit/shared/errors/errors.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/cache_command.dart';
import 'package:xcross/src/composition/cli/compose_command.dart';
import 'package:xcross/src/composition/cli/doctor_sections.dart';
import 'package:xcross/src/composition/cli/flutter_command.dart';
import 'package:xcross/src/composition/cli/install_command.dart';
import 'package:xcross/src/composition/cli/upload_command.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/composition/xcross_application.dart';
import 'package:xcross/src/shared/cli/basic/auth_command.dart';
import 'package:xcross/src/shared/cli/basic/completion_command.dart';
import 'package:xcross/src/shared/cli/basic/config_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_environment_checks.dart';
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
import 'package:xcross/src/shared/update/install_layout.dart';
import 'package:xcross/src/shared/update/self_update.dart';
import 'package:xcross/src/shared/update/update_check.dart';
import 'package:xcross/src/target/iphone/cli/basic/tunnel_command.dart';
import 'package:xcross/src/target/iphone/device/device_install_operation.dart';

/// Namespace for building and running the xcross CLI.
@internal
abstract final class XcrossCli {
  /// Environment variable enabling machine-readable CLI events (`ndjson`).
  static const eventsEnvVar = 'XCROSS_EVENTS';

  /// Creates an [NdjsonEvents] sink when [eventsEnvVar] is set to `ndjson` in
  /// [host]'s environment (using host-appropriate key lookup), else `null`.
  static NdjsonEvents? eventsFromHost(
    PlatformHostInterface host,
    void Function(List<int> bytes) writeBytes,
  ) => NdjsonEvents.fromFormat(
    host.environment.lookup(host.environment.values, eventsEnvVar),
    writeBytes,
  );

  /// Fast pre-parse check matching commands that own stdout as a machine
  /// protocol (`completion` and `flutter dap`), so `bin/xcross.dart` never
  /// enables NDJSON event framing for them.
  static bool ownsMachineStdoutArgs(List<String> args) {
    var index = 0;
    while (index < args.length) {
      final arg = args[index];
      if (arg == '-v' || arg == '--verbose') {
        index++;
        continue;
      }
      if (arg.startsWith('-')) return false;
      if (arg == 'completion') return true;
      if (arg == 'flutter') {
        return index + 1 < args.length && args[index + 1] == 'dap';
      }
      return false;
    }
    return false;
  }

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
      configuredPath: runtime.config.configuredPath,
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
    final installOperation = DeviceInstallOperation.fromRuntime(
      runtime: runtime,
      pymd: pymd,
      sockets: application.sockets,
    );
    final commands = <Command<void>>[
      InstallCommand(
        fileSystem: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
        temporaryRoot: runtime.host.paths.temporaryRoot,
        log: runtime.log,
        installOnDevice: installOperation.install,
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

    var status = 1;
    try {
      if (runtime.log.events != null && !ownsStdout) {
        await runZoned(
          () => runner.run(args),
          zoneSpecification: ZoneSpecification(
            print: (_, _, _, line) => runtime.log.output.stdout(line),
          ),
        );
      } else {
        await runner.run(args);
      }
      status = 0;
      return 0;
    } on UsageException catch (e) {
      reportFailure(runtime.log, '$e');
      status = 64;
      return 64;
    } on Object catch (error, stackTrace) {
      reportFailure(runtime.log, formatFailure(error, stackTrace));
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
      try {
        if (checkUpdates) await updateCheck.refreshIfStale();
      } finally {
        if (!ownsStdout) {
          runtime.log.events
            ?..flush()
            ..event('done', {'exitCode': status});
        }
      }
    }
  }

  static void reportFailure(Log log, String text) {
    final events = log.events;
    if (events == null) {
      log.output.stderr(text);
    } else {
      events.message(LogEventLevel.error, text);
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
          command?.name == 'flutter' && command?.command?.name == 'dap';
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
