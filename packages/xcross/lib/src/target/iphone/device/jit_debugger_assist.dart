// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:dart_mobile_device/shared/device/gdb_remote_client.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Lets a Flutter debug app JIT on iOS 26+, as lldb does for `flutter run`
/// on a Mac (flutter_tools `lib/src/ios/lldb.dart`).
///
/// When the Dart VM maps executable memory it calls
/// `NOTIFY_DEBUGGER_ABOUT_RX_PAGES(base, size)`, and it can run code there
/// only if a debugger then writes into those pages. Otherwise it falls back to
/// its simulator, many times slower (`runtime/vm/virtual_memory_posix.cc` in
/// the Dart SDK). This breaks on that function, writes the pages, returns from
/// it and resumes; the session never sees those stops.
@internal
final class JitDebuggerAssist {
  JitDebuggerAssist(this._gdb, this._log);

  final GdbRemoteClient _gdb;
  final Log _log;

  /// The hook the VM calls; its whole body is one `ret`.
  static const _notifySymbol = '_NOTIFY_DEBUGGER_ABOUT_RX_PAGES';

  /// arm64 `ret` (0xd65f03c0) as it sits in memory.
  static const _ret = 'c0035fd6';

  /// What the VM checks for at the start of the range.
  static const _helpedMarker = 'IHELPED!';

  /// The VM needs every page of the range written; iOS arm64 pages are 16 KB.
  static const _pageSize = 0x4000;

  /// Bytes asked for per `m` packet.
  static const _readChunk = 0x4000;

  /// `Z0` kind: the length of the arm64 instruction it replaces.
  static const _breakpointKind = 4;

  static const _flutterBinary = '/Flutter.framework/Flutter';

  // debugserver's arm64 register numbers.
  static const _x0 = 0x0;
  static const _x1 = 0x1;
  static const _lr = 0x1e;
  static const _sp = 0x1f;
  static const _pc = 0x20;

  int? _main;
  int? _notify;

  /// Call while the app is stopped after `vAttach`, before resuming it.
  ///
  /// Only an arm64 iOS device executable is assisted: a simulator build
  /// (Mach-O platform 7) JITs on its own. Never throws: without the assist the
  /// app still runs, on the Dart simulator.
  Future<void> arm(String attachStop) async {
    try {
      final thread = GdbReplyPacket(
        GdbReply.stopped,
        attachStop,
      ).stopFields['thread'];
      // At dyld's entry the stack starts with the main executable's header.
      final [sp] = await _registers([_sp], thread);
      final main = await _deviceAppMain(_u64(await _read(sp, 8)));
      if (main == null) return;
      // Flutter is not loaded yet; it is by main.
      await _setBreakpoint(main);
      _main = main;
      _gdb.interceptStop = _onStop;
    } on Object catch (e) {
      _log.logWarn('JIT assist off, Dart runs on its simulator: $e');
    }
  }

  bool _onStop(GdbReplyPacket stop) {
    final pc = stop.stopFields[_hexInt(_pc)];
    if (pc == null) return false;
    final address = _u64(GdbReplyPacket.decodeHex(pc));
    if (address != _main && address != _notify) return false;
    unawaited(_handle(address, stop.stopFields['thread']));
    return true;
  }

  Future<void> _handle(int pc, String? thread) async {
    try {
      try {
        pc == _notify ? await _assist(thread) : await _breakAtNotify(pc);
      } finally {
        await _gdb.resume();
      }
    } on Object catch (e) {
      _log.logWarn('JIT assist failed at 0x${_hexInt(pc)}: $e');
    }
  }

  Future<void> _breakAtNotify(int main) async {
    await _ask(['z0,${_hexInt(main)},$_breakpointKind']);
    _main = null;
    final flutter = await _loadAddress(_flutterBinary);
    if (flutter == null) return; // not a Flutter app
    final notify = await _exportAddress(flutter, _notifySymbol);
    if (_hexBytes(await _read(notify, 4)) != _ret) {
      _fail('$_notifySymbol is not a lone ret');
    }
    await _setBreakpoint(notify);
    _notify = notify;
    _log.logTrace('JIT assist: breakpoint at 0x${_hexInt(notify)}');
  }

  /// Writes every page of [x0, x0 + x1), the marker first, then returns from
  /// the hook to its caller.
  Future<void> _assist(String? thread) async {
    final [base, size, lr] = await _registers([_x0, _x1, _lr], thread);
    final marker = _hexBytes(_helpedMarker.codeUnits);
    final zeros = _hexBytes(Uint8List(_helpedMarker.length));
    final length = _hexInt(_helpedMarker.length);
    await _ask([
      for (var page = base; page < base + size; page += _pageSize)
        'M${_hexInt(page)},$length:${page == base ? marker : zeros}',
      'P${_hexInt(_pc)}=${_hexBytes(_le64(lr))}${_threadSuffix(thread)}',
    ]);
  }

  /// `main` of an arm64 iOS device executable at [header], null otherwise.
  Future<int?> _deviceAppMain(int header) async {
    final file = await _machO(header);
    if (file.cpuType != MachOConstants.cpuTypeArm64) return null;
    int? entry;
    for (final command in file.commands) {
      final field = command.offset + 8; // platform, entryoff
      switch (command.type) {
        case MachOConstants.lcBuildVersion
            when file.data.getUint32(field, Endian.little) !=
                MachOConstants.platformIos:
          return null;
        case MachOConstants.lcMain:
          entry = file.data.getUint64(field, Endian.little);
      }
    }
    return entry == null ? null : header + entry;
  }

