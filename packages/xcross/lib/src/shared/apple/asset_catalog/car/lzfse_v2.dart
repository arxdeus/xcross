import 'dart:typed_data';

import 'package:meta/meta.dart';

@internal
final class LzfseBits {
  final bytes = BytesBuilder();
  int _pending = 0;
  int _count = 0;

  void push(int value, int width) {
    _pending |= (value & ((1 << width) - 1)) << _count;
    _count += width;
    while (_count >= 8) {
      bytes.addByte(_pending & 255);
      _pending >>= 8;
      _count -= 8;
    }
  }

  int finish() {
    if (_count == 0) return 7;
    bytes.addByte(_pending);
    return _count - 1;
  }
}

@internal
final class LzfseFseTable {
  LzfseFseTable(this.states, int symbols, List<int> input, LzfseBits header)
    : freq = List.filled(symbols, 0),
      offset = List.filled(symbols, 0) {
    for (final symbol in input) {
      freq[symbol]++;
    }
    var left = states;
    for (var i = 0; i < symbols; i++) {
      if (freq[i] == 0) continue;
      freq[i] = ((freq[i] * states + input.length ~/ 2) ~/ input.length).clamp(
        1,
        states,
      );
      left -= freq[i];
    }
    while (left != 0) {
      var largest = 0;
      for (var i = 1; i < symbols; i++) {
        if (freq[i] > freq[largest]) largest = i;
      }
      final change = left > 0 ? left : -1;
      freq[largest] += change;
      left -= change;
    }
    var start = 0;
    for (var i = 0; i < symbols; i++) {
      offset[i] = start;
      final f = freq[i];
      start += f;
      if (f < 2) {
        header.push(f << 1, 2);
      } else if (f < 4) {
        header.push(1 + ((f - 2) << 2), 3);
      } else if (f < 8) {
        header.push(3 + ((f - 4) << 3), 5);
      } else if (f < 24) {
        header.push(7 + ((f - 8) << 4), 8);
      } else {
        header.push(15 + ((f - 24) << 4), 14);
      }
    }
  }
  final int states;
  final List<int> freq;
  final List<int> offset;

  int encode(LzfseBits out, int symbol, int state) {
    final f = freq[symbol];
    final value = states + state;
    var width = states.bitLength - f.bitLength;
    if ((value >> width) < f) width--;
    out.push(value, width);
    return offset[symbol] + (value >> width) - f;
  }
}

@internal
final class LzfseValues {
  LzfseValues(this.widths, this.states) : bases = [0] {
    for (final w in widths) {
      bases.add(bases.last + (1 << w));
    }
  }
  final List<int> widths;
  final List<int> bases;
  final int states;
  final symbols = <int>[];
  final extras = <int>[];
  late LzfseFseTable table;
  int state = 0;

  void add(int value) {
    var symbol = 0;
    while (value >= bases[symbol + 1]) {
      symbol++;
    }
    symbols.add(symbol);
    extras.add(value - bases[symbol]);
  }

  void prepare(LzfseBits header) {
    table = LzfseFseTable(states, widths.length, symbols, header);
  }

  void write(LzfseBits bits, int i) {
    final symbol = symbols[i];
    bits.push(extras[i], widths[symbol]);
    state = table.encode(bits, symbol, state);
  }
}

@internal
final class LzfseV2Encoder {
  LzfseV2Encoder(this.data);
  final Uint8List data;
  final out = BytesBuilder(copy: false);
  LzfseV2Block block = LzfseV2Block();

  void add(int start, int literalCount, int matchCount, int distance) {
    var at = start;
    var literals = literalCount;
    var match = matchCount;
    while (literals > 0 || match > 0) {
      final l = literals.clamp(0, 315);
      final m = literals > l ? 0 : match.clamp(0, 2359);
      if (block.literals.length + l > 40000 ||
          block.lengths.symbols.length >= 10000) {
        block.write(out);
        block = LzfseV2Block();
      }
      block.literals.addAll(Uint8List.sublistView(data, at, at + l));
      block.lengths.add(l);
      block.matches.add(m);
      final d = m == 0 ? 1 : distance;
      block.distances.add(d == block.previous ? 0 : d);
      block.previous = d;
      block.size += l + m;
      at += l;
      literals -= l;
      match -= m;
    }
  }

  Uint8List finish() {
    block.write(out);
    out.add(r'bvx$'.codeUnits);
    return out.takeBytes();
  }
}

@internal
final class LzfseV2Block {
  final lengths = LzfseValues([...List.filled(16, 0), 2, 3, 5, 8], 64);
  final matches = LzfseValues([...List.filled(16, 0), 3, 5, 8, 11], 64);
  final distances = LzfseValues(List.generate(64, (i) => i ~/ 4), 256);
  final literals = <int>[];
  int size = 0;
  int previous = 0;

  void write(BytesBuilder out) {
    while (literals.length % 4 != 0) {
      literals.add(0);
    }
    final header = LzfseBits();
    lengths.prepare(header);
    matches.prepare(header);
    distances.prepare(header);
    final table = LzfseFseTable(1024, 256, literals, header);
    header.finish();
    final literalBits = LzfseBits();
    final lanes = List.filled(4, 0);
    for (var i = literals.length - 1; i >= 0; i--) {
      lanes[i % 4] = table.encode(literalBits, literals[i], lanes[i % 4]);
    }
    final literalTail = literalBits.finish();
    final triples = LzfseBits();
    triples.bytes.add(Uint8List(8));
    final count = lengths.symbols.length;
    for (var i = count - 1; i >= 0; i--) {
      distances.write(triples, i);
      matches.write(triples, i);
      lengths.write(triples, i);
    }
    final tripleTail = triples.finish();
    final fields = ByteData(32)
      ..setUint32(0, 0x32787662, Endian.little)
      ..setUint32(4, size, Endian.little)
      ..setUint64(
        8,
        literals.length |
            literalBits.bytes.length << 20 |
            count << 40 |
            literalTail << 60,
        Endian.little,
      )
      ..setUint64(
        16,
        lanes[0] |
            lanes[1] << 10 |
            lanes[2] << 20 |
            lanes[3] << 30 |
            triples.bytes.length << 40 |
            tripleTail << 60,
        Endian.little,
      )
      ..setUint64(
        24,
        (32 + header.bytes.length) |
            lengths.state << 32 |
            matches.state << 42 |
            distances.state << 52,
        Endian.little,
      );
    out
      ..add(fields.buffer.asUint8List())
      ..add(header.bytes.takeBytes())
      ..add(literalBits.bytes.takeBytes())
      ..add(triples.bytes.takeBytes());
  }
}
