import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';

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
    createNativeLibraryLoader: runtime.createNativeLibraryLoader,
    httpClients: runtime.signingHttpClients,
    prompt: runtime.commandPrompt,
  );
  final device = switch (udid) {
    final udid? => Device(name: udid, udid: udid, type: ConnectionType.usb),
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
