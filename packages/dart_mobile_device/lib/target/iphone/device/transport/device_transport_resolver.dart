// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:dart_mobile_device/shared/device/transport/device_transport.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/src/shared/device/models/tunnel.dart';
import 'package:dart_mobile_device/src/shared/device/transport/internal/device_transport_mode.dart';
import 'package:dart_mobile_device/src/target/iphone/device/tunnel/kernel_tunnel_transport.dart';
import 'package:dart_mobile_device/src/target/iphone/device/tunnel/tunnel_daemon.dart';
import 'package:dart_mobile_device/src/target/iphone/device/tunnel/tunnel_discovery.dart';
import 'package:dart_mobile_device/src/target/iphone/device/tunnel/userspace_tunnel_transport.dart';
import 'package:dart_mobile_device/target/iphone/device/constants.dart';
import 'package:dart_mobile_device/target/iphone/device/device_prepare.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';

/// Builds the [DeviceTransport] for a session, preferring the kernel tunnel
/// and falling back to the userspace tunnel when it is unusable.
final class DeviceTransportResolver {
  DeviceTransportResolver(this.pymd, {required this.sockets});
  final DeviceSockets sockets;
  final Pymd pymd;

  /// `auto` (default), `kernel`, or `userspace`.
  static const String modeEnvironmentVariable = 'XCROSS_TUNNEL_MODE';

  /// Set [allowTunnelRepair] to false for best-effort callers: repairing the
  /// tunnel mounts the Developer Disk Image and starts a lockdown tunnel,
  /// which is minutes of work and a sudo prompt that only a real session has
  /// earned the right to spend.
  Future<DeviceTransport> resolve({
    required String udid,
    Duration discoveryTimeout = const Duration(seconds: 60),
    bool allowTunnelRepair = true,
  }) async {
    final mode = _modeFromEnvironment();
    switch (mode) {
      case DeviceTransportMode.userspace:
        return UserspaceTunnelTransport(
          pymd: pymd,
          udid: udid,
          sockets: sockets,
        );
      case DeviceTransportMode.kernel:
        final transport = await _kernelTransport(
          udid: udid,
          discoveryTimeout: discoveryTimeout,
          allowTunnelRepair: allowTunnelRepair,
        );
        return transport;
      case DeviceTransportMode.auto:
        try {
          return await _kernelTransport(
            udid: udid,
            discoveryTimeout: discoveryTimeout,
            allowTunnelRepair: allowTunnelRepair,
          );
        } on TunnelError catch (error) {
          if (_deviceIsMissingDebugproxy(error.message)) rethrow;
          // The reason belongs on screen, not behind --verbose: the userspace
          // tunnel cannot always carry hot reload, and a user who never sees
          // why is left with an app that runs and keys that do nothing.
          pymd.runner.log.logWarn(
            error is TunnelPrivilegeError
                ? 'no Administrator rights for the kernel RSD tunnel — '
                      'continuing over the userspace tunnel '
                      '(usbmux + loopback).\n'
                      'For the kernel tunnel, run `xcross tunnel` once from an '
                      'elevated terminal.'
                : 'kernel RSD tunnel unusable — continuing over the userspace '
                      'tunnel (usbmux + loopback):\n'
                      '${_firstLine(error.message)}',
          );
          pymd.runner.log.logTrace(error.message);
          return UserspaceTunnelTransport(
            pymd: pymd,
            udid: udid,
            sockets: sockets,
          );
        }
    }
  }

  DeviceTransportMode _modeFromEnvironment() {
    final value = pymd.runner.effectiveEnvironment[modeEnvironmentVariable]
        ?.trim()
        .toLowerCase();
    return switch (value) {
      null || '' || 'auto' => DeviceTransportMode.auto,
      'kernel' || 'tunneld' => DeviceTransportMode.kernel,
      'userspace' => DeviceTransportMode.userspace,
      _ => DeviceTransportMode.auto,
    };
  }

  Future<DeviceTransport> _kernelTransport({
    required String udid,
    required Duration discoveryTimeout,
    required bool allowTunnelRepair,
  }) async {
    final daemon = TunnelDaemon(pymd);
    try {
      await daemon.ensureRunning();
      final tunnel = await _discoverOrRepair(
        udid: udid,
        discoveryTimeout: discoveryTimeout,
        allowTunnelRepair: allowTunnelRepair,
      );
      pymd.runner.log.logTrace(
        'connecting to RSD at ${tunnel.address}:${tunnel.port}',
      );
      final debugproxyPort = await _debugproxyPortWithMountRepair(
        tunnel,
        allowTunnelRepair: allowTunnelRepair,
      );
      return KernelTunnelTransport(
        tunnel: tunnel,
        debugproxyPort: debugproxyPort,
        daemon: daemon,
      );
    } on Object {
      daemon.stop();
      rethrow;
    }
  }

