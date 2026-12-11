// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd_devices.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/ddi_locator.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/iphone/device/legacy_device_launcher.dart';

/// Installs an already signed `.app` bundle directly onto a device without
/// re-signing.
@internal
typedef InstallSignedApp =
    Future<void> Function(
      String appPath, {
      required String udid,
      required bool overTunnel,
    });

/// Resolves a [DeviceRunOperation] on demand for an install invocation.
@internal
typedef ResolveDeviceRunOperation = Future<DeviceRunOperation> Function();

/// Installs a prepared `.app` bundle onto a connected device (re-signing by
/// default) and optionally launches it detached.
@internal
final class DeviceInstallOperation {
  DeviceInstallOperation({
    required this.log,
    required ResolveDeviceRunOperation resolveOperation,
    required InstallSignedApp installSigned,
    required LegacyDeviceLauncher legacyLauncher,
    required DdiLocator ddiLocator,
  }) : _resolveOperation = resolveOperation,
       _installSigned = installSigned,
       _legacyLauncher = legacyLauncher,
       _ddiLocator = ddiLocator;

  static DeviceInstallOperation fromRuntime<T extends PlatformHostInterface>({
    required XcrossRuntime<T> runtime,
    required Pymd pymd,
    required DeviceSockets sockets,
  }) {
    final devices = PymdDevices(pymd);
    return DeviceInstallOperation(
      log: runtime.log,
      resolveOperation: () => DeviceRunOperation.resolve(
        pymd,
        sockets: sockets,
        httpClients: runtime.signingHttpClients,
        connector: runtime.vmConnector,
        vmOutput: runtime.vmOutput,
        hostServices: runtime.appleHostServices,
        prompt: runtime.commandPrompt,
      ),
      installSigned: devices.install,
      legacyLauncher: LegacyDeviceLauncher(run: pymd.run, log: runtime.log),
      ddiLocator: DdiLocator(
        host: runtime.host,
        environment: runtime.runner.effectiveEnvironment,
      ),
    );
  }

  final Log log;
  final ResolveDeviceRunOperation _resolveOperation;
  final InstallSignedApp _installSigned;
  final LegacyDeviceLauncher _legacyLauncher;
  final DdiLocator _ddiLocator;

  /// Installs [appPath] and, when [launch] is true, launches it detached.
  ///
  /// [onInstalled] runs immediately after installation succeeds and before
  /// launch begins, so temporary extracted bundles can be deleted promptly.
  Future<void> install({
    required String appPath,
    required String bundleId,
    required String? selector,
    required DeviceSearchMode mode,
    required String? ddiDirectory,
    required bool launch,
    required bool resign,
    void Function()? onInstalled,
  }) async {
    final operation = await _resolveOperation();
    final device = await operation.backend.resolveDevice(
      selector: selector,
      mode: mode,
    );
    log.logInfo('Device', '${device.name} ${log.dim(device.udid)}');

    ({String? version, int? major})? resolvedOsVersion;
    if (launch) {
      resolvedOsVersion = await operation.resolveOsVersion(device);
      final major = resolvedOsVersion.major;
      if (major != null && major < 15) {
        throw XcrossError('xcross requires iOS 15 or later.');
      }
    }

    final String installedBundleId;
    if (resign) {
      installedBundleId = await operation.backend.install(
        appPath,
        device: device,
        bundleId: bundleId,
      );
    } else {
      await _installSigned(
        appPath,
        udid: device.udid,
        overTunnel: device.source == DeviceSource.tunneld,
      );
      installedBundleId = bundleId;
    }

    onInstalled?.call();

    if (!launch) {
      log.logInfo('Installed', '$installedBundleId (open it from its icon)');
      return;
    }

    await operation.launchInstalled(
      device: device,
      bundleId: installedBundleId,
      legacyLauncher: _legacyLauncher,
      ddiLocator: _ddiLocator,
      ddiDirectory: ddiDirectory,
      resolvedOsVersion: resolvedOsVersion,
    );
  }
}
