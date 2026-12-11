// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_mobile_device/host/shared/usbmux_service_probe.dart'
    as probe;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';

/// One change reported by usbmuxd.
sealed class UsbmuxEvent {
  const UsbmuxEvent(this.deviceId);

  /// usbmuxd's id for the connection (not the UDID).
  final int deviceId;
}

/// A device was connected, or was already connected when listening began.
final class UsbmuxAttached extends UsbmuxEvent {
  const UsbmuxAttached(
    super.deviceId, {
    required this.udid,
    required this.connectionType,
  });

  /// `SerialNumber`: the device's UDID.
  final String udid;

  /// `USB` or `Network`.
  final String connectionType;

  bool get isUsb => connectionType.toUpperCase() == 'USB';
}

/// A device went away.
final class UsbmuxDetached extends UsbmuxEvent {
  const UsbmuxDetached(super.deviceId);
}

/// The device service could not be reached, refused `Listen`, or dropped
/// the connection.
final class UsbmuxUnavailable implements Exception {
  const UsbmuxUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// usbmuxd's plist wire format: a 16-byte little-endian header (`length`
/// including the header, `version` 1, `message` 8, `tag`) and an XML plist.
abstract final class UsbmuxFrames {
  static const headerLength = 16;
  static const maxFrameLength = 16 * 1024 * 1024;
  static const plistVersion = 1;
  static const plistMessage = 8;

  /// [message] as one frame.
  static Uint8List encode(Map<String, Object> message, {int tag = 1}) {
    final body = utf8.encode(
      PropertyListSerialization.stringWithPropertyList(message),
    );
    final frame = ByteData(headerLength + body.length)
      ..setUint32(0, headerLength + body.length, Endian.little)
      ..setUint32(4, plistVersion, Endian.little)
      ..setUint32(8, plistMessage, Endian.little)
      ..setUint32(12, tag, Endian.little);
    final bytes = frame.buffer.asUint8List()
      ..setRange(headerLength, headerLength + body.length, body);
    return bytes;
  }
}

/// Splits a byte stream into usbmuxd plist messages.
final class UsbmuxFrameDecoder {
  final _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  /// The complete messages [chunk] finishes, in order.
  List<Map<String, Object?>> add(List<int> chunk) {
    final Uint8List bytes;
    if (_pending.isEmpty && chunk is Uint8List) {
      bytes = chunk;
    } else {
      if (_pending.isNotEmpty) _buffer.add(_pending);
      _buffer.add(chunk);
      bytes = _buffer.takeBytes();
    }
    _pending = Uint8List(0);
    final messages = <Map<String, Object?>>[];
    var offset = 0;
    while (bytes.length - offset >= UsbmuxFrames.headerLength) {
      final header = ByteData.sublistView(
        bytes,
        offset,
        offset + UsbmuxFrames.headerLength,
      );
      final length = header.getUint32(0, Endian.little);
      final version = header.getUint32(4, Endian.little);
      final message = header.getUint32(8, Endian.little);
      if (length < UsbmuxFrames.headerLength ||
          length > UsbmuxFrames.maxFrameLength ||
          version != UsbmuxFrames.plistVersion ||
          message != UsbmuxFrames.plistMessage) {
        throw const UsbmuxUnavailable('The device service sent a bad frame.');
      }
      if (bytes.length - offset < length) break;
      final body = utf8.decode(
        Uint8List.sublistView(
          bytes,
          offset + UsbmuxFrames.headerLength,
          offset + length,
        ),
        allowMalformed: true,
      );
      final Object? plist;
      try {
        plist = PropertyListSerialization.propertyListWithString(body);
      } on Object {
        throw const UsbmuxUnavailable(
          'The device service sent a message that is not a property list.',
        );
      }
      if (plist is Map) {
        messages.add({for (final e in plist.entries) '${e.key}': e.value});
      }
      offset += length;
    }
    if (offset < bytes.length) {
      _pending = bytes.sublist(offset);
    }
    return messages;
  }
}

/// Connects to usbmuxd at an address in `USBMUXD_SOCKET_ADDRESS` form
/// (`host:port` or a unix socket path, optionally `unix:`-prefixed).
typedef UsbmuxConnect = Future<Socket> Function(String address);

/// A usbmuxd `Listen` session.
final class UsbmuxListener {
  UsbmuxListener({required this.address, UsbmuxConnect? connect})
    : _connect = connect ?? connectUsbmux;

