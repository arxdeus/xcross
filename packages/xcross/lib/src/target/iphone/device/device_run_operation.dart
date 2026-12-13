// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/os_version.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/command_prompt.dart';
import 'package:xcross/src/shared/device/signing_http_client_factory.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
import 'package:xcross/src/shared/flutter/vm_service_connector.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/core_device_launcher.dart';
import 'package:xcross/src/target/iphone/device/ddi_locator.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';
import 'package:xcross/src/target/iphone/device/device_precheck.dart';
import 'package:xcross/src/target/iphone/device/legacy_device_launcher.dart';

@internal
typedef DeviceOsVersion = Future<String?> Function(Device device);
@internal
typedef TerminateInstalledApp =
    Future<void> Function({required String udid, required String bundleId});
@internal
typedef LaunchInstalledApp =
    Future<void> Function({
      required String udid,
      required String bundleId,
      required CoreDeviceLaunchProfile profile,
      Future<bool> Function()? onRestartRequested,
    });
@internal
typedef LaunchDetachedApp =
    Future<void> Function({required String udid, required String bundleId});

@internal
final class DeviceRunOperation {
  DeviceRunOperation({
    required this.log,
    required this.backend,
    required DeviceOsVersion osVersion,
    required TerminateInstalledApp terminate,
    required LaunchInstalledApp launch,
    LaunchDetachedApp? launchDetached,
    Future<String?> Function()? serviceProblem,
  }) : _osVersion = osVersion,
       _terminate = terminate,
       _launch = launch,
       _launchDetached = launchDetached,
       _serviceProblem = serviceProblem ?? _noServiceProblem;

  static Future<String?> _noServiceProblem() async => null;

  static Future<DeviceRunOperation> resolve(
    Pymd pymd, {
    required AppleHostServices hostServices,
    required SigningHttpClientFactory httpClients,
    required VmServiceConnector connector,
    required DeviceSockets sockets,
    required VmServiceOutput vmOutput,
    CommandPrompt? prompt,
  }) async {
    final launcher = CoreDeviceLauncher(
      pymd,
      connector: connector,
      sockets: sockets,
      vmOutput: vmOutput,
    );
    return DeviceRunOperation(
      log: pymd.runner.log,
      backend: await DeviceBackend.resolve(
        pymd,
        hostServices: hostServices,
        httpClients: httpClients,
        prompt: prompt,
      ),
      osVersion: (device) {
        final listed = device.osVersion?.trim();
        if (listed != null && listed.isNotEmpty) return Future.value(listed);
        return OsVersion(pymd).deviceOSVersion(
          device.udid,
          overTunnel: device.source == DeviceSource.tunneld,
        );
      },
      terminate: launcher.terminateIfRunning,
      launch: launcher.launch,
      launchDetached: launcher.launchDetached,
      serviceProblem: () =>
          pymd.hostPolicy.deviceServiceProblem(pymd.usbmuxListenAddress()),
    );
  }

  final Log log;
  final DeviceBackend backend;
  final DeviceOsVersion _osVersion;
  final TerminateInstalledApp _terminate;
  final LaunchInstalledApp _launch;
  final LaunchDetachedApp? _launchDetached;
  final Future<String?> Function() _serviceProblem;

  /// Resolves [device]'s iOS version string and parsed major version.
  Future<({String? version, int? major})> resolveOsVersion(
    Device device,
  ) async {
    final resolved = (await _osVersion(device))?.trim();
    final full = (resolved != null && resolved.isNotEmpty)
        ? resolved
        : device.osVersion?.trim();
    final version = (full != null && full.isNotEmpty) ? full : null;
    final major = version == null ? null : OsVersion.parseMajorVersion(version);
    return (version: version, major: major);
  }

