// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/file_system_inspection.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/flutter/build/macho_linkedit_aligner.dart';

/// Pure utility helpers shared by the Swift/Xcode build pipeline.
@internal
abstract final class SwiftBuildHelpers {
  static const _inheritedTokens = <String>{r'$(inherited)', r'${inherited}'};

  static const _skippedSearchBundleExtensions = <String>{
    '.app',
    '.appex',
    '.bundle',
    '.framework',
    '.lproj',
    '.xcassets',
    '.xcframework',
    '.xcodeproj',
    '.xcworkspace',
  };

  /// Splits raw Xcode flag/list build settings into individual tokens, dropping
  /// empty tokens and unexpanded `$(inherited)` markers.
  static List<String> splitSettingList(Object? raw) {
    final tokens = <String>[];
    void addFromString(String input) {
      for (final token in tokenizeShellWords(input)) {
        if (token.isEmpty || _inheritedTokens.contains(token)) continue;
        tokens.add(token);
      }
    }

    if (raw is String) {
      addFromString(raw);
    } else if (raw is Iterable) {
      for (final item in raw) {
        if (item is String) {
          addFromString(item);
        }
      }
    }
    return tokens;
  }

  /// Splits path-list Xcode build settings (`HEADER_SEARCH_PATHS`, etc.) where
  /// entries may contain quoted spaces or unquoted tokens without treating
  /// Windows backslashes as escape sequences.
  static List<String> tokenizeShellWords(String raw) {
    final result = <String>[];
    final current = StringBuffer();
    var inToken = false;
    String? quote;

    for (var i = 0; i < raw.length; i++) {
      final char = raw[i];
      if (quote != null) {
        if (char == quote) {
          quote = null;
        } else {
          current.write(char);
        }
        inToken = true;
        continue;
      }

      if (char == '"' || char == "'") {
        quote = char;
        inToken = true;
        continue;
      }

      if (char == ' ' || char == '\t' || char == '\n' || char == '\r') {
        if (inToken) {
          result.add(current.toString());
          current.clear();
          inToken = false;
        }
        continue;
      }

      current.write(char);
      inToken = true;
    }

    if (inToken) {
      result.add(current.toString());
    }
    return result;
  }

