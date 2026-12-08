// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// A user-facing error from device transport, tunnels, or pymobiledevice3.
base class TunnelError implements Exception {
  TunnelError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The host refused the rights the kernel RSD tunnel needs (Administrator on
/// Windows, sudo on POSIX).
///
/// A [TunnelError] on purpose: an unprivileged shell is a *recoverable*
/// condition for `auto` transport mode, which then degrades to the userspace
/// tunnel instead of aborting a build that already succeeded.
final class TunnelPrivilegeError extends TunnelError {
  TunnelPrivilegeError(super.message);
}

/// tunneld answered, but refused to create an RSD tunnel for the device.
///
/// Distinct from every other [TunnelError] because it is *recoverable*:
/// mounting the Developer Disk Image and starting a lockdown tunnel — what
/// `xcross tunnel` does — is exactly what tunneld could not do for itself.
final class TunnelCreationError extends TunnelError {
  TunnelCreationError(super.message);
}

// studio: 002 — typed errors so callers can pick a stable diagnostic code
// without matching message text.

/// No connected device (or none matching the selector) was found.
final class DeviceNotFoundError extends TunnelError {
  DeviceNotFoundError(super.message);
}

/// A bounded pymobiledevice3 invocation did not finish in time.
final class PymdTimeoutError extends TunnelError {
  PymdTimeoutError(super.message);
}
