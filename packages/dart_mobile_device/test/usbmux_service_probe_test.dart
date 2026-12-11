import 'dart:io';

import 'package:dart_mobile_device/host/shared/usbmux_service_probe.dart';
import 'package:test/test.dart';

void main() {
  test('detects a reachable local TCP service', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);

    expect(await usbmuxServiceReachable('127.0.0.1:${server.port}'), isTrue);
  });

  test('returns false when the TCP service is not reachable', () async {
    final reservation = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final port = reservation.port;
    await reservation.close();

    expect(await usbmuxServiceReachable('127.0.0.1:$port'), isFalse);
  });
}
