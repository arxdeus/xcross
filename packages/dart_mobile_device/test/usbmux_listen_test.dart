// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_mobile_device/host/shared/usbmux_listen.dart';
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';

@internal
Map<String, Object> attached(int id, String udid, [String type = 'USB']) => {
  'MessageType': 'Attached',
  'DeviceID': id,
  'Properties': {'ConnectionType': type, 'DeviceID': id, 'SerialNumber': udid},
};

void main() {
  group('usbmux frames', () {
    test('header carries length, version 1, message 8 and the tag', () {
      final frame = UsbmuxFrames.encode(const {
        'MessageType': 'Listen',
      }, tag: 7);
      final header = ByteData.sublistView(frame);
      expect(header.getUint32(0, Endian.little), frame.length);
      expect(header.getUint32(4, Endian.little), 1);
      expect(header.getUint32(8, Endian.little), 8);
      expect(header.getUint32(12, Endian.little), 7);
      final body = utf8.decode(frame.sublist(16));
      expect(PropertyListSerialization.propertyListWithString(body), {
        'MessageType': 'Listen',
      });
    });

    test('decoder joins split frames and splits joined ones', () {
      final a = UsbmuxFrames.encode(attached(1, 'A'));
      final b = UsbmuxFrames.encode(const {
        'MessageType': 'Detached',
        'DeviceID': 1,
      });
      final decoder = UsbmuxFrameDecoder();
      expect(decoder.add(a.sublist(0, 10)), isEmpty);
      final all = [...a.sublist(10), ...b];
      final messages = decoder.add(all);
      expect(messages.map((m) => m['MessageType']), ['Attached', 'Detached']);
    });

    test('decoder rejects oversized frames and invalid header fields', () {
      Uint8List headerOnly({
        required int length,
        int version = UsbmuxFrames.plistVersion,
        int message = UsbmuxFrames.plistMessage,
      }) {
        final data = ByteData(UsbmuxFrames.headerLength)
          ..setUint32(0, length, Endian.little)
          ..setUint32(4, version, Endian.little)
          ..setUint32(8, message, Endian.little)
          ..setUint32(12, 1, Endian.little);
        return data.buffer.asUint8List();
      }

      expect(
        () => UsbmuxFrameDecoder().add(
          headerOnly(length: UsbmuxFrames.maxFrameLength + 1),
        ),
        throwsA(isA<UsbmuxUnavailable>()),
      );
      expect(
        () => UsbmuxFrameDecoder().add(headerOnly(length: 0xFFFFFFFF)),
        throwsA(isA<UsbmuxUnavailable>()),
      );
      expect(
        () => UsbmuxFrameDecoder().add(
          headerOnly(length: UsbmuxFrames.headerLength, version: 2),
        ),
        throwsA(isA<UsbmuxUnavailable>()),
      );
      expect(
        () => UsbmuxFrameDecoder().add(
          headerOnly(length: UsbmuxFrames.headerLength, message: 99),
        ),
        throwsA(isA<UsbmuxUnavailable>()),
      );
    });
  });

  group('Listen session', () {
    late ServerSocket server;
    late StreamController<Socket> clients;

    Future<Map<String, Object?>> readRequest(Socket client) {
      final decoder = UsbmuxFrameDecoder();
      final completer = Completer<Map<String, Object?>>();
      late final StreamSubscription<Uint8List> sub;
      sub = client.listen(
        (chunk) {
          final frames = decoder.add(chunk);
          if (frames.isNotEmpty && !completer.isCompleted) {
            completer.complete(frames.first);
            unawaited(sub.cancel());
          }
        },
        onError: (Object error) {
          if (!completer.isCompleted) completer.completeError(error);
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.completeError(StateError('EOF before complete frame'));
          }
        },
      );
      return completer.future;
    }

    setUp(() async {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      clients = StreamController<Socket>();
      server.listen(clients.add);
    });
    tearDown(() async {
      await server.close();
      await clients.close();
    });

    String address() => '127.0.0.1:${server.port}';

    test('sends Listen and reports attaches and detaches', () async {
      final events = <UsbmuxEvent>[];
      final received = Completer<void>();
      final listener = UsbmuxListener(address: address());
      final subscription = listener.listen().listen((event) {
        events.add(event);
        if (events.length == 3 && !received.isCompleted) received.complete();
      });
      final client = await clients.stream.first;
      final decoded = await readRequest(client);
      expect(decoded['MessageType'], 'Listen');

      client
        ..add(UsbmuxFrames.encode(const {'MessageType': 'Result', 'Number': 0}))
        ..add(UsbmuxFrames.encode(attached(3, '00008030-AAA')))
        ..add(UsbmuxFrames.encode(attached(4, 'BBB', 'Network')))
        ..add(
          UsbmuxFrames.encode(const {'MessageType': 'Detached', 'DeviceID': 3}),
        );
      await client.flush();
      await received.future;

      expect(events, hasLength(3));
      final first = events[0] as UsbmuxAttached;
      expect(first.deviceId, 3);
      expect(first.udid, '00008030-AAA');
      expect(first.isUsb, isTrue);
      expect((events[1] as UsbmuxAttached).isUsb, isFalse);
      expect(events[2], isA<UsbmuxDetached>());
      await subscription.cancel();
      client.destroy();
    });

    test(
      'a closed connection ends the stream with UsbmuxUnavailable',
      () async {
        final done = Completer<Object>();
        UsbmuxListener(
          address: address(),
        ).listen().listen((_) {}, onError: done.complete);
        final client = await clients.stream.first;
        await readRequest(client);
        client.destroy();
        expect(await done.future, isA<UsbmuxUnavailable>());
      },
    );

    test('a refused Listen is an error', () async {
      final done = Completer<Object>();
      UsbmuxListener(
        address: address(),
      ).listen().listen((_) {}, onError: done.complete);
      final client = await clients.stream.first;
      await readRequest(client);
      client.add(
        UsbmuxFrames.encode(const {'MessageType': 'Result', 'Number': 3}),
      );
      final error = await done.future;
      expect(error, isA<UsbmuxUnavailable>());
      expect('$error', contains('code 3'));
      client.destroy();
    });

    test('cancelling while connect is pending destroys the socket', () async {
      final pendingConnect = Completer<Socket>();
      final listener = UsbmuxListener(
        address: address(),
        connect: (_) => pendingConnect.future,
      );
      final subscription = listener.listen().listen((_) {});
      await subscription.cancel();

      final rawSocket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final serverSide = await clients.stream.first;
      final serverClosed = serverSide.drain<void>();
      pendingConnect.complete(rawSocket);
      // Listener must destroy the late socket rather than leaking it.
      await serverClosed;
      serverSide.destroy();
    });
  });

  test('an unreachable service is an error, not a hang', () async {
    final unused = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = unused.port;
    await unused.close();
    final error = await UsbmuxListener(
      address: '127.0.0.1:$port',
    ).listen().first.then<Object>((e) => e, onError: (Object e) => e);
    expect(error, isA<UsbmuxUnavailable>());
  });
}
