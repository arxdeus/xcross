// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/host/linux/linux_device_host.dart';
import 'package:dart_mobile_device/host/macos/macos_device_host.dart';
import 'package:dart_mobile_device/host/shared/usbmux_service_probe.dart';
import 'package:test/test.dart';

import 'test_log_output.dart';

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

  group('parseUsbmuxAddress', () {
    test('parses unix: prefix before host:port matching', () {
      expect(
        parseUsbmuxAddress('unix:1234'),
        isA<UsbmuxUnixEndpoint>().having((e) => e.path, 'path', '1234'),
      );
      expect(
        parseUsbmuxAddress('unix:/var/run/usbmuxd'),
        isA<UsbmuxUnixEndpoint>().having(
          (e) => e.path,
          'path',
          '/var/run/usbmuxd',
        ),
      );
      expect(
        parseUsbmuxAddress('/var/run/usbmuxd'),
        isA<UsbmuxUnixEndpoint>().having(
          (e) => e.path,
          'path',
          '/var/run/usbmuxd',
        ),
      );
    });

    test('parses IPv4, hostname, and bracketed IPv6 TCP endpoints', () {
      expect(
        parseUsbmuxAddress('127.0.0.1:27015'),
        isA<UsbmuxTcpEndpoint>()
            .having((e) => e.host, 'host', '127.0.0.1')
            .having((e) => e.port, 'port', 27015),
      );
      expect(
        parseUsbmuxAddress('[::1]:27015'),
        isA<UsbmuxTcpEndpoint>()
            .having((e) => e.host, 'host', '::1')
            .having((e) => e.port, 'port', 27015),
      );
    });

    test('rejects mismatched brackets and out-of-range TCP ports', () {
      expect(
        () => parseUsbmuxAddress('[127.0.0.1:27015'),
        throwsFormatException,
      );
      expect(
        () => parseUsbmuxAddress('127.0.0.1]:27015'),
        throwsFormatException,
      );
      expect(() => parseUsbmuxAddress('127.0.0.1:0'), throwsFormatException);
      expect(
        () => parseUsbmuxAddress('127.0.0.1:65536'),
        throwsFormatException,
      );
      expect(() => parseUsbmuxAddress('unix:'), throwsFormatException);
      expect(() => parseUsbmuxAddress('   '), throwsFormatException);
    });
  });

  group('POSIX device host guidance', () {
    test('macOS guidance does not mention Linux systemctl or udev', () async {
      final reservation = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = reservation.port;
      await reservation.close();
      final runner = ProcessRunner(
        MacOSHost(),
        log: testLog(),
        stdinStream: const Stream.empty(),
        stdoutSink: testSink(),
        stderrSink: testSink(),
      );

      final macProblem = await MacOSDeviceHost(
        runner,
      ).deviceServiceProblem('127.0.0.1:$port');
      expect(macProblem, isNotNull);
      expect(macProblem, contains('macOS'));
      expect(macProblem, isNot(contains('systemctl')));
      expect(macProblem, isNot(contains('udev')));

      final linuxProblem = await LinuxDeviceHost(
        runner,
      ).deviceServiceProblem('127.0.0.1:$port');
      expect(linuxProblem, isNotNull);
      expect(linuxProblem, contains('systemctl'));
    });
  });
}
