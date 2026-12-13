// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

// CCITTFaxDecode: ITU-T T.4 (Group 3, 1D and 2D) and T.6 (Group 4).

const _whiteCodes = <String>[
  // Terminating codes 0..63.
  '00110101', '000111', '0111', '1000', '1011', '1100', '1110', '1111', //
  '10011', '10100', '00111', '01000', '001000', '000011', '110100', //
  '110101', '101010', '101011', '0100111', '0001100', '0001000', //
  '0010111', '0000011', '0000100', '0101000', '0101011', '0010011', //
  '0100100', '0011000', '00000010', '00000011', '00011010', '00011011', //
  '00010010', '00010011', '00010100', '00010101', '00010110', '00010111', //
  '00101000', '00101001', '00101010', '00101011', '00101100', '00101101', //
  '00000100', '00000101', '00001010', '00001011', '01010010', '01010011', //
  '01010100', '01010101', '00100100', '00100101', '01011000', '01011001', //
  '01011010', '01011011', '01001010', '01001011', '00110010', '00110011', //
  '00110100',
];

const _whiteMakeup = <String>[
  // 64, 128, ... 1728.
  '11011', '10010', '010111', '0110111', '00110110', '00110111', //
  '01100100', '01100101', '01101000', '01100111', '011001100', //
  '011001101', '011010010', '011010011', '011010100', '011010101', //
  '011010110', '011010111', '011011000', '011011001', '011011010', //
  '011011011', '010011000', '010011001', '010011010', '011000', //
  '010011011',
];

const _blackCodes = <String>[
  '0000110111', '010', '11', '10', '011', '0011', '0010', '00011', //
  '000101', '000100', '0000100', '0000101', '0000111', '00000100', //
  '00000111', '000011000', '0000010111', '0000011000', '0000001000', //
  '00001100111', '00001101000', '00001101100', '00000110111', //
  '00000101000', '00000010111', '00000011000', '000011001010', //
  '000011001011', '000011001100', '000011001101', '000001101000', //
  '000001101001', '000001101010', '000001101011', '000011010010', //
  '000011010011', '000011010100', '000011010101', '000011010110', //
  '000011010111', '000001101100', '000001101101', '000011011010', //
  '000011011011', '000001010100', '000001010101', '000001010110', //
  '000001010111', '000001100100', '000001100101', '000001010010', //
  '000001010011', '000000100100', '000000110111', '000000111000', //
  '000000100111', '000000101000', '000001011000', '000001011001', //
  '000000101011', '000000101100', '000001011010', '000001100110', //
  '000001100111',
];

const _blackMakeup = <String>[
  '0000001111', '000011001000', '000011001001', '000001011011', //
  '000000110011', '000000110100', '000000110101', '0000001101100', //
  '0000001101101', '0000001001010', '0000001001011', '0000001001100', //
  '0000001001101', '0000001110010', '0000001110011', '0000001110100', //
  '0000001110101', '0000001110110', '0000001110111', '0000001010010', //
  '0000001010011', '0000001010100', '0000001010101', '0000001011010', //
  '0000001011011', '0000001100100', '0000001100101',
];

const _extendedMakeup = <String>[
  // 1792, 1856, ... 2560 (both colors).
  '00000001000', '00000001100', '00000001101', '000000010010', //
  '000000010011', '000000010100', '000000010101', '000000010110', //
  '000000010111', '000000011100', '000000011101', '000000011110', //
  '000000011111',
];

/// Code table: key = (length << 16) | code, value = run length.
Map<int, int> _table(List<String> term, List<String> makeup) {
  final t = <int, int>{};
  void add(String bits, int run) =>
      t[(bits.length << 16) | int.parse(bits, radix: 2)] = run;
  for (var i = 0; i < term.length; i++) {
    add(term[i], i);
  }
  for (var i = 0; i < makeup.length; i++) {
    add(makeup[i], 64 * (i + 1));
  }
  for (var i = 0; i < _extendedMakeup.length; i++) {
    add(_extendedMakeup[i], 1792 + 64 * i);
  }
  return t;
}

final _white = _table(_whiteCodes, _whiteMakeup);
final _black = _table(_blackCodes, _blackMakeup);

@internal
final class PdfCcittReader {
  PdfCcittReader(this.data);

  final Uint8List data;
  int pos = 0;

  bool get atEnd => (pos >> 3) >= data.length;

  int bit() {
    final byte = pos >> 3;
    if (byte >= data.length) {
      pos++;
      return 0;
    }
    final b = (data[byte] >> (7 - (pos & 7))) & 1;
    pos++;
    return b;
  }

  int peek(int n) {
    final save = pos;
    var v = 0;
    for (var i = 0; i < n; i++) {
      v = (v << 1) | bit();
    }
    pos = save;
    return v;
  }

  void align() => pos = (pos + 7) & ~7;
}

@internal
final class PdfCcittError implements Exception {
  const PdfCcittError();
}

