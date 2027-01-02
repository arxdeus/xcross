// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/tool/mach_o_slices.dart';

const _archiveMagic = '!<arch>\n';
const _memberHeaderSize = 60;
const _lcVersionMinIphoneOs = 0x25;
const _platformIosSimulator = 7;

/// Where a framework slice runs, with its `.xcframework` metadata.
@internal
enum PodFrameworkVariant {
  device('ios-arm64', null),
  simulator('ios-arm64-simulator', 'simulator');

  const PodFrameworkVariant(this.libraryIdentifier, this.platformVariant);

  final String libraryIdentifier;
  final String? platformVariant;
}

/// The arm64 iOS image of a vendored `.framework` binary and the metadata an
/// `.xcframework` needs to describe it.
@internal
final class PodFrameworkSlice {
  const PodFrameworkSlice({required this.bytes, required this.variant});

  /// Reads a thin or universal Mach-O image or static archive.
  ///
  /// Throws [FormatException] when it has no arm64 iOS code.
  factory PodFrameworkSlice.read(Uint8List binary) {
    final range = arm64SliceRange(binary);
    final bytes = range == null
        ? binary
        : Uint8List.sublistView(binary, range.$1, range.$2);
    final image = _firstImage(bytes);
    if (image == null || image.cpuType != MachOConstants.cpuTypeArm64) {
      throw const FormatException('no arm64 slice');
    }
    final platform = _platform(image);
    final variant = switch (platform) {
      MachOConstants.platformIos => PodFrameworkVariant.device,
      _platformIosSimulator => PodFrameworkVariant.simulator,
      _ => throw FormatException(
        'arm64 slice targets Mach-O platform $platform, not iOS',
      ),
    };
    return PodFrameworkSlice(bytes: bytes, variant: variant);
  }

  final Uint8List bytes;
  final PodFrameworkVariant variant;

  String get libraryIdentifier => variant.libraryIdentifier;

  /// The `Info.plist` of an `.xcframework` whose only library is this slice.
  String xcframeworkInfoPlist(String name) {
    final platformVariant = switch (variant.platformVariant) {
      final value? =>
        '\n      <key>SupportedPlatformVariant</key>'
            '\n      <string>$value</string>',
      null => '',
    };
    return '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>AvailableLibraries</key>
  <array>
    <dict>
      <key>BinaryPath</key>
      <string>$name.framework/$name</string>
      <key>LibraryIdentifier</key>
      <string>$libraryIdentifier</string>
      <key>LibraryPath</key>
      <string>$name.framework</string>
      <key>SupportedArchitectures</key>
      <array>
        <string>arm64</string>
      </array>
      <key>SupportedPlatform</key>
      <string>ios</string>$platformVariant
    </dict>
  </array>
  <key>CFBundlePackageType</key>
  <string>XFWK</string>
  <key>XCFrameworkFormatVersion</key>
  <string>1.0</string>
</dict>
</plist>
''';
  }

  /// Objects without a build version predate arm64 simulators, so they were
  /// built for a device.
  static int _platform(MachOFile image) {
    for (final command in image.commands) {
      final isBuildVersion = command.type == MachOConstants.lcBuildVersion;
      if (isBuildVersion && command.size >= 12) {
        return image.data.getUint32(command.offset + 8, Endian.little);
      }
      if (command.type == _lcVersionMinIphoneOs) break;
    }
    return MachOConstants.platformIos;
  }

  /// The image itself, or the first Mach-O member of a static archive.
  static MachOFile? _firstImage(Uint8List bytes) {
    if (_isMachO(bytes)) return _parse(bytes);
    if (!_isArchive(bytes)) return null;
    var offset = _archiveMagic.length;
    while (offset + _memberHeaderSize <= bytes.length) {
      final header = latin1.decode(
        Uint8List.sublistView(bytes, offset, offset + _memberHeaderSize),
      );
      final start = offset + _memberHeaderSize;
      final size = int.tryParse(header.substring(48, 58).trim());
      final isValidSize =
          size != null && size >= 0 && size <= bytes.length - start;
      if (!isValidSize) throw const FormatException('invalid static archive');
      // BSD archives store long member names in front of the contents.
      final name = header.substring(0, 16).trim();
      final nameLength = name.startsWith('#1/')
          ? int.tryParse(name.substring(3)) ?? -1
          : 0;
      final isValidName = nameLength >= 0 && nameLength <= size;
      if (!isValidName) throw const FormatException('invalid static archive');
      final member = Uint8List.sublistView(
        bytes,
        start + nameLength,
        start + size,
      );
      if (_isMachO(member)) return _parse(member);
      // Members are aligned to two bytes.
      offset = start + size + size % 2;
    }
    return null;
  }

  static MachOFile _parse(Uint8List bytes) => MachOFile.parse(
    bytes,
    invalid: (message) => throw FormatException('invalid Mach-O: $message'),
  );

  static bool _isMachO(Uint8List bytes) =>
      bytes.length >= MachOConstants.headerSize64 &&
      ByteData.sublistView(bytes).getUint32(0, Endian.little) ==
          MachOConstants.magic64;

  static bool _isArchive(Uint8List bytes) =>
      bytes.length >= _archiveMagic.length &&
      latin1.decode(Uint8List.sublistView(bytes, 0, _archiveMagic.length)) ==
          _archiveMagic;
}
