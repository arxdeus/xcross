// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';

/// GDB-remote packet type.
enum GdbReply {
  /// `O` packet (hex-encoded stdout from the app).
  stdout,

  /// `T` / `S` (signal stop).
  stopped,

  /// `W` (clean exit).
  exited,

  /// `X` (signal kill).
  terminated,

  /// Any other payload.
  other,
}

/// Decoded GDB-remote reply with its raw payload string.
final class GdbReplyPacket {
  const GdbReplyPacket(this.type, this.payload);

  final GdbReply type;
  final String payload;

  /// POSIX SIGTRAP, how debugger breakpoints and the attach hand-off report.
  static const sigtrap = 5;

  /// GDB stop-reply fields that name a debugger stop without `reason:`.
  static const _standaloneStopReasons = [
    'watch',
    'rwatch',
    'awatch',
    'swbreak',
    'hwbreak',
  ];

  /// For [GdbReply.stopped]: the POSIX signal number in a `T`/`S` packet,
  /// e.g. 11 (SIGSEGV) or 6 (SIGABRT). Null when the payload has no
  /// parseable signal byte.
  int? get stopSignal {
    if (type != GdbReply.stopped || payload.length < 3) return null;
    return int.tryParse(payload.substring(1, 3), radix: 16);
  }

  /// Key/value details in a debugserver T stop reply. S replies have no fields.
  Map<String, String> get stopFields {
    if (type != GdbReply.stopped || payload.length < 4 || payload[0] != 'T') {
      return const {};
    }
    final fields = <String, String>{};
    for (final part in payload.substring(3).split(';')) {
      final separator = part.indexOf(':');
      if (separator > 0) {
        fields[part.substring(0, separator)] = part.substring(separator + 1);
      }
    }
    return fields;
  }

  /// Debugger stop reason, including GDB's standalone watchpoint/breakpoint
  /// fields that do not require a `reason:` field.
  String? get stopReason {
    final fields = stopFields;
    if (fields['reason'] case final String reason) return reason;
    for (final name in _standaloneStopReasons) {
      if (fields.containsKey(name)) return name;
    }
    return null;
  }

  /// A repeated stop at the same execution point must not be resumed forever.
  ///
  /// Formatted as `signal:thread:pc`, where pc falls back to debugserver's
  /// register 0x20 and finally to the raw payload.
  String get stopIdentity {
    final fields = stopFields;
    return '${stopSignal ?? 'unknown'}:${fields['thread'] ?? ''}:'
        '${fields['pc'] ?? fields['20'] ?? payload}';
  }

  /// Human name for [stopSignal], for the signals a launch actually hits.
  String get stopDescription => switch (stopSignal) {
    4 => 'SIGILL',
    sigtrap => 'SIGTRAP',
    6 => 'SIGABRT (uncaught exception or Kotlin/Native crash)',
    8 => 'SIGFPE',
    10 => 'SIGBUS',
    11 => 'SIGSEGV (bad memory access)',
    // debugserver reports Mach exceptions as 0x90 + the EXC_* number.
    0x91 => 'EXC_BAD_ACCESS (Mach memory fault)',
    0x92 => 'EXC_BAD_INSTRUCTION',
    0x93 => 'EXC_ARITHMETIC',
    0x94 => 'EXC_EMULATION',
    0x95 => 'EXC_SOFTWARE',
    final int s => 'signal $s',
    null => 'unknown signal',
  };

  /// Whether this stop must be reported rather than resumed as an attach pause.
  /// A bare first SIGTRAP may be an attach hand-off; a named stop is not.
  bool get isFatalStop => switch (stopSignal) {
    null => type == GdbReply.stopped,
    sigtrap => _isNamedStop,
    _ => true,
  };

  /// A stop that carries a Mach exception type or a debugger stop reason.
  bool get _isNamedStop =>
      stopFields.containsKey('metype') || stopReason != null;