  /// [_debugproxyPort], retried once after mounting the Developer Disk Image
  /// through the tunnel itself.
  ///
  /// A missing debugproxy means the DDI is not mounted. The usbmux-based
  /// `mounter auto-mount` cannot reach a wireless-only device, but the RSD
  /// tunnel we already hold can: `--rsd <host> <port>` routes the mount over
  /// it regardless of how the device is connected.
  Future<int> _debugproxyPortWithMountRepair(
    Tunnel tunnel, {
    required bool allowTunnelRepair,
  }) async {
    try {
      return await _debugproxyPort(tunnel);
    } on TunnelError catch (error) {
      if (!allowTunnelRepair || !_deviceIsMissingDebugproxy(error.message)) {
        rethrow;
      }
      pymd.runner.log.logTrace(
        'debugproxy missing — mounting the DDI over the RSD tunnel',
      );
      try {
        await pymd.runner.log.logStep(
          'Mounting Developer Disk Image',
          () => pymd.run([
            'mounter',
            'auto-mount',
            '--rsd',
            tunnel.address,
            '${tunnel.port}',
          ], timeout: const Duration(seconds: 30)),
        );
      } on Object catch (mountFailure) {
        pymd.runner.log.logTrace(
          'tunnel-routed auto-mount failed: $mountFailure',
        );
        throw error;
      }
      final port = await _debugproxyPort(tunnel);
      return port;
    }
  }

  /// Discovery, retried once after repairing what tunneld could not do for
  /// itself.
  ///
  /// `xcross tunnel` is the documented prerequisite, but forgetting it used to
  /// cost a 60 s stall and a silently degraded session; every repair step is
  /// idempotent, so running them here is cheaper than the stall it replaces.
  Future<Tunnel> _discoverOrRepair({
    required String udid,
    required Duration discoveryTimeout,
    required bool allowTunnelRepair,
  }) async {
    try {
      return await TunnelDiscovery(
        pymd.runner.log,
        localHttp: pymd.localHttp,
      ).discoverTunnel(udid: udid, timeout: discoveryTimeout);
    } on TunnelCreationError catch (error) {
      if (!allowTunnelRepair) rethrow;
      pymd.runner.log.logWarn(
        'tunneld has no RSD tunnel for this device — mounting the Developer '
        'Disk Image and starting one (what `xcross tunnel` does)',
      );
      pymd.runner.log.logTrace(error.message);
      try {
        await DevicePrepare(pymd).repairRsdTunnel();
      } on Object catch (repairFailure) {
        // Report what tunneld refused to do, not how the repair went: the
        // repair is an extra chance, never the thing the user asked for.
        pymd.runner.log.logTrace('tunnel repair failed: $repairFailure');
        throw error;
      }
      final tunnel = await TunnelDiscovery(
        pymd.runner.log,
        localHttp: pymd.localHttp,
      ).discoverTunnel(udid: udid, timeout: discoveryTimeout);
      return tunnel;
    }
  }

  static String _firstLine(String message) => message
      .split('\n')
      .firstWhere((line) => line.trim().isNotEmpty, orElse: () => message);

  Future<int> _debugproxyPort(Tunnel tunnel) async {
    try {
      return await pymd.rsdServicePort(
        rsdHost: tunnel.address,
        rsdPort: tunnel.port,
        service: TunnelConstants.debugproxyService,
      );
    } on TunnelError catch (error) {
      final detail = error.message;
      if (_deviceIsMissingDebugproxy(detail)) {
        throw TunnelError(
          "Developer Disk Image not mounted — the device doesn't expose the "
          'debugproxy service. Mount it and retry:\n\n'
          '    xcross tunnel\n\n'
          'Or manually:\n\n'
          '    ${pymd.elevatedCommand('mounter auto-mount')}\n\n'
          'If you just mounted it, restart `pymobiledevice3 remote tunneld` '
          'so the RSD service list is refreshed.\n\n'
          'Underlying error:\n$detail',
        );
      }
      throw TunnelError(
        'RSD tunnel ${tunnel.address}:${tunnel.port} is not reachable from '
        'this process:\n$detail',
      );
    }
  }

  static bool _deviceIsMissingDebugproxy(String detail) =>
      detail.contains('Services.') && detail.contains('missing') ||
      detail.contains('Developer Disk Image not mounted');
}
