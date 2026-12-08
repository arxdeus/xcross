// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Mutation fuzzing of the untrusted-input decoders: every committed fixture
// is truncated and bit-flipped with a fixed seed. Each decode must either
// succeed or throw a FormatException, within a time budget. Decodes run in
// a killable isolate so a hang fails the case instead of the whole run.
//
// XCROSS_FUZZ_ITERATIONS overrides the per-format iteration count.

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_decoder.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_glyph_font.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_image.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_image.dart';

const _fixtures = 'test/apple/asset_catalog/car/fixtures';
const _budget = Duration(seconds: 10);

final _iterations =
    int.tryParse(Platform.environment['XCROSS_FUZZ_ITERATIONS'] ?? '') ?? 200;

/// Decodes [bytes] as [format]; returns normally or throws.
void _decode(String format, Uint8List bytes) {
  switch (format) {
    case 'pdf':
      PdfImage.parse(bytes, 'f.pdf', onWarning: (_) {}).rasterize(1);
    case 'svg':
      SvgImage.parse(bytes, 'f.svg', onWarning: (_) {}).rasterize(1);
    case 'heif':
      BitmapSource.decode(bytes, 'f.heic');
    case 'obu':
      try {
        Av1Decoder.decode(Uint8List(0), bytes);
      } on FormatException catch (e) {
        throw FormatException('f.obu: ${e.message}');
      }
    case 'font':
      try {
        final f = GlyphFont.parse(bytes);
        // Glyph programs are decoded lazily; PdfFont turns their errors
        // into blank glyphs, so only the parse boundary is checked here,
        // plus that glyph decoding terminates.
        for (var g = 0; g < f.glyphCount && g < 512; g++) {
          try {
            f
              ..glyphPath(g)
              ..advanceWidth(g);
          } on Object {
            // Blank glyph.
          }
        }
      } on FormatException catch (e) {
        throw FormatException('f.ttf: ${e.message}');
      }
  }
}

/// 'ok', 'format', or a description of a disallowed outcome.
String _classify(String format, Uint8List bytes) {
  try {
    _decode(format, bytes);
    return 'ok';
  } on FormatException {
    return 'format';
  } on Object catch (e) {
    return '${e.runtimeType}: ${'$e'.split('\n').first}';
  }
}

Future<String> _run(String format, Uint8List bytes) async {
  final port = ReceivePort();
  final isolate = await Isolate.spawn(
    (List<Object> a) {
      final send = a[0] as SendPort;
      send.send(_classify(a[1] as String, a[2] as Uint8List));
    },
    [port.sendPort, format, bytes],
    onError: port.sendPort,
    onExit: port.sendPort,
  );
  try {
    final r = await port.first.timeout(_budget);
    return r is String ? r : 'crashed: $r';
  } on TimeoutException {
    return 'timeout (> ${_budget.inSeconds} s)';
  } finally {
    isolate.kill(priority: Isolate.immediate);
    port.close();
  }
}

Uint8List _mutate(Uint8List src, Random rnd) {
  final b = Uint8List.fromList(src);
  switch (rnd.nextInt(4)) {
    case 0: // truncate
      return Uint8List.sublistView(b, 0, rnd.nextInt(b.length));
    case 1: // flip bits
      for (var i = 0, n = 1 + rnd.nextInt(8); i < n; i++) {
        b[rnd.nextInt(b.length)] ^= 1 << rnd.nextInt(8);
      }
    case 2: // overwrite a run with an extreme byte
      final start = rnd.nextInt(b.length);
      final v = rnd.nextBool() ? 0xff : 0;
      for (var i = start; i < b.length && i < start + 1 + rnd.nextInt(8); i++) {
        b[i] = v;
      }
    default: // replace an ASCII digit run with a huge number
      final start = rnd.nextInt(b.length);
      for (var i = start; i < b.length; i++) {
        if (b[i] >= 0x30 && b[i] <= 0x39) {
          b[i] = 0x39;
          if (i + 1 < b.length && b[i + 1] >= 0x30 && b[i + 1] <= 0x39) {
            continue;
          }
          final out = BytesBuilder()
            ..add(b.sublist(0, i + 1))
            ..add('99999999'.codeUnits)
            ..add(b.sublist(i + 1));
          return out.takeBytes();
        }
      }
  }
  return b;
}

List<String> _files(String dir, List<String> exts) => [
  for (final f in Directory('$_fixtures/$dir').listSync())
    if (f is File && exts.any(f.path.endsWith)) f.path,
]..sort();

void main() {
  final formats = <String, List<String>>{
    'pdf': _files('pdf', ['.pdf']),
    'svg': _files('svg', ['.svg']),
    'heif': [
      ..._files('heif', ['.heic', '.avif']),
      ..._files('av1', ['.avif']),
    ],
    'obu': _files('av1', ['.obu']),
    'font': _files('fonts', ['.ttf', '.otf']),
  };
  for (final MapEntry(key: format, value: files) in formats.entries) {
    test('$format: mutated inputs decode or throw FormatException', () async {
      final rnd = Random(
        0x5eed + format.codeUnits.fold(0, (a, c) => a * 31 + c),
      );
      final sources = [for (final f in files) File(f).readAsBytesSync()];
      final failures = <String>[];
      final counts = <String, int>{};
      for (var i = 0; i < _iterations; i++) {
        final index = i % sources.length;
        final input = _mutate(sources[index], rnd);
        final r = await _run(format, input);
        final kind = r == 'ok' || r == 'format' ? r : 'bad';
        counts[kind] = (counts[kind] ?? 0) + 1;
        if (kind == 'bad') {
          failures.add('#$i ${files[index].split('/').last}: $r');
          if (Platform.environment['XCROSS_FUZZ_DUMP'] case final dir?) {
            File('$dir/$format-$i.bin').writeAsBytesSync(input);
          }
        }
      }
      // ignore: avoid_print
      print('$format: $counts');
      expect(failures, isEmpty, reason: failures.take(20).join('\n'));
    }, timeout: const Timeout(Duration(minutes: 30)));
  }
}
