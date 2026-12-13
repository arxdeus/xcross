// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/manifest_lexer.dart';
import 'package:xcross/src/shared/swiftpm/swift_package_host_patches.dart';

@internal
final class SwiftPmHostSourceNormalizer {
  SwiftPmHostSourceNormalizer({required this.fileSystem});
  final SwiftPmArtifactFileSystem fileSystem;

  /// Rewrites Clang-style `-Wl,<argument>...` manifest tokens into the
  /// equivalent arguments accepted by the Swift compiler driver.
  static String normalizeLinkerFlags(String manifest) =>
      manifest.replaceAllMapped(RegExp(r'"-Wl,([^"\\]+)"'), (match) {
        final arguments = match.group(1)!.split(',');
        if (arguments.any((argument) => argument.isEmpty)) {
          return match.group(0)!;
        }
        return [
          for (final argument in arguments) ...['"-Xlinker"', '"$argument"'],
        ].join(', ');
      });

  static String removeUnsafeFlags(String manifest) {
    final code = SwiftPmManifestLexer.swiftCodeMask(manifest);
    var result = manifest;
    for (final call in SwiftPmManifestLexer.swiftCalls(
      manifest,
      '.unsafeFlags',
    ).reversed) {
      if (!code[call.start]) continue;
      var start = call.start;
      var end = call.end;
      // `settings.append(.unsafeFlags([...]))` (apple/swift-log): dropping only
      // the argument leaves an invalid `settings.append()`, so drop the call.
      final appendOpen = RegExp(
        r'\b[A-Za-z_][\w.?!]*?[?!]?\s*\.\s*append\s*\(\s*$',
      ).firstMatch(result.substring(0, start));
      final appendClose = RegExp(r'^\s*\)').firstMatch(result.substring(end));
      if (appendOpen != null && appendClose != null) {
        result = result.replaceRange(
          appendOpen.start,
          end + appendClose.end,
          '',
        );
        continue;
      }
      final trailing = RegExp(r'^\s*,').firstMatch(result.substring(end));
      if (trailing != null) {
        end += trailing.end;
      } else {
        final leading = RegExp(r',\s*$').firstMatch(result.substring(0, start));
        if (leading != null) start = leading.start;
      }
      result = result.replaceRange(start, end, '');
    }
    return result;
  }

  String removeMissingResources(String manifest, String packageDir) {
    final targets = SwiftPmManifestLexer.swiftCalls(manifest, '.target');
    final code = SwiftPmManifestLexer.swiftCodeMask(manifest);
    final resourcePattern = RegExp(
      r'\.(?:process|copy)\(\s*"([^"]+)"\s*\)\s*(?:,|(?=\]))',
    );
    var result = manifest;
    resources:
    for (final match
        in resourcePattern.allMatches(manifest).toList().reversed) {
      if (!code[match.start]) continue;
      var root = packageDir;
      for (final target in targets) {
        if (target.start > match.start || target.end < match.end) continue;
        if (!code[target.start]) continue;
        final name = RegExp(
          r'^\.target\s*\(\s*name\s*:\s*"([^"\\]+)"\s*[,)]',
        ).firstMatch(target.text)?[1];
        final path = RegExp(r'\bpath\s*:').firstMatch(target.text);
        if (path != null) {
          final literal = RegExp(
            r'^\s*"([^"\\]+)"\s*[,)]',
          ).firstMatch(target.text.substring(path.end))?[1];
          if (literal == null) continue resources;
          root = p.joinAll([packageDir, ...literal.split('/')]);
        } else if (name != null) {
          root = p.join(packageDir, 'Sources', name);
        } else {
          continue resources;
        }
        break;
      }
      final resource = p.joinAll([root, ...match.group(1)!.split('/')]);
      if (fileSystem.typeSync(resource) == FileSystemEntityType.notFound) {
        result = result.replaceRange(match.start, match.end, '');
      }
    }
    return result;
  }

  String normalizeHostManifest(String manifest) {
    var result = SwiftPmHostSourceNormalizer.normalizeLinkerFlags(manifest);
    result = exposeMacOSPackageGraphEntries(result);
    result = result.replaceAllMapped(
      RegExp(r'"([^"\r\n]+)/"'),
      (match) => '"${match[1]}"',
    );
    // Package manifests cannot import Foundation; stdlib String(cString:)
    // already decodes UTF-8 (getsentry/sentry-cocoa#7797).
    result = result.replaceAllMapped(
      RegExp(r'String\(cString:\s*([^,]+),\s*encoding:\s*\.utf8\)'),
      (match) => 'String(cString: ${match[1]})',
    );
    return SwiftPmHostSourceNormalizer.isolateEnvironmentGatedGraph(
      result,
      'EXPERIMENTAL_SPM_BUILDS',
    );
  }

