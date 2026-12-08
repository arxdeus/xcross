import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/iphone/device/device_precheck.dart';

import 'test_log_output.dart';

void main() {
  const phone = Device(name: 'Phone', udid: 'U1', type: ConnectionType.usb);

  test(
    'rejects an unsupported iOS version before returning a device',
    () async {
      await expectLater(
        DevicePrecheck(
          log: testLog(),
          resolveDevice: ({required mode, selector}) async => phone,
          osMajor: (_) async => 16,
        ).run(mode: DeviceSearchMode.usb),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            contains('[device.ios_unsupported] Phone runs iOS 16'),
          ),
        ),
      );
    },
  );

  test('reports an unavailable USB service before resolving devices', () async {
    var resolved = false;
    await expectLater(
      DevicePrecheck(
        log: testLog(),
        serviceProblem: () async => 'usbmuxd is down. Start it.',
        resolveDevice: ({required mode, selector}) async {
          resolved = true;
          return phone;
        },
        osMajor: (_) async => 17,
      ).run(mode: DeviceSearchMode.usb),
      throwsA(
        isA<XcrossError>().having(
          (error) => error.message,
          'message',
          contains('[device.host_service_unavailable]'),
        ),
      ),
    );
    expect(resolved, isFalse);
  });

  test(
    'turns an empty USB search into a host service error when down',
    () async {
      await expectLater(
        DevicePrecheck(
          log: testLog(),
          serviceProblem: () async => 'usbmuxd is down. Start it.',
          resolveDevice: ({required mode, selector}) async =>
              throw TunnelError('No devices connected. Connect an iPhone.'),
          osMajor: (_) async => 17,
        ).run(mode: DeviceSearchMode.all),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            contains('[device.host_service_unavailable]'),
          ),
        ),
      );
    },
  );
}
