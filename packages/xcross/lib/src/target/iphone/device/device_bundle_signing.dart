// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/shared/appstoreconnect/distribution_method.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';
import 'package:xcross/src/target/iphone/device/distribution_signer.dart';
import 'package:xcross/src/target/iphone/device/signing_session_resolver.dart';

final _udidPattern = RegExp(
  r'^([0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})$',
);

/// Rejects `build` signing flags that cannot work, before anything is built.
@internal
void validateBuildSigningArgs({
  required bool sign,
  required String? udid,
  required String? deviceSelector,
  required Never Function(String message) usageException,
}) {
  if (!sign && (udid != null || deviceSelector != null)) {
    usageException('--device-id and --udid require --sign.');
  }
  if (!sign) return;
  if (udid != null && !_udidPattern.hasMatch(udid.trim())) {
    throw XcrossError(
      '"$udid" is not a device UDID (25 characters as 8-16 hex digits, or '
      '40 hex digits).',
    );
  }
}

/// `--export-method` values, spelled as Flutter's `flutter build ipa`.
@internal
const exportMethodNames = ['development', 'app-store', 'ad-hoc'];

/// Validates `--export-method` against the other build flags and returns the
/// distribution method, or null for `development` (today's behaviour).
///
/// Distribution signing involves no device: an App Store profile names none
/// and an Ad Hoc one covers every device registered on the team, so the
/// device selectors are rejected rather than silently ignored.
@internal
DistributionMethod? validateExportMethod({
  required String exportMethod,
  required String? udid,
  required String? deviceSelector,
  required bool deviceBuild,
  required bool releaseBuild,
  required String releaseFlag,
  required Never Function(String message) usageException,
}) {
  if (exportMethod == 'development') return null;
  final method = DistributionMethod.fromCliName(exportMethod);
  if (method == null) {
    usageException(
      '"$exportMethod" is not an export method; use one of '
      '${exportMethodNames.join(', ')}.',
    );
  }
  if (udid != null || deviceSelector != null) {
    usageException(
      '--udid and --device-id do not apply to --export-method $exportMethod: '
      'distribution signing targets no single device.',
    );
  }
  if (!deviceBuild) {
    usageException(
      '--export-method $exportMethod applies to iphone builds only.',
    );
  }
  if (method == DistributionMethod.appStore && !releaseBuild) {
    usageException(
      '--export-method app-store needs a release build ($releaseFlag).',
    );
  }
  return method;
}

/// Signs a built `.app` for distribution (`build --export-method`), with the
/// saved App Store Connect API key and the project's real bundle id.
@internal
Future<String> signBundleForDistribution<T extends PlatformHostInterface>(
  XcrossRuntime<T> runtime, {
  required String appPath,
  required String bundleId,
  required DistributionMethod method,
}) => DistributionSigner(
  host: runtime.host,
  hostServices: runtime.appleHostServices,
  log: runtime.log,
  sessions: DistributionSessionResolver(
    hostServices: runtime.appleHostServices,
    httpClients: runtime.signingHttpClients,
  ),
).sign(appPath, bundleId: bundleId, method: method);

/// Signs a built `.app` for one device without installing it (`build --sign`).
///
/// [udid] is used as is, so the device need not be connected; otherwise
/// [deviceSelector] picks a connected device. Returns the signed bundle id.
@internal
Future<String> signBundleForDevice<T extends PlatformHostInterface>(
  XcrossRuntime<T> runtime,
  Pymd pymd, {
  required String appPath,
  required String bundleId,
  required String? projectRoot,
  required String? udid,
  required String? deviceSelector,
}) async {
  final backend = await DeviceBackend.resolve(
    pymd,
    hostServices: runtime.appleHostServices,
    httpClients: runtime.signingHttpClients,
    prompt: runtime.commandPrompt,
  );
  final device = switch (udid) {
    final udid? => Device(
      name: udid.trim(),
      udid: udid.trim(),
      type: ConnectionType.usb,
    ),
    null => await backend.resolveDevice(
      selector: deviceSelector,
      mode: DeviceSearchMode.all,
    ),
  };
  runtime.log.logInfo(
    'Device',
    '${device.name} ${runtime.log.dim(device.udid)}',
  );
  final signed = await backend.sign(
    appPath,
    device: device,
    bundleId: bundleId,
    projectRoot: projectRoot,
  );
  return signed;
}

@internal
final class DeviceInstallResult {
  const DeviceInstallResult({required this.bundleId, required this.deviceName});

  final String bundleId;
  final String deviceName;
}

/// Provisions, signs, and installs a built `.app` on a connected device
/// without launching a CoreDevice/debugger session (`flutter install`).
///
/// Over USB this installs directly through usbmuxd/lockdown, so neither
/// `xcross tunnel` nor elevated privileges are required.
@internal
Future<DeviceInstallResult>
installBundleOnDevice<T extends PlatformHostInterface>(
  XcrossRuntime<T> runtime,
  Pymd pymd, {
  required String appPath,
  required String bundleId,
  required String? projectRoot,
  required String? selector,
  required DeviceSearchMode mode,
}) async {
  final backend = await DeviceBackend.resolve(
    pymd,
    hostServices: runtime.appleHostServices,
    httpClients: runtime.signingHttpClients,
    prompt: runtime.commandPrompt,
  );
  final device = await backend.resolveDevice(selector: selector, mode: mode);
  runtime.log.logInfo(
    'Device',
    '${device.name} ${runtime.log.dim(device.udid)}',
  );
  final installed = await backend.install(
    appPath,
    device: device,
    bundleId: bundleId,
    projectRoot: projectRoot,
  );
  return DeviceInstallResult(bundleId: installed, deviceName: device.name);
}
