// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_mobile_device/host/shared/network/native_device_sockets.dart';
import 'package:dart_mobile_device/shared/device/gdb_remote_client.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/target/iphone/device/jit_debugger_assist.dart';

import 'test_log_output.dart';

const _sp = 0x16f000000;
const _app = 0x100000000;
const _main = _app + 0x4000;
const _flutter = 0x200000000;
const _notify = _flutter + 0x1000;
const _pages = 0x300000000;
const _lr = 0x200001234;

void main() {
  late FakeDebugserver device;
  late GdbRemoteClient gdb;

  Future<void> connect({required int platform}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final accepted = server.first;
    gdb = GdbRemoteClient(
      sockets: const NativeDeviceSockets(),
      log: testLog(),
      host: server.address.address,
      port: server.port,
    );
    addTearDown(gdb.close);
    await gdb.connect();
    device = FakeDebugserver(await accepted, platform: platform);
  }

  test('assists NOTIFY_DEBUGGER_ABOUT_RX_PAGES and hides its stops', () async {
    await connect(platform: 2);
    final crash = 'T0bthread:1;20:${_le(0x1234)};';
    final received = Completer<void>();
    final seen = <String>[];
    gdb.replies.listen((packet) {
      seen.add(packet.payload);
      if (packet.payload == crash) received.complete();
    });

    await JitDebuggerAssist(gdb, testLog()).arm('T11thread:1;');
    expect(device.breakpoints, {_main});

    await device.stopAt(_main);
    expect(device.breakpoints, {_notify});

    await device.stopAt(_notify);
    expect(device.writes, [
      'M300000000,8:4948454c50454421',
      'M300004000,8:0000000000000000',
    ]);
    expect(device.pc, _lr);

    device.send(crash);
    await received.future.timeout(const Duration(seconds: 2));
    expect(seen, [crash]);
  });

  test('leaves a simulator build alone', () async {
    await connect(platform: 7);
    await JitDebuggerAssist(gdb, testLog()).arm('T11thread:1;');
    expect(device.breakpoints, isEmpty);
    expect(gdb.interceptStop, isNull);
  });
}

String _le(int value) => [
  for (final b in FakeDebugserver._u64(value))
    b.toRadixString(16).padLeft(2, '0'),
].join();

/// debugserver over [socket] for a launched app: its executable at [_app],
/// and Flutter at [_flutter], whose export trie leads to a lone ret.
@internal
final class FakeDebugserver {
  FakeDebugserver(this.socket, {required int platform}) {
    _put(_sp, _u64(_app));
    _put(_app, _machO([_buildVersion(platform), _entry(_main - _app)]));
    _put(
      _flutter,
      _machO([
        _segment('__TEXT', vmaddr: 0, fileoff: 0),
        _segment('__LINKEDIT', vmaddr: 0x10000, fileoff: 0x8000),
        _exportsTrie(dataoff: 0x8000, size: _trie.length),
      ]),
    );
    _put(_flutter + 0x10000, _trie);
    _put(_notify, [0xc0, 0x03, 0x5f, 0xd6]);
    socket.listen(_onData);
  }

  final Socket socket;
  final _memory = <int, int>{};
  final _buffer = <int>[];
  final breakpoints = <int>{};
  final writes = <String>[];
  int? pc;
  Completer<void>? _resumed;

  /// Reports a breakpoint stop at [address] and waits for the resume.
  Future<void> stopAt(int address) {
    final resumed = _resumed = Completer<void>();
    send('T05thread:1;20:${_le(address)};reason:breakpoint;');
    return resumed.future.timeout(const Duration(seconds: 2));
  }

  void send(String payload) {
    final escaped = payload.replaceAllMapped(
      RegExp(r'[$#}*]'),
      (m) => '}${String.fromCharCode(m[0]!.codeUnitAt(0) ^ 0x20)}',
    );
    var sum = 0;
    for (final unit in escaped.codeUnits) {
      sum = (sum + unit) & 0xff;
    }
    socket.add('\$$escaped#${sum.toRadixString(16).padLeft(2, '0')}'.codeUnits);
  }

