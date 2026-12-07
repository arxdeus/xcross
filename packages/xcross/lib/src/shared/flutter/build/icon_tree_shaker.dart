// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:record_use/record_use.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

/// Subsets icon fonts to the glyphs the app references.
/// Older Flutter SDKs use const_finder to locate IconData in the kernel.
/// Newer SDKs provide recorded usages from the frontend compiler.
/// Both mechanisms use font-subset to retain the required glyphs.
@internal
final class IconTreeShaker<T extends PlatformHostInterface> {
  IconTreeShaker({
    required this.runner,
    required this.dart,
    required this.constFinder,
    required this.fontSubset,
    this.recordedUsesPath,
  });
  final ProcessRunner<T> runner;
  final String dart;
  final String constFinder;
  final String fontSubset;

  /// When present, use the frontend compiler's recorded usages rather than
  /// invoking the legacy ConstFinder snapshot.
  final String? recordedUsesPath;

  static const _iconDataLibrary = 'package:flutter/src/widgets/icon_data.dart';

  /// Retain one glyph when a bundled framework icon font has no recorded
  /// usages, matching flutter_tools' recorded-usage implementation.
  static const _fallbackCodePoints = <String, int>{
    'MaterialIcons': 57415,
    'packages/cupertino_icons/CupertinoIcons': 62418,
  };

  /// Subset every icon font in [fontManifest] that [appDill] references, in
  /// place under [assetsDir].
  Future<void> shake({
    required String assetsDir,
    required String appDill,
    required List<Map<String, Object?>> fontManifest,
  }) async {
    final iconData = await findConstants(appDill);

    if (recordedUsesPath != null) {
      for (final entry in fontManifest) {
        final family = entry['family'];
        if (family is! String) continue;
        final fallback = _fallbackCodePoints[family];
        if (fallback != null) {
          iconData.putIfAbsent(family, () => [fallback]);
        }
      }
    }

    final fonts = iconFonts(fontManifest, iconData.keys.toSet());
    if (fonts.length != iconData.length) {
      runner.log.logStatus(
        'Expected to find fonts for ${iconData.keys}, but found '
        '${fonts.keys}. This usually means you are referring to font families '
        'in an IconData class but not including them in the assets section of '
        'your pubspec.yaml, are missing the package that would include them, '
        'or are missing "uses-material-design: true".',
      );
    }
    final paths = runner.host.paths.context;
    for (final MapEntry(key: family, value: asset) in fonts.entries) {
      final codePoints = iconData[family];
      if (codePoints == null) {
        throw FlutterBuildError(
          'Expected to find font code points for $family, but none were found.',
        );
      }
      await subset(paths.join(assetsDir, asset), codePoints);
    }
  }

  /// Family keys and referenced IconData code points, discovered through
  /// recorded usages or the legacy kernel-based ConstFinder.
  @visibleForTesting
  Future<Map<String, List<int>>> findConstants(String appDill) async {
    if (recordedUsesPath case final path?) {
      return _findRecordedConstants(path);
    }

    final result = await runner.run(dart, [
      constFinder,
      '--kernel-file',
      appDill,
      '--class-library-uri',
      _iconDataLibrary,
      '--class-name',
      'IconData',
      '--annotation-class-name',
      '_StaticIconProvider',
      '--annotation-class-library-uri',
      _iconDataLibrary,
    ]);
    if (result.exitCode != 0) {
      throw FlutterBuildError('ConstFinder failure: ${result.stderr}');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(result.stdout);
    } on FormatException catch (error) {
      throw FlutterBuildError('Invalid ConstFinder output: $error');
    }
    if (decoded is! Map<String, Object?>) {
      throw FlutterBuildError(
        'Invalid ConstFinder output: expected a top level JSON object, got '
        '$decoded.',
      );
    }
    final nonConstant = _objects(decoded['nonConstantLocations']);
    if (nonConstant.isNotEmpty) {
      throw FlutterBuildError(
        'This application cannot tree shake icons fonts. It has non-constant '
        'instances of IconData at the following locations:\n'
        '${nonConstant.map((l) => '- ${l['file']}:${l['line']}:${l['column']}').join('\n')}\n'
        'Avoid non-constant invocations of IconData or try to build again with '
        '--no-tree-shake-icons.',
      );
    }
    final constants = <String, List<int>>{};
    for (final instance in _objects(decoded['constantInstances'])) {
      final package = instance['fontPackage'];
      final family = instance['fontFamily'];
      final codePoint = instance['codePoint'];
      if (package is! String? || family is! String? || codePoint is! num) {
        throw FlutterBuildError(
          'Invalid ConstFinder result. Expected "fontPackage" to be a String, '
          '"fontFamily" to be a String, and "codePoint" to be an int, got: '
          '$instance.',
        );
      }
      if (family == null) continue;
      final key = package == null ? family : 'packages/$package/$family';
      (constants[key] ??= []).add(codePoint.round());
    }
    return constants;
  }