  @internal
  static String isolateEnvironmentGatedGraph(String manifest, String variable) {
    if (manifest.contains('products.removeAll()')) return manifest;
    final code = SwiftPmManifestLexer.swiftCodeMask(manifest);
    final lookup = RegExp('getenv\\(\\s*"${RegExp.escape(variable)}"\\s*\\)');
    final bindings = [
      for (final match in RegExp(
        r'\b(?:let|var)\s+([A-Za-z_]\w*)\s*(?::[^=\n]*)?=\s*([^\n]*)',
      ).allMatches(manifest))
        if (code[match.start] && lookup.hasMatch(match[2]!)) match[1]!,
    ];
    final conditionPatterns = [
      lookup,
      for (final binding in bindings) RegExp('\\b${RegExp.escape(binding)}\\b'),
    ];
    for (final keyword in RegExp(r'\bif\b').allMatches(manifest)) {
      if (!code[keyword.start] ||
          (keyword.start > 0 && manifest[keyword.start - 1] == '#')) {
        continue;
      }
      var open = keyword.end;
      while (open < manifest.length && (manifest[open] != '{' || !code[open])) {
        open++;
      }
      if (open >= manifest.length) return manifest;
      final condition = manifest.substring(keyword.end, open);
      if (!conditionPatterns.any((pattern) => pattern.hasMatch(condition))) {
        continue;
      }
      final close = SwiftPmManifestLexer.indexOfMatchingDelimiter(
        manifest,
        open,
      );
      if (close < 0) return manifest;
      final body = manifest.substring(open + 1, close);
      if (!RegExp(r'\bproducts\.append\(').hasMatch(body)) continue;
      return manifest.replaceRange(
        open + 1,
        open + 1,
        '\n    products.removeAll()\n    targets.removeAll()',
      );
    }
    return manifest;
  }

  /// Injects `import <fallback>` lines ahead of imports of a package whose
  /// Windows build fell back to source and needs its Swift half imported
  /// alongside its Objective-C compatibility module (see
  /// [synthesizeBinaryFallbackCompatibility]).
  static String normalizeHostSwiftSource(
    String source, {
    Map<String, List<String>> fallbackSwiftModules = const {},
  }) {
    if (fallbackSwiftModules.isEmpty) return source;

    final importPattern = RegExp(
      r'^([ \t]*(?:(?:@[A-Za-z_][\w.]*(?:\([^\r\n]*\))?[ \t]+)*)'
      r'import[ \t]+)([A-Za-z_][A-Za-z0-9_]*)([ \t]*)(\r?\n|$)',
      multiLine: true,
    );
    final importCode = SwiftPmManifestLexer.swiftCodeMask(source);
    final seen = <String>{};
    for (final match in importPattern.allMatches(source)) {
      final importOffset = match.start + match[1]!.lastIndexOf('import');
      if (importCode[importOffset]) {
        seen.add('${match[1]}${match[2]}');
      }
    }
    return source.replaceAllMapped(importPattern, (match) {
      final importOffset = match.start + match[1]!.lastIndexOf('import');
      if (!importCode[importOffset]) {
        return match[0]!;
      }
      final modules = fallbackSwiftModules[match[2]];
      if (modules == null) return match[0]!;
      final imports = [
        for (final module in modules)
          if (seen.add('${match[1]}$module')) '${match[1]}$module',
      ];
      if (imports.isEmpty) return match[0]!;
      final newline = match[4]!.isEmpty ? '\n' : match[4]!;
      return '${imports.join(newline)}$newline${match[0]}';
    });
  }

  /// Normalizes regular Swift source files below [root] without following
  /// links. Every source is analyzed before any file is changed.
  Future<void> normalizeHostSwiftTree(
    String root, {
    Map<String, List<String>> fallbackSwiftModules = const {},
  }) async {
    if (fileSystem.typeSync(root, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    final files = <File>[];

    Future<void> collect(String directory) async {
      await for (final entity
          in fileSystem.directory(directory).list(followLinks: false)) {
        final type = fileSystem.typeSync(entity.path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await collect(entity.path);
        } else if (type == FileSystemEntityType.file &&
            p.extension(entity.path) == '.swift') {
          final name = p.basename(entity.path);
          if (name != 'Package.swift' &&
              !(name.startsWith('Package@') && name.endsWith('.swift'))) {
            files.add(fileSystem.file(entity.path));
          }
        }
      }
    }

    await collect(root);
    final changes = <File, String>{};
    for (final file in files) {
      final original = await file.readAsString();
      final normalized = SwiftPmHostSourceNormalizer.normalizeHostSwiftSource(
        original,
        fallbackSwiftModules: fallbackSwiftModules,
      );
      if (normalized != original) changes[file] = normalized;
    }
    for (final change in changes.entries) {
      await change.key.writeAsString(change.value);
    }
  }
}