  void _onData(List<int> chunk) {
    _buffer.addAll(chunk);
    while (true) {
      final start = _buffer.indexOf(0x24);
      final end = _buffer.indexOf(0x23);
      if (start < 0 || end < 0 || _buffer.length < end + 3) return;
      final raw = _buffer.sublist(start + 1, end);
      _buffer.removeRange(0, end + 3);
      final payload = <int>[];
      for (var i = 0; i < raw.length; i++) {
        payload.add(raw[i] == 0x7d ? raw[++i] ^ 0x20 : raw[i]);
      }
      _handle(String.fromCharCodes(payload));
    }
  }

  void _handle(String request) {
    final args = request.substring(1).split(RegExp('[,:;=]'));
    int hex(int i) => int.parse(args[i], radix: 16);
    switch (request[0]) {
      case 'c':
        _resumed?.complete();
      case 'm':
        send(_hexAt(hex(0), hex(1)));
      case 'p':
        send(
          _le(switch (args[0]) {
            '1f' => _sp,
            '0' => _pages,
            '1' => 0x8000,
            '1e' => _lr,
            _ => 0,
          }),
        );
      case 'Z':
        breakpoints.add(hex(1));
        send('OK');
      case 'z':
        breakpoints.remove(hex(1));
        send('OK');
      case 'M':
        writes.add(request);
        send('OK');
      case 'P':
        pc = int.parse(
          [for (var i = 14; i >= 0; i -= 2) args[1].substring(i, i + 2)].join(),
          radix: 16,
        );
        send('OK');
      case 'j':
        send(
          '{"images":[{"load_address":$_flutter,'
          '"pathname":"/private/var/x/Frameworks/Flutter.framework/Flutter"}]}',
        );
      default:
        send('');
    }
  }

  String _hexAt(int address, int size) => [
    for (var i = 0; i < size; i++)
      (_memory[address + i] ?? 0).toRadixString(16).padLeft(2, '0'),
  ].join();

  void _put(int address, List<int> bytes) {
    for (var i = 0; i < bytes.length; i++) {
      _memory[address + i] = bytes[i];
    }
  }

  /// A root with one edge, NOTIFY_DEBUGGER_ABOUT_RX_PAGES, to a terminal node
  /// whose export offset is 0x1000 (ULEB128 80 20).
  static final List<int> _trie = () {
    const edge = '_NOTIFY_DEBUGGER_ABOUT_RX_PAGES';
    const child = 2 + edge.length + 1 + 1;
    return [0, 1, ...edge.codeUnits, 0, child, 3, 0, 0x80, 0x20, 0];
  }();

  static List<int> _machO(List<List<int>> commands) {
    final body = [for (final c in commands) ...c];
    return [
      ..._u32(0xfeedfacf),
      ..._u32(0x0100000c),
      ..._u32(0),
      ..._u32(2),
      ..._u32(commands.length),
      ..._u32(body.length),
      ..._u32(0),
      ..._u32(0),
      ...body,
    ];
  }

  static List<int> _buildVersion(int platform) => [
    ..._u32(0x32),
    ..._u32(24),
    ..._u32(platform),
    ...List.filled(12, 0),
  ];

  static List<int> _entry(int offset) => [
    ..._u32(0x80000028),
    ..._u32(24),
    ..._u64(offset),
    ..._u64(0),
  ];

  static List<int> _segment(
    String name, {
    required int vmaddr,
    required int fileoff,
  }) => [
    ..._u32(0x19),
    ..._u32(72),
    ...name.codeUnits,
    ...List.filled(16 - name.length, 0),
    ..._u64(vmaddr),
    ..._u64(0x10000),
    ..._u64(fileoff),
    ..._u64(0x10000),
    ...List.filled(16, 0),
  ];

  static List<int> _exportsTrie({required int dataoff, required int size}) => [
    ..._u32(0x80000033),
    ..._u32(16),
    ..._u32(dataoff),
    ..._u32(size),
  ];

  static List<int> _u32(int v) =>
      (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();

  static List<int> _u64(int v) =>
      (ByteData(8)..setUint64(0, v, Endian.little)).buffer.asUint8List();
}
