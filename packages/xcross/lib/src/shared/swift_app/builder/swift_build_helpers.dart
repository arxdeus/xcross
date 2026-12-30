// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/apple_native_helpers.dart';
import 'package:xcross/src/shared/apple/bundle/apple_materialized_copy.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';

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

  static final _windowsPath = RegExp(r'^(?:[A-Za-z]:[\\/]|\\\\)');

  /// Splits Xcode list build settings (`HEADER_SEARCH_PATHS`,
  /// `GCC_PREPROCESSOR_DEFINITIONS`, etc.) where entries may contain quoted
  /// spaces. A backslash escapes only a following quote or, in a run before a
  /// quote, another backslash. Any other one is a Windows path separator.
  static List<String> tokenizeShellWords(String raw) {
    final result = <String>[];
    final current = StringBuffer();
    var inToken = false;
    String? quote;
    var quoteStart = 0;

    for (var i = 0; i < raw.length; i++) {
      final char = raw[i];
      if (char == r'\' && quote != "'") {
        var end = i;
        while (end < raw.length && raw[end] == r'\') {
          end++;
        }
        final next = end < raw.length ? raw[end] : '';
        final count = end - i;
        final escapable = next == '"' || (next == "'" && quote == null);
        // A quoted folder may end in a separator: "C:\Headers\".
        final closes =
            escapable &&
            count.isOdd &&
            quote != null &&
            (!raw.contains(quote, end + 1) ||
                _windowsPath.hasMatch(
                  current.toString().substring(quoteStart),
                ));
        if (escapable && !closes) {
          current.write(r'\' * (count ~/ 2));
          if (count.isOdd) {
            current.write(next);
            end++;
          }
        } else {
          current.write(r'\' * count);
        }
        inToken = true;
        i = end - 1;
        continue;
      }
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
        quoteStart = current.length;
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

      final normalizedCandidate = paths.normalize(candidate);
      final rootDir = fileSystem.directory(normalizedCandidate);
      if (!rootDir.existsSync()) {
        addUnique(candidate);
        continue;
      }
      _collectSubdirectories(
        normalizedCandidate,
        fileSystem: fileSystem,
        paths: paths,
        onDirectory: addUnique,
      );
    }

    return resolved;
  }

  static void _collectSubdirectories(
    String logicalDir, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required void Function(String) onDirectory,
  }) {
    final normalizedDir = paths.normalize(logicalDir);
    onDirectory(normalizedDir);
    final directory = fileSystem.directory(normalizedDir);
    final childNames = <String>[];
    for (final entry in directory.listSync(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = paths.basename(entry.path);
      if (name.startsWith('.')) continue;
      final ext = paths.extension(name).toLowerCase();
      if (_skippedSearchBundleExtensions.contains(ext)) continue;
      childNames.add(name);
    }
    childNames.sort();
    for (final name in childNames) {
      _collectSubdirectories(
        paths.join(normalizedDir, name),
        fileSystem: fileSystem,
        paths: paths,
        onDirectory: onDirectory,
      );
    }
  }

  /// Splits a possibly forward- or back-slashed relative path into segments so
  /// [paths.joinAll] creates valid host paths on Windows, Linux, and macOS.
  static List<String> splitMixedPath(String rawPath) =>
      AppleMaterializedCopy.splitMixedPath(rawPath);

  /// Normalizes `SWIFT_VERSION` values (`5.0` -> `5`, `6.0` -> `6`) for `swiftc`.
  static String? normalizeSwiftVersion(String? raw) =>
      AppleNativeHelpers.normalizeSwiftVersion(raw);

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
  }) => AppleMaterializedCopy.copyDirectory(
    sourceDir,
    destDir,
    fileSystem: fileSystem,
    paths: paths,
    log: log,
    visitedDirectories: visitedDirectories,
  );

  /// Copies [sourcePath] to [destPath], dereferencing symlinks with cycle
  /// protection.
  static Future<void> copyFileMaterialized(
    String sourcePath,
    String destPath, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required Log log,
  }) => AppleMaterializedCopy.copyFile(
    sourcePath,
    destPath,
    fileSystem: fileSystem,
    paths: paths,
    log: log,
  );

  /// Ensures thin 64-bit Mach-O files at [binaryPath] have an 8-byte aligned
  /// `LC_SYMTAB.stroff` so modern iOS dyld accepts binaries linked off-macOS.
  static Future<void> alignMachOFile(
    String binaryPath, {
    required HostFileSystemInterface fileSystem,
    required Log log,
  }) => AppleNativeHelpers.alignMachOFile(
    binaryPath,
    fileSystem: fileSystem,
    log: log,
  );

  /// Parses either a binary (`bplist00`) or XML Apple `.plist` payload into a
  /// Dart object, stripping any leading UTF-8 BOM and suppressing parser
  /// stdout noise.
  static Object parsePlistBytes(Uint8List bytes) =>
      EntitlementsResolver.parsePlist(bytes);
}