  /// For [GdbReply.stdout]: hex-decoded bytes of the `O` payload.
  Uint8List get stdoutBytes => decodeHex(payload.substring(1));

  /// Bytes of a hex reply, skipping any pair that is not hex.
  static Uint8List decodeHex(String hex) {
    final out = <int>[];
    for (var i = 0; i + 1 < hex.length; i += 2) {
      final byte = int.tryParse(hex.substring(i, i + 2), radix: 16);
      if (byte != null) out.add(byte);
    }
    return Uint8List.fromList(out);
  }
}

/// Minimal GDB-remote client over raw TCP: attach, resume, drain stdout
/// (`O` packets), and detect process exit (`W`/`X`).
final class GdbRemoteClient {
  GdbRemoteClient({
    required this.log,
    required this.sockets,
    required this.host,
    required this.port,
  });
  final Log log;
  final DeviceSockets sockets;

  final String host;
  final int port;

  Socket? _socket;

  final _buffer = <int>[];

  final _replyController = StreamController<GdbReplyPacket>.broadcast();

  /// Requests awaiting their reply; debugserver answers in order.
  final _pending = Queue<Completer<String>>();

  Stream<GdbReplyPacket> get replies => _replyController.stream;

  /// Claims a stop before [replies] sees it, returning true when it handles
  /// the stop itself (the JIT assist's own breakpoints).
  bool Function(GdbReplyPacket stop)? interceptStop;

  static const _packetStart = 0x24;
  static const _packetEnd = 0x23;
  static const _checksumWidth = 2;

  /// `}`: the next byte is XORed with [_escapeXor].
  static const _escape = 0x7d;
  static const _escapeXor = 0x20;

  /// `*`: repeat the previous byte; the next byte is the count plus
  /// [_runLengthBias].
  static const _runLength = 0x2a;
  static const _runLengthBias = 29;

  Future<void> connect() async {
    final rawHost = ProcessRunner.unbracketHost(host);
    try {
      _socket = await sockets.connect(rawHost, port);
    } catch (e) {
      throw TunnelError('debugproxy connect failed: $e');
    }
    _socket!.listen(
      _onData,
      onError: (_) => _replyController.close(),
      onDone: _replyController.close,
    );
  }

  /// Send the no-ack handshake.
  Future<void> start() async {
    await _sendRaw('+');
    final response = await _exchange('QStartNoAckMode');
    // The response is still sent in acknowledgement mode. debugserver
    // switches modes only after receiving this final acknowledgement.
    await _sendRaw('+');
    if (response != 'OK') {
      throw TunnelError('debugproxy: no-ack mode rejected: $response');
    }
    await _exchangeOptional('QThreadSuffixSupported');
    await _exchangeOptional('QListThreadsInStopReply');
  }

  Future<void> _exchangeOptional(String payload) async {
    try {
      await _exchange(payload, timeout: const Duration(seconds: 2));
    } on TunnelError {
      log.logTrace('debugproxy: $payload not supported, continuing');
    }
  }

  /// `vAttach;<pid hex>`. Returns the raw stop reply (T-packet).
  Future<String> attach(int pid) async {
    final reply = await _exchange('vAttach;${pid.toRadixString(16)}');
    if (!reply.startsWith('T') && !reply.startsWith('S')) {
      throw TunnelError('vAttach rejected: $reply');
    }
    return reply;
  }

  /// Send `c` (continue) without waiting for a reply.
  Future<void> resume() => _sendFramed('c');

  /// Best-effort `k` (kill). Never block forever on a wedged debugproxy flush.
  Future<void> kill() async {
    try {
      await _sendFramed('k').timeout(const Duration(milliseconds: 500));
    } on Object catch (e) {
      log.logTrace('debugproxy: kill send failed: $e');
    }
  }

  Future<void> close() async {
    _socket?.close().ignore();
    final s = _socket;
    _socket = null;
    s?.destroy();
    if (!_replyController.isClosed) await _replyController.close();
  }