  /// Address of [symbol], looked up in the export trie of the image at
  /// [header].
  Future<int> _exportAddress(int header, String symbol) async {
    final file = await _machO(header);
    var text = 0;
    var linkedit = 0;
    var linkeditFileOffset = 0;
    int? trieOffset;
    int? trieSize;
    for (final command in file.commands) {
      int u32(int field) =>
          file.data.getUint32(command.offset + field, Endian.little);
      int u64(int field) =>
          file.data.getUint64(command.offset + field, Endian.little);
      switch (command.type) {
        case MachOConstants.lcSegment64: // segname, vmaddr, fileoff
          switch (file.fixedName(command.offset + 8)) {
            case '__TEXT':
              text = u64(24);
            case '__LINKEDIT':
              (linkedit, linkeditFileOffset) = (u64(24), u64(40));
          }
        case MachOConstants.lcDyldExportsTrie: // dataoff, datasize
          (trieOffset, trieSize) = (u32(8), u32(12));
        case MachOConstants.lcDyldInfo ||
            MachOConstants.lcDyldInfoOnly: // export_off, export_size
          trieOffset ??= u32(40);
          trieSize ??= u32(44);
      }
    }
    if (trieOffset == null || trieSize == null) {
      _fail('the image at 0x${_hexInt(header)} has no export trie');
    }
    // The trie lies in __LINKEDIT; header - text is the image's slide.
    final trie = await _read(
      header - text + linkedit + trieOffset - linkeditFileOffset,
      trieSize,
    );
    final offset = _lookupExport(trie, symbol) ?? _fail('no export $symbol');
    return header + offset;
  }

  Future<int?> _loadAddress(String pathSuffix) async {
    final options = jsonEncode({'fetch_all_solibs': true});
    final [reply] = await _ask(['jGetLoadedDynamicLibrariesInfos:$options']);
    final Object? info = jsonDecode(reply);
    if (info case {'images': final List<Object?> images}) {
      for (final image in images) {
        if (image case {
          'pathname': final String path,
          'load_address': final int address,
        } when path.endsWith(pathSuffix)) {
          return address;
        }
      }
    }
    return null;
  }

  Future<MachOFile> _machO(int header) async {
    final head = await _read(header, MachOConstants.headerSize64);
    final fields = ByteData.sublistView(head);
    if (fields.getUint32(0, Endian.little) != MachOConstants.magic64) {
      _fail('no 64-bit Mach-O at 0x${_hexInt(header)}');
    }
    final commands = await _read(
      header + MachOConstants.headerSize64,
      fields.getUint32(20, Endian.little), // sizeofcmds
    );
    return MachOFile.parse(
      Uint8List.fromList([...head, ...commands]),
      invalid: (message) => _fail('Mach-O at 0x${_hexInt(header)}: $message'),
    );
  }

  Future<void> _setBreakpoint(int address) =>
      _ask(['Z0,${_hexInt(address)},$_breakpointKind']);

  Future<List<int>> _registers(List<int> numbers, String? thread) async => [
    for (final reply in await _ask([
      for (final number in numbers)
        'p${_hexInt(number)}${_threadSuffix(thread)}',
    ]))
      _u64(GdbReplyPacket.decodeHex(reply)),
  ];

  Future<Uint8List> _read(int address, int length) async {
    final replies = await _ask([
      for (var at = address; at < address + length; at += _readChunk)
        'm${_hexInt(at)},${_hexInt(min(_readChunk, address + length - at))}',
    ]);
    return Uint8List.fromList([
      for (final reply in replies) ...GdbReplyPacket.decodeHex(reply),
    ]);
  }

  /// Sends [requests] as one batch; an error or empty reply fails the assist.
  Future<List<String>> _ask(List<String> requests) async {
    final replies = await _gdb.exchange(requests);
    for (final (index, reply) in replies.indexed) {
      if (reply.isEmpty || reply.startsWith('E')) {
        _fail('debugserver answered "$reply" to ${requests[index]}');
      }
    }
    return replies;
  }

  /// The export offset of [symbol] in a dyld export trie
  /// (`<mach-o/loader.h>`), or null if the trie does not have it.
  static int? _lookupExport(Uint8List trie, String symbol) {
    var node = 0;
    var rest = symbol;
    while (true) {
      final (terminalSize, start) = _uleb128(trie, node);
      if (rest.isEmpty) {
        if (terminalSize == 0) return null;
        final (_, offsetAt) = _uleb128(trie, start); // skip the flags
        return _uleb128(trie, offsetAt).$1;
      }
      var at = start + terminalSize;
      final children = trie[at++];
      int? next;
      for (var i = 0; i < children && next == null; i++) {
        final end = trie.indexOf(0, at);
        final edge = String.fromCharCodes(trie, at, end);
        final (child, after) = _uleb128(trie, end + 1);
        at = after;
        if (rest.startsWith(edge)) {
          next = child;
          rest = rest.substring(edge.length);
        }
      }
      if (next == null) return null;
      node = next;
    }
  }

  /// Decodes the ULEB128 at [start]: its value and the offset after it.
  static (int, int) _uleb128(Uint8List bytes, int start) {
    var value = 0;
    var shift = 0;
    var at = start;
    while (true) {
      final byte = bytes[at++];
      value |= (byte & 0x7f) << shift;
      shift += 7;
      if (byte < 0x80) return (value, at);
    }
  }

  static Never _fail(String reason) => throw XcrossError(reason);

  static String _threadSuffix(String? thread) =>
      thread == null ? '' : ';thread:$thread;';

  static String _hexInt(int value) => value.toRadixString(16);

  static String _hexBytes(List<int> bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  static int _u64(Uint8List bytes) =>
      ByteData.sublistView(bytes).getUint64(0, Endian.little);

  static Uint8List _le64(int value) =>
      (ByteData(8)..setUint64(0, value, Endian.little)).buffer.asUint8List();
}
