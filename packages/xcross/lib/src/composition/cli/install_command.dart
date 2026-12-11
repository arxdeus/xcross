// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/cli/device_selection.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/cli/shared/app_bundle_input.dart';

part 'install_command.g.dart';

/// Signs (unless [resign] is false) and installs the prepared `.app` at
/// [appPath] on the device. [onInstalled] runs right after install finishes
/// and before launch begins, allowing the caller to clean up temporary files.
@internal
typedef InstallOnDevice =
    Future<void> Function({
      required String appPath,
      required String bundleId,
      required String? selector,
      required DeviceSearchMode mode,
      required String? ddiDirectory,
      required bool launch,
      required bool resign,
      required void Function() onInstalled,
    });

/// Options for `xcross install`.
@internal
@CliOptions()
final class InstallArgs {
  @CliOption(abbr: 'd', help: 'Target device id or name.')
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
    valueHelp: 'dir',
    help: 'DeveloperDiskImage folder for iOS 15/16 launch.',
  )
  late String? ddi;

  @CliOption(defaultsTo: true, help: 'Open the app after install.')
  late bool launch;

  @CliOption(
    defaultsTo: true,
    help:
        'Sign with your account before installing. --no-resign installs the '
        'app as it is signed.',
  )
  late bool resign;

  @CliOption(abbr: 'v', help: 'Verbose output.', negatable: false)
  late bool verbose;
}

/// `xcross install <ipa|app>`: installs an `.ipa` or `.app` from any source,
/// re-signing by default with the saved Apple ID / App Store Connect key, then
/// opens it detached (iOS 17+ through CoreDevice; iOS 15/16 through a
/// user-supplied developer disk image or tap-to-open guidance).
@internal
final class InstallCommand extends ParsedCommand<InstallArgs, void> {
  InstallCommand({
    required this.fileSystem,
    required this.paths,
    required this.temporaryRoot,
    required this.log,
    required this.installOnDevice,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final String temporaryRoot;
  final Log log;
  final InstallOnDevice installOnDevice;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateInstallArgsParser(parser);

  @override
  InstallArgs parseOptions(ArgResults results) =>
      _$parseInstallArgsResult(results);

  @override
  String get name => 'install';

  @override
  String get description =>
      'Sign an .ipa or .app with your Apple ID and install it on a connected '
      'iPhone (iOS 15+).';

  @override
  String get invocation => 'xcross install <ipa|app> [arguments]';

  @override
  Future<void> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      usageException('Pass exactly one .ipa file or .app directory.');
    }
    final options = this.options;
    if (options.verbose) log.setVerbose();

    final input = AppBundleInput(fileSystem: fileSystem, paths: paths);
    final work = fileSystem
        .directory(temporaryRoot)
        .createTempSync('xcross-install-');
    var cleaned = false;
    void cleanupWork() {
      if (cleaned) return;
      cleaned = true;
      try {
        if (work.existsSync()) work.deleteSync(recursive: true);
      } on FileSystemException {
        // Best effort; the temp folder is cleaned by the OS eventually.
      }
    }

    try {
      final appPath = input.prepare(
        rest.single,
        work.path,
        forSigning: options.resign,
      );
      if (options.resign && input.looksEncrypted(appPath)) {
        log.logWarn(
          '${paths.basename(appPath)} contains SC_Info and may be App Store '
          'encrypted; re-signed encrypted apps install but will not launch.',
        );
      }
      await installOnDevice(
        appPath: appPath,
        bundleId: input.bundleId(appPath),
        selector: options.udid ?? options.deviceId,
        mode: deviceSearchMode(
          usb: options.usb,
          wifi: options.wifi,
          deviceConnection: options.deviceConnection,
        ),
        ddiDirectory: options.ddi,
        launch: options.launch,
        resign: options.resign,
        onInstalled: cleanupWork,
      );
    } finally {
      cleanupWork();
    }
  }
}