/// Decodes CCITT fax data into packed 1-bit rows (MSB first, rows padded
/// to whole bytes). Bit 0 is black unless [blackIs1].
@internal
Uint8List ccittDecode(
  Uint8List data, {
  int k = 0,
  int columns = 1728,
  int rows = 0,
  bool encodedByteAlign = false,
  bool blackIs1 = false,
  bool endOfBlock = true,
}) {
  final r = PdfCcittReader(data);
  final rowBytes = (columns + 7) >> 3;
  final out = BytesBuilder(copy: false);
  var ref = <int>[columns, columns];
  var row = 0;

  int run(Map<int, int> table) {
    var total = 0;
    while (true) {
      var code = 0;
      var found = -1;
      for (var len = 1; len <= 13; len++) {
        code = (code << 1) | r.bit();
        final v = table[(len << 16) | code];
        if (v != null) {
          found = v;
          break;
        }
      }
      if (found < 0) throw const PdfCcittError();
      total += found;
      if (found < 64) return total;
    }
  }

  bool skipEol() {
    // EOL: 11 zeros then a 1 (fill bits may precede it).
    if (r.peek(12) == 1) {
      r.pos += 12;
      return true;
    }
    final save = r.pos;
    var zeros = 0;
    while (!r.atEnd && r.peek(1) == 0 && zeros < 64) {
      r.pos++;
      zeros++;
    }
    if (zeros >= 11 && r.peek(1) == 1) {
      r.pos++;
      return true;
    }
    r.pos = save;
    return false;
  }

  while (!r.atEnd && (rows <= 0 || row < rows)) {
    if (encodedByteAlign) r.align();
    var eol = false;
    if (k >= 0) eol = skipEol();
    if (k < 0 && r.peek(24) == 0x001001) break; // EOFB
    if (eol && k >= 0 && r.peek(12) == 1) break; // RTC
    var twoD = k < 0;
    if (k > 0) twoD = r.bit() == 0;
    if (r.atEnd) break;
    final changes = <int>[];
    try {
      if (twoD) {
        var a0 = -1;
        var color = 0; // 0 white, 1 black
        while (a0 < columns) {
          // b1: first change on ref > a0 with color opposite to a0's
          // (even index = white->black).
          var i = 0;
          while (i < ref.length &&
              (ref[i] <= a0 || (i & 1) != color) &&
              ref[i] < columns) {
            i++;
          }
          if (i >= ref.length) i = ref.length - 1;
          final b1 = ref[i];
          final b2 = i + 1 < ref.length ? ref[i + 1] : columns;
          // Mode code.
          if (r.peek(1) == 1) {
            r.pos += 1;
            changes.add(b1);
            a0 = b1;
            color ^= 1;
          } else if (r.peek(3) == 1) {
            r.pos += 3;
            final start = a0 < 0 ? 0 : a0;
            final r1 = run(color == 0 ? _white : _black);
            final r2 = run(color == 0 ? _black : _white);
            final a1 = start + r1;
            final a2 = a1 + r2;
            changes
              ..add(a1)
              ..add(a2);
            a0 = a2;
          } else if (r.peek(4) == 1) {
            r.pos += 4;
            a0 = b2;
          } else if (r.peek(3) == 3) {
            r.pos += 3;
            changes.add(b1 + 1);
            a0 = b1 + 1;
            color ^= 1;
          } else if (r.peek(3) == 2) {
            r.pos += 3;
            changes.add(b1 - 1);
            a0 = b1 - 1;
            color ^= 1;
          } else if (r.peek(6) == 3) {
            r.pos += 6;
            changes.add(b1 + 2);
            a0 = b1 + 2;
            color ^= 1;
          } else if (r.peek(6) == 2) {
            r.pos += 6;
            changes.add(b1 - 2);
            a0 = b1 - 2;
            color ^= 1;
          } else if (r.peek(7) == 3) {
            r.pos += 7;
            changes.add(b1 + 3);
            a0 = b1 + 3;
            color ^= 1;
          } else if (r.peek(7) == 2) {
            r.pos += 7;
            changes.add(b1 - 3);
            a0 = b1 - 3;
            color ^= 1;
          } else {
            throw const PdfCcittError();
          }
        }
      } else {
        var a0 = 0;
        var color = 0;
        while (a0 < columns) {
          a0 += run(color == 0 ? _white : _black);
          changes.add(a0);
          color ^= 1;
        }
      }
    } on PdfCcittError {
      if (changes.isEmpty) break;
    }
    // Normalize: clamp, keep increasing.
    final line = <int>[];
    for (final c in changes) {
      final v = c.clamp(0, columns);
      if (line.isNotEmpty && v < line.last) continue;
      line.add(v);
    }
    // Render the row.
    final bytes = Uint8List(rowBytes);
    if (!blackIs1) bytes.fillRange(0, rowBytes, 0xff);
    var x = 0;
    for (var i = 0; i < line.length; i++) {
      final end = line[i];
      if (i.isOdd) {
        for (var p = x; p < end; p++) {
          if (blackIs1) {
            bytes[p >> 3] |= 0x80 >> (p & 7);
          } else {
            bytes[p >> 3] &= ~(0x80 >> (p & 7));
          }
        }
      }
      x = end;
    }
    if (line.length.isOdd && x < columns) {
      for (var p = x; p < columns; p++) {
        if (blackIs1) {
          bytes[p >> 3] |= 0x80 >> (p & 7);
        } else {
          bytes[p >> 3] &= ~(0x80 >> (p & 7));
        }
      }
    }
    out.add(bytes);
    row++;
    ref = [...line, columns, columns];
    if (!endOfBlock && rows > 0 && row >= rows) break;
  }
  return out.takeBytes();
}
