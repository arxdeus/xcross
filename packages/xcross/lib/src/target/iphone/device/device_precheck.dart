// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// The device selected before a build. Install and launch reuse this result.
@internal
final class PrecheckedDevice {
  const PrecheckedDevice({required this.device, required this.osMajor});

  final Device device;
  final int? osMajor;
}

@internal
typedef PrecheckResolveDevice =
    Future<Device> Function({required DeviceSearchMode mode, String? selector});

/// Resolves the target device and checks its iOS version before building.
@internal
final class DevicePrecheck {
  DevicePrecheck({
    required this.log,
    required this.resolveDevice,
    required this.osMajor,
    this.serviceProblem,
    this.minimumIos = 17,
  });

  final Log log;
  final Future<String?> Function()? serviceProblem;
  final PrecheckResolveDevice resolveDevice;
  final Future<int?> Function(Device device) osMajor;
  final int minimumIos;

  Future<PrecheckedDevice> run({
    required DeviceSearchMode mode,
    String? selector,
  }) async {
    if (mode == DeviceSearchMode.usb) {
      final problem = await serviceProblem?.call();
      if (problem != null) throw _serviceUnavailable(problem);
    }

    final Device device;
    try {
      device = await resolveDevice(selector: selector, mode: mode);
    } on PymdTimeoutError catch (error) {
      throw XcrossError('[device.query_timeout] ${error.message}');
    } on DeviceNotFoundError catch (error) {
      if (mode == DeviceSearchMode.all) {
        final problem = await serviceProblem?.call();
        if (problem != null) throw _serviceUnavailable(problem);
      }
      throw XcrossError('[device.not_found] ${error.message}');
    } on TunnelError catch (error) {
      final message = error.message;
      if (mode == DeviceSearchMode.all &&
          message.contains('No devices connected')) {
        final problem = await serviceProblem?.call();
        if (problem != null) throw _serviceUnavailable(problem);
      }
      throw XcrossError('[device.query_failed] $message');
    }
    log.logInfo('Device', device.name);

    final major = await osMajor(device);
    if (major == null) {
      log.logWarn(
        'Could not read the device OS version; attempting the native '
        'CoreDevice path.',
      );
    } else if (major < minimumIos) {
      throw XcrossError(
        '[device.ios_unsupported] ${device.name} runs iOS '
        '$major; xcross needs iOS $minimumIos or later '
        'to install and launch.\nhint: Update the device or use a device '
        'running iOS $minimumIos or later.',
      );
    }
    return PrecheckedDevice(device: device, osMajor: major);
  }

  static XcrossError _serviceUnavailable(String problem) {
    final end = problem.indexOf('. ');
    return XcrossError(
      end < 0
          ? '[device.host_service_unavailable] $problem'
          : '[device.host_service_unavailable] ${problem.substring(0, end + 1)}'
                '\nhint: ${problem.substring(end + 2)}',
    );
  }
}
