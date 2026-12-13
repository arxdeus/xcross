import 'dart:typed_data';

import 'package:apple_developer_kit/src/shared/signing/macho_format.dart';
import 'package:meta/meta.dart';

@internal
abstract final class SingleArm64Image {
  static const _alignment = 14;
  static const _offset = 1 << _alignment;

  static Uint8List read(Uint8List bytes, String path) {
    final data = ByteData.sublistView(bytes);
    if (bytes.length < 4 || data.getUint32(0) != fatMagic) return bytes;
    if (bytes.length < _offset + MachHeader64.size ||
        data.getUint32(4) != 1 ||
        data.getUint32(8) != cpuTypeArm64 ||
        data.getUint32(12) != 0 ||
        data.getUint32(16) != _offset ||
        data.getUint32(20) != bytes.length - _offset ||
        data.getUint32(24) != _alignment ||
        Uint8List.sublistView(bytes, 28, _offset).any((b) => b != 0)) {
      machoFail(path, 'fat_arch', 'expected a single page-aligned arm64 slice in FAT image');
    }
    final image = Uint8List.sublistView(bytes, _offset);
    _requireDylib(image, path);
    return image;
  }

  static void _requireDylib(Uint8List image, String path) {
    if (image.length < MachHeader64.size ||
        image.length > uint32Max ||
        readU32le(image, MachHeader64.magic) != mhMagic64 ||
        readU32le(image, MachHeader64.cpuType) != cpuTypeArm64 ||
        readU32le(image, 8) != 0 ||
        readU32le(image, MachHeader64.fileType) != 6) {
      machoFail(path, 'fat_arch', 'not an arm64 dynamic library');
    }
  }

  static Uint8List wrap(Uint8List image, String path) {
    _requireDylib(image, path);
    final result = Uint8List(_offset + image.length);
    ByteData.sublistView(result)
      ..setUint32(0, fatMagic)
      ..setUint32(4, 1)
      ..setUint32(8, cpuTypeArm64)
      ..setUint32(16, _offset)
      ..setUint32(20, image.length)
      ..setUint32(24, _alignment);
    result.setRange(_offset, result.length, image);
    return result;
  }
}
