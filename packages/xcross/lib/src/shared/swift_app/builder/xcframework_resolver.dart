// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Product shape inside a resolved `.xcframework` slice.
@internal
enum XcframeworkSliceKind { framework, staticLibrary, dynamicLibrary }

/// Selected slice of an `.xcframework` matching the active [SwiftAppTarget].
@internal
final class XcframeworkSlice {
  const XcframeworkSlice({
    required this.libraryIdentifier,
    required this.libraryPath,
    required this.binaryPath,
    required this.kind,
    required this.isDynamicBinary,
    this.headersPath,
  });

  final String libraryIdentifier;
  final String libraryPath;
  final String binaryPath;
  final XcframeworkSliceKind kind;
  final bool isDynamicBinary;
  final String? headersPath;
}

/// Parses `.xcframework/Info.plist` and resolves the slice matching a target.
@internal
final class XcframeworkResolver {
  const XcframeworkResolver({required this.fileSystem, required this.paths});

  static const _machoMagic64 = 0xFEEDFACF;
  static const _fatMagic = 0xCAFEBABE;
  static const _fatMagic64 = 0xCAFEBABF;
  static const _machoHeaderSize64 = 32;
  static const _mhDylibFileType = 6;

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Resolves the matching slice inside [xcframeworkPath] for [target], or
  /// throws an [XcrossError] when the bundle is unreadable or lacks a matching
  /// arm64 iOS/simulator slice.
  XcframeworkSlice resolve<T extends PlatformHostInterface>(
    String xcframeworkPath, {
    required SwiftAppTarget<T> target,
  }) {
    final plistFile = fileSystem.file(
      paths.join(xcframeworkPath, 'Info.plist'),
    );
    if (!plistFile.existsSync()) {
      throw XcrossError(
        'Missing Info.plist inside XCFramework: $xcframeworkPath',
      );
    }

    final bytes = plistFile.readAsBytesSync();
    final decoded = SwiftBuildHelpers.parsePlistBytes(bytes);
    if (decoded is! Map) {
      throw XcrossError(
        'Invalid Info.plist dictionary inside XCFramework: $xcframeworkPath',
      );
    }

    final libraries = decoded['AvailableLibraries'];
    if (libraries is! List) {
      throw XcrossError(
        'XCFramework Info.plist lacks AvailableLibraries: $xcframeworkPath',
      );
    }

    for (final entry in libraries) {
      if (entry is! Map) continue;
      final supportedPlatform = entry['SupportedPlatform'] as String?;
      final platformVariant = entry['SupportedPlatformVariant'] as String?;
      final rawArchs = entry['SupportedArchitectures'];
      final architectures = rawArchs is List
          ? [
              for (final a in rawArchs)
                if (a is String) a,
            ]
          : const <String>[];

      if (!target.matchesXcframeworkSlice(
        supportedPlatform: supportedPlatform,
        platformVariant: platformVariant,
        architectures: architectures,
      )) {
        continue;
      }

      final identifier = entry['LibraryIdentifier'] as String?;
      final relativeLibrary = entry['LibraryPath'] as String?;
      if (identifier == null || relativeLibrary == null) continue;

      final sliceRoot = paths.join(xcframeworkPath, identifier);
      final resolvedLibraryPath = _joinMixed(sliceRoot, relativeLibrary);
      final rawBinaryPath = entry['BinaryPath'] as String?;
      final resolvedBinaryPath =
          rawBinaryPath != null && rawBinaryPath.isNotEmpty
          ? _joinMixed(sliceRoot, rawBinaryPath)
          : _defaultBinaryPath(resolvedLibraryPath);
      final rawHeadersPath = entry['HeadersPath'] as String?;
      final resolvedHeadersPath =
          rawHeadersPath != null && rawHeadersPath.isNotEmpty
          ? _joinMixed(sliceRoot, rawHeadersPath)
          : null;

      final ext = paths.extension(resolvedLibraryPath).toLowerCase();
      final XcframeworkSliceKind kind;
      if (ext == '.framework') {
        kind = XcframeworkSliceKind.framework;
      } else if (ext == '.dylib') {
        kind = XcframeworkSliceKind.dynamicLibrary;
      } else {
        kind = XcframeworkSliceKind.staticLibrary;
      }

      final isDynamic = _probeIsDynamicBinary(resolvedBinaryPath, kind: kind);

      return XcframeworkSlice(
        libraryIdentifier: identifier,
        libraryPath: resolvedLibraryPath,
        binaryPath: resolvedBinaryPath,
        kind: kind,
        isDynamicBinary: isDynamic,
        headersPath: resolvedHeadersPath,
      );
    }

    throw XcrossError(
      'XCFramework $xcframeworkPath has no arm64 slice matching '
      '${target.xcframeworkLibraryPlatform} (${target.sdkConditionKey}).',
    );
  }

  /// Inspects binary magic/Mach-O header to distinguish dynamic libraries
  /// (`MH_DYLIB`) from static `ar` archives (including static `.framework`s).
  bool isDynamicFrameworkBinary(String frameworkPath) {
    final name = paths.basenameWithoutExtension(frameworkPath);
    final binary = paths.join(frameworkPath, name);
    return _probeIsDynamicBinary(binary, kind: XcframeworkSliceKind.framework);
  }

  bool _probeIsDynamicBinary(
    String binaryPath, {
    required XcframeworkSliceKind kind,
  }) {
    if (kind == XcframeworkSliceKind.staticLibrary) return false;
    final file = fileSystem.file(binaryPath);
    if (!file.existsSync()) {
      return kind == XcframeworkSliceKind.dynamicLibrary;
    }
    final bytes = file.readAsBytesSync();
    return isDynamicMachOBytes(bytes);
  }

  /// Returns true when [bytes] begins with a thin or universal/fat 64-bit
  /// Mach-O `MH_DYLIB` slice (`0xFEEDFACF`, `filetype == 6`), false for
  /// `!<arch>\n` or non-dylib.
  static bool isDynamicMachOBytes(Uint8List bytes) {
    if (bytes.length < _machoHeaderSize64) return false;
    final data = ByteData.sublistView(bytes);
    if (_isThinDynamicMachO(data, 0, bytes.length)) return true;

    final fatMagic = data.getUint32(0);
    if (fatMagic != _fatMagic && fatMagic != _fatMagic64) return false;
    final stride = fatMagic == _fatMagic64 ? 32 : 20;
    final count = data.getUint32(4);
    for (var index = 0; index < count; index++) {
      final entry = 8 + index * stride;
      if (entry + stride > bytes.length) return false;
      final offset = fatMagic == _fatMagic64
          ? data.getUint64(entry + 8)
          : data.getUint32(entry + 8);
      if (_isThinDynamicMachO(data, offset, bytes.length)) {
        return true;
      }
    }
    return false;
  }

  static bool _isThinDynamicMachO(ByteData data, int offset, int totalLength) {
    if (offset < 0 || offset + _machoHeaderSize64 > totalLength) return false;
    return data.getUint32(offset, Endian.little) == _machoMagic64 &&
        data.getUint32(offset + 12, Endian.little) == _mhDylibFileType;
  }

  String _defaultBinaryPath(String libraryPath) {
    if (paths.extension(libraryPath).toLowerCase() == '.framework') {
      return paths.join(
        libraryPath,
        paths.basenameWithoutExtension(libraryPath),
      );
    }
    return libraryPath;
  }

  String _joinMixed(String base, String relative) =>
      paths.joinAll([base, ...SwiftBuildHelpers.splitMixedPath(relative)]);
}
