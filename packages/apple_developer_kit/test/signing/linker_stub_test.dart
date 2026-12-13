import 'dart:convert';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/adhoc_signer.dart';
import 'package:apple_developer_kit/src/shared/signing/internal/single_arm64_image.dart';
import 'package:apple_developer_kit/src/shared/signing/macho_format.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

const _path = 'Example';
const _page = 16384;

Uint8List _stub() {
  final bytes = Uint8List(_page + 8);
  final data = ByteData.sublistView(bytes);
  void put(int offset, int value) =>
      data.setUint32(offset, value, Endian.little);
  put(0, mhMagic64);
  put(4, cpuTypeArm64);
  put(12, 6);
  put(16, 4);
  put(20, 152 + 72 + 40 + 24);
  put(32, lcSegment64);
  put(36, 152);
  bytes.setAll(40, ascii.encode('__TEXT'));
  put(64, _page);
  put(80, _page);
  put(88, 5);
  put(92, 5);
  put(96, 1);
  bytes.setAll(104, ascii.encode('__text'));
  bytes.setAll(120, ascii.encode('__TEXT'));
  put(136, _page);
  put(152, _page);
  put(184, lcSegment64);
  put(188, 72);
  bytes.setAll(192, ascii.encode('__LINKEDIT'));
  put(208, _page);
  put(216, _page);
  put(224, _page);
  put(232, 8);
  put(240, 1);
  put(244, 1);
  put(256, 0xd);
  put(260, 40);
  put(264, 24);
  bytes.setAll(280, ascii.encode('@rpath/Example'));
  put(296, 2);
  put(300, 24);
  put(304, _page);
  put(312, _page);
  put(316, 8);
  bytes[_page] = 32;
  return bytes;
}

Uint8List _seal(Uint8List bytes) =>
    AdHocSigner.signLinkerStub(bytes, path: _path, identifier: 'caller.id');

void main() {
  test(
    'single arm64 slice contains only a linker CodeDirectory hashing finalized pages',
    () {
      final input = _stub();
      final fat = _seal(input);
      expect(input, _stub());
      expect(ByteData.sublistView(fat).getUint32(0), fatMagic);
      final thin = SingleArm64Image.read(fat, _path);
      final layout = MachOLayout.parse(thin, _path);
      final limit = layout.signatureDataOffset;
      expect(limit, _page + 16);
      expect(limit + layout.signatureDataSize, thin.length);
      final blob = ByteData.sublistView(thin, limit);
      expect(blob.getUint32(0), 0xfade0cc0);
      expect(blob.getUint32(8), 1);
      expect(blob.getUint32(12), 0);
      final start = limit + blob.getUint32(16);
      final cd = ByteData.sublistView(thin, start);
      expect(cd.getUint32(0), 0xfade0c02);
      expect(start + cd.getUint32(4), limit + blob.getUint32(4));
      expect(cd.getUint32(12), 0x20002);
      expect(cd.getUint32(24), 0);
      expect(cd.getUint32(28), 5);
      expect(cd.getUint32(32), limit);
      expect(cd.getUint8(36), 32);
      expect(cd.getUint8(37), 2);
      expect(cd.getUint8(39), 12);
      expect(cd.getUint32(48), 0);
      final hashes = start + cd.getUint32(16);
      expect(
        utf8.decode(thin.sublist(start + cd.getUint32(20), hashes)),
        'caller.id\x00',
      );
      for (var i = 0; i < 5; i++) {
        final page = thin.sublist(i * 4096, i == 4 ? limit : (i + 1) * 4096);
        expect(
          thin.sublist(hashes + i * 32, hashes + (i + 1) * 32),
          sha256.convert(page).bytes,
        );
      }
    },
  );

  test('aligns the linker seal to 8 bytes without padding the directory', () {
    for (final (identifier, size) in [
      ('Kit', 272),
      ('Sample', 280),
      ('LongIdentifierName', 288),
    ]) {
      final signed = AdHocSigner.signLinkerStub(
        _stub(),
        path: _path,
        identifier: identifier,
      );
      final thin = SingleArm64Image.read(signed, _path);
      final layout = MachOLayout.parse(thin, _path);
      expect(layout.signatureDataSize, size);
      final blob = ByteData.sublistView(thin, layout.signatureDataOffset);
      expect(blob.getUint32(4), 269 + identifier.length);
      expect(
        thin.skip(layout.signatureDataOffset + blob.getUint32(4)),
        everyElement(0),
      );
    }
  });

  test('rejects signed, executable and nonempty images', () {
    final signed = _seal(_stub());
    for (final image in [
      signed,
      SingleArm64Image.read(signed, _path),
      _stub()..[12] = 2,
      _stub()..[1024] = 1,
      _stub()..[308] = 1,
    ]) {
      expect(() => _seal(image), throwsA(isA<AppleError>()));
    }
  });

  test('ordinary ad hoc signing replaces linker signature', () {
    final thin = SingleArm64Image.read(_seal(_stub()), _path);
    final signed = AdHocSigner.sign(
      thin,
      path: _path,
      identifier: 'replacement',
      entitlements: const {},
    );
    final layout = MachOLayout.parse(signed, _path);
    final blob = ByteData.sublistView(signed, layout.signatureDataOffset);
    expect(blob.getUint32(8), greaterThan(1));
    expect(blob.getUint32(blob.getUint32(16) + 12), 2);
  });
}