  Future<PrecheckedDevice> precheck({
    required DeviceSearchMode mode,
    String? selector,
  }) => DevicePrecheck(
    log: log,
    serviceProblem: _serviceProblem,
    resolveDevice: backend.resolveDevice,
    osMajor: (device) async => (await resolveOsVersion(device)).major,
  ).run(selector: selector, mode: mode);

  /// Opens an already installed app without attaching a debugger.
  Future<void> launchInstalled({
    required Device device,
    required String bundleId,
    LegacyDeviceLauncher? legacyLauncher,
    DdiLocator? ddiLocator,
    String? ddiDirectory,
    ({String? version, int? major})? resolvedOsVersion,
  }) async {
    final (:version, :major) =
        resolvedOsVersion ?? await resolveOsVersion(device);
    if (major != null && major < 15) {
      throw XcrossError('xcross requires iOS 15 or later.');
    }
    if (major != null && major < 17) {
      if (legacyLauncher == null) {
        throw XcrossError('Native device launching requires iOS 17 or later.');
      }
      final fullVersion = version ?? '$major';
      await legacyLauncher.launch(
        udid: device.udid,
        bundleId: bundleId,
        osVersion: fullVersion,
        ddi: ddiLocator?.find(fullVersion, explicitDir: ddiDirectory),
      );
      return;
    }
    final launchDetached = _launchDetached;
    if (launchDetached == null) {
      throw StateError('Detached launch handler is not configured.');
    }
    await launchDetached(udid: device.udid, bundleId: bundleId);
  }

  Future<Device> run({
    required PackResult pack,
    required String? selector,
    required DeviceSearchMode mode,
    required CoreDeviceLaunchProfile launchProfile,
    Future<bool> Function()? onRestartRequested,
    LegacyDeviceLauncher? legacyLauncher,
    DdiLocator? ddiLocator,
    String? ddiDirectory,
    PrecheckedDevice? prechecked,
  }) async {
    if (pack.kind != PackOutputKind.app) {
      throw XcrossError(
        'A framework-only KMP build cannot be run on a device.',
      );
    }
    final Device device;
    final String? version;
    final int? major;
    if (prechecked != null) {
      device = prechecked.device;
      final listed = device.osVersion?.trim();
      version = (listed != null && listed.isNotEmpty) ? listed : null;
      major = prechecked.osMajor;
    } else {
      device = await backend.resolveDevice(selector: selector, mode: mode);
      log.logInfo('Device', '${device.name} ${log.dim(device.udid)}');
      final resolved = await resolveOsVersion(device);
      version = resolved.version;
      major = resolved.major;
      if (major == null) {
        log.logWarn(
          'Could not read the device OS version; attempting the native '
          'CoreDevice path.',
        );
      }
    }
    if (major != null && major < 17 && legacyLauncher == null) {
      throw XcrossError(
        '[device.ios_unsupported] ${device.name} runs iOS $major; '
        'xcross needs iOS 17 or later to install and launch.\n'
        'hint: Update the device or use a device running iOS 17 or later.',
      );
    }
    if (major != null && major < 15) {
      throw XcrossError('xcross requires iOS 15 or later.');
    }
    // Launch the exact id install() produced: the device may carry stale
    // team-qualified builds of this app under other identities, and the
    // suffix-matching fallback inside the launcher can land on one of those.
    final installedBundleId = await backend.install(
      pack.appPath,
      device: device,
      bundleId: pack.bundleId,
      projectRoot: pack.projectRoot,
    );
    if (major != null && major < 17) {
      final fullVersion = version ?? '$major';
      await legacyLauncher!.launch(
        udid: device.udid,
        bundleId: installedBundleId,
        osVersion: fullVersion,
        ddi: ddiLocator?.find(fullVersion, explicitDir: ddiDirectory),
      );
      return device;
    }
    await _terminate(udid: device.udid, bundleId: installedBundleId);
    await _launch(
      udid: device.udid,
      bundleId: installedBundleId,
      profile: launchProfile,
      onRestartRequested: onRestartRequested,
    );
    return device;
  }
}