  Map<String, List<int>> _findRecordedConstants(String path) {
    final file = runner.host.fileSystem.file(path);
    if (!file.existsSync() || file.lengthSync() == 0) {
      throw FlutterBuildError(
        'Missing or empty recorded icon usage file: $path',
      );
    }

    final Recordings recordings;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?>) {
        throw const FormatException('Expected a top level JSON object.');
      }
      recordings = Recordings.fromJson(decoded);
    } on Object catch (error) {
      throw FlutterBuildError('Invalid recorded icon usage in $path: $error');
    }

    final constants = <String, List<int>>{};

    for (final entry in recordings.instances.entries) {
      if (!_isIconDataDefinition(entry.key)) continue;

      for (final reference in entry.value) {
        final fields = _recordedIconFields(reference);
        final codePoint = fields['codePoint'];
        final family = fields['fontFamily'];
        final package = fields['fontPackage'];

        if (codePoint is! IntConstant) {
          throw FlutterBuildError(
            'Invalid recorded IconData: expected an integer codePoint.',
          );
        }

        // IconData without a font family may refer to a system font,
        // rather than a font bundled with the application.
        if (family is! StringConstant) continue;

        final key = package is StringConstant
            ? 'packages/${package.value}/${family.value}'
            : family.value;

        (constants[key] ??= []).add(codePoint.value);
      }
    }

    return constants;
  }

  bool _isIconDataDefinition(DefinitionWithInstances definition) {
    if (definition is Class) {
      return definition.name == 'IconData' &&
          definition.library.uri == _iconDataLibrary;
    }

    final name = definition.toString();
    const qualifiedName = '$_iconDataLibrary::IconData';
    return name == qualifiedName || name.startsWith('$qualifiedName.');
  }

  Map<String, Constant> _recordedIconFields(InstanceReference reference) {
    if (reference case InstanceConstantReference(
      instanceConstant: InstanceConstant(:final fields),
    )) {
      return fields;
    }

    if (reference is InstanceCreationReference &&
        reference.positionalArguments.every((arg) => arg is Constant) &&
        reference.namedArguments.values.every((arg) => arg is Constant)) {
      return {
        if (reference.positionalArguments.isNotEmpty)
          'codePoint': reference.positionalArguments.first as Constant,
        for (final entry in reference.namedArguments.entries)
          entry.key: entry.value as Constant,
      };
    }

    throw FlutterBuildError(
      'This application cannot tree shake icon fonts. It has non-constant '
      'instances of IconData. Avoid non-constant invocations of IconData '
      'or try to build again with --no-tree-shake-icons.',
    );
  }

  /// Family key to the asset key of its only font file, for [families].
  @visibleForTesting
  static Map<String, String> iconFonts(
    List<Map<String, Object?>> fontManifest,
    Set<String> families,
  ) {
    final result = <String, String>{};
    for (final entry in fontManifest) {
      final family = entry['family'];
      if (family is! String) {
        throw FlutterBuildError(
          'FontManifest.json invalid: expected the family value to be a '
          'string, got: $family.',
        );
      }
      if (!families.contains(family)) continue;
      final fonts = _objects(entry['fonts']);
      if (fonts.length != 1) {
        throw FlutterBuildError(
          'This tool cannot process icon fonts with multiple fonts in a single '
          'family.',
        );
      }
      final asset = fonts.single['asset'];
      if (asset is! String) {
        throw FlutterBuildError(
          'FontManifest.json invalid: expected "asset" value to be a string, '
          'got: $asset.',
        );
      }
      result[family] = asset;
    }
    return result;
  }

  /// Replace [font] with a subset holding only [codePoints]. Files that are
  /// not TrueType/OpenType fonts are left untouched, as flutter_tools does.
  @visibleForTesting
  Future<bool> subset(String font, List<int> codePoints) async {
    final fileSystem = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final input = fileSystem.file(font);
    if (!isTrueTypeFont(paths.basename(font), _header(font))) return false;
    final output = '$font.subset';
    final process = await runner.start(fontSubset, [output, font]);
    final stdoutText = process.stdout.transform(utf8.decoder).join();
    final stderrText = process.stderr.transform(utf8.decoder).join();
    try {
      process.stdin.writeln(codePoints.join(' '));
      await process.stdin.flush();
      await process.stdin.close();
    } on Object {
      // The exit code reports the failure.
    }
    final code = await process.exitCode;
    final stdout = await stdoutText;
    final stderr = await stderrText;
    if (code != 0) {
      runner.log.logTrace(stdout);
      throw FlutterBuildError(
        'Font subsetting failed with exit code $code.\n$stderr',
      );
    }
    final before = input.lengthSync();
    await fileSystem.file(output).rename(font);
    final after = fileSystem.file(font).lengthSync();
    final reduction = ((before - after) / before * 100).toStringAsFixed(1);
    runner.log.logStatus(
      'Font asset "${paths.basename(font)}" was tree-shaken, reducing it from '
      '$before to $after bytes ($reduction% reduction). Tree-shaking can be '
      'disabled by providing the --no-tree-shake-icons flag when building your '
      'app.',
    );
    return true;
  }

  List<int> _header(String font) {
    final file = runner.host.fileSystem.file(font);
    if (!file.existsSync() || file.lengthSync() < 12) return const [];
    final handle = file.openSync();
    try {
      return handle.readSync(12);
    } finally {
      handle.closeSync();
    }
  }

  /// flutter_tools accepts `font/ttf` and `font/otf` (package:mime: by
  /// extension, unless the header is a WOFF2 file) of at least 12 bytes.
  @visibleForTesting
  static bool isTrueTypeFont(String name, List<int> header) {
    if (header.length < 12) return false;
    if (ascii.decode(header.sublist(0, 4), allowInvalid: true) == 'wOF2') {
      return false;
    }
    final dot = name.lastIndexOf('.');
    if (dot < 0) return false;
    return const {'ttf', 'otf'}.contains(name.substring(dot + 1).toLowerCase());
  }

  static List<Map<String, Object?>> _objects(Object? value) => [
    if (value is List<Object?>)
      for (final item in value)
        if (item is Map<String, Object?>) item,
  ];
}
