part of 'native_asset_linkage.dart';

const _chainedFixups = 0x80000034;

Set<String> _lazyOnlyBindings(MachOFile file) {
  int? info;
  for (final command in file.commands) {
    if (command.type == _chainedFixups) return const {};
    if (command.type != _dyldInfo && command.type != _dyldInfoOnly) continue;
    if (info != null || command.size != _dyldInfoMinimumSize) return const {};
    info = command.offset;
  }
  if (info == null) return const {};
  final eager = <String>{};
  final lazy = <String>{};
  var previousEnd =
      MachOConstants.headerSize64 + file.data.getUint32(20, Endian.little);
  try {
    for (final field in [16, 24, 32]) {
      final offset = file.data.getUint32(info + field, Endian.little);
      final size = file.data.getUint32(info + field + 4, Endian.little);
      if (size == 0) continue;
      if (offset < previousEnd ||
          !MachOFile.rangeFits(offset, size, file.bytes.length)) {
        return const {};
      }
      previousEnd = offset + size;
      final stream = DyldBindStream(
        Uint8List.sublistView(file.bytes, offset, previousEnd),
      );
      stream.read(
        field == 32 ? lazy : eager,
        lazy: field == 32,
        weak: field == 24,
      );
    }
  } on FormatException {
    return const {};
  }
  return lazy..removeAll(eager);
}

@internal
final class DyldBindStream {
  DyldBindStream(this.bytes);

  final Uint8List bytes;
  int cursor = 0;

  int _next() {
    if (cursor == bytes.length) throw const FormatException();
    return bytes[cursor++];
  }

  void _skipLeb({bool signed = false}) {
    for (var i = 0; i < 9; i++) {
      if (_next() < 0x80) return;
    }
    final last = _next();
    if (last != 0 && last != (signed ? 0x7f : 1)) throw const FormatException();
  }

  String _symbol() {
    final start = cursor;
    while (_next() != 0) {}
    if (cursor == start + 1) throw const FormatException();
    return utf8.decode(Uint8List.sublistView(bytes, start, cursor - 1));
  }

  void read(
    Set<String> names, {
    required bool lazy,
    required bool weak,
    void Function(String symbol, int ordinal, int opcodeOffset)? onBind,
    void Function(int ordinal, int offset, int width)? onOrdinal,
  }) {
    String? symbol;
    var hasSegment = false;
    int? ordinal = weak ? 0 : null;
    var opcodeOffset = -1;
    var bound = false;
    var done = false;
    while (cursor < bytes.length) {
      final byte = _next();
      if (byte == 0) {
        if (!bound && !done) throw const FormatException();
        done = true;
        bound = false;
        symbol = null;
        hasSegment = false;
        ordinal = weak ? 0 : null;
        continue;
      }
      if ((done && !lazy) || (lazy && bound)) throw const FormatException();
      done = false;
      bound = false;
      switch (byte) {
        case >= 0x10 && <= 0x1f || 0x30 || 0x3d || 0x3e || 0x3f:
          ordinal = byte < 0x20 ? byte & 15 : 0;
          if (ordinal != 0) onOrdinal?.call(ordinal, cursor - 1, 0);
        case 0x20:
          final start = cursor;
          _skipLeb();
          ordinal = switch (cursor - start) {
            1 => bytes[start],
            2 => (bytes[start] & 0x7f) | (bytes[start + 1] << 7),
            _ => throw const FormatException(),
          };
          if (ordinal != 0) onOrdinal?.call(ordinal, start, cursor - start);
        case 0x40 || 0x41 || 0x48:
          if (lazy && symbol != null) throw const FormatException();
          opcodeOffset = cursor - 1;
          symbol = _symbol();
          if (!lazy) names.add(symbol);
          bound = weak && byte == 0x48;
        case 0x51 || 0x52 || 0x53:
          if (lazy) throw const FormatException();
        case 0x60:
          _skipLeb(signed: true);
        case >= 0x70 && <= 0x7f:
          _skipLeb();
          hasSegment = true;
        case 0x80:
          if (lazy || !hasSegment) throw const FormatException();
          _skipLeb();
        case 0x90 || 0xa0 || >= 0xb0 && <= 0xbf || 0xc0:
          if (symbol == null || !hasSegment || ordinal == null) {
            throw const FormatException();
          }
          if (lazy && byte != 0x90) throw const FormatException();
          if (byte == 0xc0) {
            final start = cursor;
            _skipLeb();
            if (bytes[cursor - 1] == 0 || cursor - start > 5) {
              throw const FormatException();
            }
          }
          if (byte == 0xa0 || byte == 0xc0) _skipLeb();
          onBind?.call(symbol, ordinal, opcodeOffset);
          if (lazy) names.add(symbol);
          bound = true;
        default:
          throw const FormatException();
      }
    }
    if (!done) throw const FormatException();
  }
}