  Future<String> _exchange(
    String payload, {
    Duration timeout = const Duration(seconds: 5),
  }) async => (await exchange([payload], timeout: timeout)).single;

  /// Sends [payloads] in one write and returns their replies in order, one
  /// round trip for the whole batch.
  Future<List<String>> exchange(
    List<String> payloads, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final completers = [for (final _ in payloads) Completer<String>()];
    _pending.addAll(completers);
    try {
      await _sendRaw(payloads.map(_framed).join());
      return await Future.wait([
        for (final c in completers) c.future,
      ]).timeout(timeout);
    } on TimeoutException {
      throw TunnelError(
        'debugproxy: timeout waiting for response to ${payloads.first}',
      );
    } finally {
      completers.forEach(_pending.remove);
    }
  }

  Future<void> _sendFramed(String payload) => _sendRaw(_framed(payload));

  static String _framed(String payload) {
    final escaped = payload.replaceAllMapped(
      RegExp(r'[$#}*]'),
      (m) => String.fromCharCodes([_escape, m[0]!.codeUnitAt(0) ^ _escapeXor]),
    );
    final checksum = _checksum(
      escaped,
    ).toRadixString(16).padLeft(_checksumWidth, '0');
    return '\$$escaped#$checksum';
  }

  Future<void> _sendRaw(String text) async {
    final s = _socket;
    if (s == null) throw TunnelError('debugproxy: not connected');
    s.add(text.codeUnits);
    await s.flush();
  }

  void _onData(Uint8List chunk) {
    _buffer.addAll(chunk);
    _drainPackets();
  }

  void _drainPackets() {
    while (true) {
      final start = _buffer.indexOf(_packetStart);
      if (start < 0) {
        _buffer.clear();
        break;
      }
      if (start > 0) _buffer.removeRange(0, start);

      final hash = _buffer.indexOf(_packetEnd);
      if (hash < 0 || _buffer.length < hash + 3) break;

      final payload = _unescape(_buffer.sublist(1, hash));
      _buffer.removeRange(0, hash + 3);

      _dispatchPacket(payload);
    }
  }

  void _dispatchPacket(String payload) {
    final packet = _classify(payload);
    // App output and exits are never replies; `OK` reads as output but is one.
    final unsolicited = switch (packet.type) {
      GdbReply.stdout => payload != 'OK',
      GdbReply.exited || GdbReply.terminated => true,
      _ => false,
    };
    if (!unsolicited && _pending.isNotEmpty) {
      _pending.removeFirst().complete(payload);
      return;
    }
    if (packet.type == GdbReply.stopped &&
        (interceptStop?.call(packet) ?? false)) {
      return;
    }
    if (!_replyController.isClosed) _replyController.add(packet);
  }

  /// Undoes `}` escapes and `*` run-length encoding.
  static String _unescape(List<int> bytes) {
    final out = <int>[];
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] == _escape && i + 1 < bytes.length) {
        out.add(bytes[++i] ^ _escapeXor);
      } else if (bytes[i] == _runLength &&
          out.isNotEmpty &&
          i + 1 < bytes.length) {
        out.addAll(List.filled(bytes[++i] - _runLengthBias, out.last));
      } else {
        out.add(bytes[i]);
      }
    }
    return String.fromCharCodes(out);
  }

  static GdbReplyPacket _classify(String payload) {
    final first = payload.isEmpty ? '' : payload[0];
    final type = switch (first) {
      'O' => GdbReply.stdout,
      'T' || 'S' => GdbReply.stopped,
      'W' => GdbReply.exited,
      'X' => GdbReply.terminated,
      _ => GdbReply.other,
    };
    return GdbReplyPacket(type, payload);
  }

  static int _checksum(String s) {
    var sum = 0;
    for (final b in s.codeUnits) {
      sum = (sum + b) & 0xff;
    }
    return sum;
  }
}