  /// Resolves search-path entries against [baseDir] and expands trailing `/**`
  /// recursively via [fileSystem] in deterministic order.
  static List<String> expandSearchPaths(
    Iterable<String> entries, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required String baseDir,
  }) {
    final resolved = <String>[];
    final seen = <String>{};

    void addUnique(String path) {
      final normalized = paths.normalize(path);
      if (seen.add(normalized)) {
        resolved.add(normalized);
      }
    }

    for (final rawEntry in entries) {
      final trimmed = rawEntry.trim();
      if (trimmed.isEmpty || _inheritedTokens.contains(trimmed)) continue;

      final isRecursive =
          trimmed.endsWith('/**') ||
          trimmed.endsWith(r'\**') ||
          trimmed.endsWith('/**/');
      var clean = trimmed;
      if (clean.endsWith('/**/')) {
        clean = clean.substring(0, clean.length - 4);
      } else if (clean.endsWith('/**') || clean.endsWith(r'\**')) {
        clean = clean.substring(0, clean.length - 3);
      }
      if (clean.isEmpty) clean = '.';

      final candidate = paths.isAbsolute(clean)
          ? clean
          : paths.joinAll([baseDir, ...splitMixedPath(clean)]);

      if (!isRecursive) {
        addUnique(candidate);
        continue;
      }

      final rootDir = fileSystem.directory(paths.normalize(candidate));
      if (!rootDir.existsSync()) {
        addUnique(candidate);
        continue;
      }
      _collectSubdirectories(rootDir, paths: paths, onDirectory: addUnique);
    }

    return resolved;
  }

  static void _collectSubdirectories(
    Directory directory, {
    required p.Context paths,
    required void Function(String) onDirectory,
  }) {
    onDirectory(directory.path);
    final children = directory.listSync(followLinks: false).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in children) {
      if (entry is! Directory) continue;
      final name = paths.basename(entry.path);
      if (name.startsWith('.')) continue;
      final ext = paths.extension(name).toLowerCase();
      if (_skippedSearchBundleExtensions.contains(ext)) continue;
      _collectSubdirectories(entry, paths: paths, onDirectory: onDirectory);
    }
  }

  /// Splits a possibly forward- or back-slashed relative path into segments so
  /// [paths.joinAll] creates valid host paths on Windows, Linux, and macOS.
  static List<String> splitMixedPath(String rawPath) => rawPath
      .split(RegExp(r'[/\\]+'))
      .where((segment) => segment.isNotEmpty)
      .toList();

  /// Normalizes `SWIFT_VERSION` values (`5.0` -> `5`, `6.0` -> `6`) for `swiftc`.
  static String? normalizeSwiftVersion(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.endsWith('.0')) {
      final stem = trimmed.substring(0, trimmed.length - 2);
      if (int.tryParse(stem) != null) return stem;
    }
    return trimmed;
  }

  /// Sanitizes a target/product name into a valid Swift/C module identifier.
  static String sanitizeModuleName(String raw) {
    final buffer = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      final code = raw.codeUnitAt(i);
      final isAlpha = (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
      final isDigit = code >= 48 && code <= 57;
      if (isAlpha || code == 95 || (isDigit && buffer.isNotEmpty)) {
        buffer.writeCharCode(code);
      } else if (isDigit && buffer.isEmpty) {
        buffer
          ..write('_')
          ..writeCharCode(code);
      } else {
        buffer.write('_');
      }
    }
    return buffer.isEmpty ? 'AppTarget' : buffer.toString();
  }

  /// Recursively copies [sourceDir] into [destDir], materializing any symlinks
  /// into real files/directories so bundles work reliably on Windows hosts.
  static Future<void> copyDirectoryMaterialized(
    String sourceDir,
    String destDir, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required Log log,
    Set<String> visitedDirectories = const {},
  }) async {
    final resolvedDir = _resolveLinkTarget(
      sourceDir,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
    );
    if (resolvedDir == null) return;

    final canonical = paths.normalize(resolvedDir);
    if (visitedDirectories.contains(canonical)) {
      log.logWarn('Skipping cyclic symlink directory: $sourceDir');
      return;
    }

    final src = fileSystem.directory(canonical);
    if (!src.existsSync()) return;

    fileSystem.directory(destDir).createSync(recursive: true);
    final nextVisited = {...visitedDirectories, canonical};

    final entries = src.listSync(followLinks: false).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in entries) {
      final name = paths.basename(entry.path);
      final targetPath = paths.join(destDir, name);
      final entityType = fileSystem.typeSync(entry.path, followLinks: false);

      if (entityType == FileSystemEntityType.link) {
        final target = _resolveLinkTarget(
          entry.path,
          fileSystem: fileSystem,
          paths: paths,
          log: log,
        );
        if (target == null) continue;
        final targetType = fileSystem.typeSync(target);
        if (targetType == FileSystemEntityType.directory) {
          await copyDirectoryMaterialized(
            target,
            targetPath,
            fileSystem: fileSystem,
            paths: paths,
            log: log,
            visitedDirectories: nextVisited,
          );
        } else if (targetType == FileSystemEntityType.file) {
          await copyFileMaterialized(
            target,
            targetPath,
            fileSystem: fileSystem,
            paths: paths,
            log: log,
          );
        }
      } else if (entityType == FileSystemEntityType.directory) {
        await copyDirectoryMaterialized(
          entry.path,
          targetPath,
          fileSystem: fileSystem,
          paths: paths,
          log: log,
          visitedDirectories: nextVisited,
        );
      } else if (entityType == FileSystemEntityType.file) {
        await copyFileMaterialized(
          entry.path,
          targetPath,
          fileSystem: fileSystem,
          paths: paths,
          log: log,
        );
      }
    }
  }

  /// Copies [sourcePath] to [destPath], dereferencing symlinks with cycle
  /// protection.
  static Future<void> copyFileMaterialized(
    String sourcePath,
    String destPath, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required Log log,
  }) async {
    final resolved = _resolveLinkTarget(
      sourcePath,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
    );
    if (resolved == null) return;
    final srcFile = fileSystem.file(resolved);
    if (!srcFile.existsSync()) return;

    final destFile = fileSystem.file(destPath);
    destFile.parent.createSync(recursive: true);
    final bytes = await srcFile.readAsBytes();
    await destFile.writeAsBytes(bytes, flush: true);
  }

  static String? _resolveLinkTarget(
    String path, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required Log log,
  }) {
    var current = path;
    final seen = <String>{};
    for (var depth = 0; depth < 32; depth++) {
      final type = fileSystem.typeSync(current, followLinks: false);
      if (type != FileSystemEntityType.link) {
        return current;
      }
      final normalized = paths.normalize(current);
      if (!seen.add(normalized)) {
        log.logWarn('Skipping cyclic symlink at $path');
        return null;
      }
      final rawTarget = fileSystem.link(current).targetSync();
      current = paths.isAbsolute(rawTarget)
          ? rawTarget
          : paths.normalize(paths.join(paths.dirname(current), rawTarget));
    }
    log.logWarn('Skipping deeply nested symlink chain at $path');
    return null;
  }

  static final RegExp _entryPointPattern = RegExp(
    r'(?:^|\s)@(?:main|UIApplicationMain)\b|\bNSExtensionMain\b|\bint\s+main\s*\(',
    multiLine: true,
  );

  /// Returns whether source files define their own entry point (`main.swift`,
  /// `@main`, `@UIApplicationMain`, `NSExtensionMain`, or C `main`).
  static bool hasExplicitEntryPoint({
    required List<String> swiftFiles,
    required List<String> cStyleFiles,
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
  }) {
    for (final swiftFile in swiftFiles) {
      if (paths.basename(swiftFile) == 'main.swift') return true;
      final file = fileSystem.file(swiftFile);
      if (file.existsSync() &&
          _entryPointPattern.hasMatch(file.readAsStringSync())) {
        return true;
      }
    }
    for (final nativeFile in cStyleFiles) {
      final file = fileSystem.file(nativeFile);
      if (file.existsSync() &&
          _entryPointPattern.hasMatch(file.readAsStringSync())) {
        return true;
      }
    }
    return false;
  }

  /// Ensures thin 64-bit Mach-O files at [binaryPath] have an 8-byte aligned
  /// `LC_SYMTAB.stroff` so modern iOS dyld accepts binaries linked off-macOS.
  static Future<void> alignMachOFile(
    String binaryPath, {
    required HostFileSystemInterface fileSystem,
    required Log log,
  }) async {
    final file = fileSystem.file(binaryPath);
    if (!file.existsSync()) return;
    var bytes = await file.readAsBytes();
    if (!_isThinMachO64(bytes)) return;
    var changed = MachOLinkeditAligner.alignBytes(bytes, source: binaryPath);
    if (!changed &&
        MachOLinkeditAligner.isMisaligned(bytes, source: binaryPath)) {
      final relocated = MachOLinkeditAligner.relocateBytes(
        bytes,
        source: binaryPath,
      );
      if (relocated != null) {
        bytes = relocated;
        changed = true;
      }
    }
    if (changed) {
      await file.writeAsBytes(bytes, flush: true);
      log.logTrace('Realigned LINKEDIT string table in $binaryPath');
    }
  }

  static bool _isThinMachO64(Uint8List bytes) =>
      bytes.length >= 4 &&
      ByteData.sublistView(bytes).getUint32(0, Endian.little) == 0xFEEDFACF;

  static const _plistDoctype =
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
      '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">';

  /// Parses either a binary (`bplist00`) or XML Apple `.plist` payload into a
  /// Dart object, stripping any leading UTF-8 BOM and suppressing parser
  /// stdout noise.
  static Object parsePlistBytes(Uint8List bytes) => runZoned(() {
    if (bytes.length >= 6 &&
        bytes[0] == 0x62 &&
        bytes[1] == 0x70 &&
        bytes[2] == 0x6c &&
        bytes[3] == 0x69 &&
        bytes[4] == 0x73 &&
        bytes[5] == 0x74) {
      return PropertyListSerialization.propertyListWithData(
        bytes.buffer.asByteData(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    }
    var xml = utf8.decode(bytes);
    if (xml.startsWith('\uFEFF')) {
      xml = xml.substring(1);
    }
    if (!xml.contains('<!DOCTYPE') && xml.contains('<plist')) {
      xml = xml.replaceFirst('<plist', '$_plistDoctype\n<plist');
    }
    return PropertyListSerialization.propertyListWithString(xml);
  }, zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}));
}