  final String address;
  final UsbmuxConnect _connect;

  /// The default [UsbmuxConnect].
  static Future<Socket> connectUsbmux(String address) =>
      probe.connectUsbmux(address);

  /// The `Listen` request.
  @visibleForTesting
  static const listenRequest = <String, Object>{
    'MessageType': 'Listen',
    'ClientVersionString': 'xcross',
    'ProgName': 'xcross',
    'kLibUSBMuxVersion': 3,
  };

  /// Attach and detach events until the subscription is cancelled. Devices
  /// already connected arrive first as attaches. The stream ends with a
  /// [UsbmuxUnavailable] error when the service cannot be reached, refuses,
  /// or closes the connection.
  Stream<UsbmuxEvent> listen() {
    Socket? socket;
    StreamSubscription<List<int>>? subscription;
    var cancelled = false;
    late final StreamController<UsbmuxEvent> controller;
    void fail(String message) {
      socket?.destroy();
      socket = null;
      if (controller.isClosed) return;
      controller.addError(UsbmuxUnavailable(message));
      unawaited(controller.close());
    }

    controller = StreamController<UsbmuxEvent>(
      onListen: () async {
        final Socket connected;
        try {
          connected = await _connect(address);
        } on Object catch (error) {
          if (!cancelled) {
            fail('The device service is not reachable at $address ($error).');
          }
          return;
        }
        if (cancelled || controller.isClosed) {
          connected.destroy();
          return;
        }
        socket = connected;
        final decoder = UsbmuxFrameDecoder();
        subscription = connected.listen(
          (chunk) {
            final List<Map<String, Object?>> messages;
            try {
              messages = decoder.add(chunk);
            } on UsbmuxUnavailable catch (error) {
              fail(error.message);
              return;
            }
            for (final message in messages) {
              final event = _event(message);
              if (event case final UsbmuxUnavailable refused) {
                fail(refused.message);
                return;
              }
              if (event is UsbmuxEvent && !controller.isClosed) {
                controller.add(event);
              }
            }
          },
          onError: (Object error) =>
              fail('The device service connection failed ($error).'),
          onDone: () => fail('The device service closed the connection.'),
          cancelOnError: true,
        );
        try {
          connected.add(UsbmuxFrames.encode(listenRequest));
        } on Object catch (error) {
          fail('The device service connection failed ($error).');
        }
      },
      onCancel: () async {
        cancelled = true;
        await subscription?.cancel();
        socket?.destroy();
        socket = null;
      },
    );
    return controller.stream;
  }

  /// The event for [message], a [UsbmuxUnavailable] for a refused `Listen`,
  /// or `null` for messages that change nothing (`Result` 0, `Paired`).
  static Object? _event(Map<String, Object?> message) {
    final id = message['DeviceID'];
    switch (message['MessageType']) {
      case 'Result':
        final number = message['Number'];
        return number == 0 || number == null
            ? null
            : UsbmuxUnavailable(
                'The device service refused to report devices (code $number).',
              );
      case 'Attached':
        final properties = message['Properties'];
        if (id is! int || properties is! Map) return null;
        final udid = properties['SerialNumber'];
        if (udid is! String || udid.isEmpty) return null;
        return UsbmuxAttached(
          id,
          udid: udid,
          connectionType: '${properties['ConnectionType'] ?? 'USB'}',
        );
      case 'Detached':
        return id is int ? UsbmuxDetached(id) : null;
    }
    return null;
  }
}
