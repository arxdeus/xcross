// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';

/// Resolves one Xcode build configuration in its textual include order.
@internal
final class XcconfigResolver {
  XcconfigResolver(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Flutter's generated settings are a fallback only when there is no
  /// authored Debug configuration. A Debug file that includes Generated must
  /// evaluate that include exactly once, at the point where it appears.
  Future<Map<String, String>> readDebugConfiguration({
    required String debugPath,
    required String generatedPath,
    String configuration = 'Debug',
    String sdk = 'iphoneos',
    String arch = 'arm64',
    Map<String, String> defaults = const {},
    Map<String, String> overrides = const {},
  }) => readFiles(
    [if (fileSystem.file(debugPath).existsSync()) debugPath else generatedPath],
    configuration: configuration,
    sdk: sdk,
    arch: arch,
    defaults: defaults,
    overrides: overrides,
  );

  /// Synchronous twin of [readDebugConfiguration].
  Map<String, String> readDebugConfigurationSync({
    required String debugPath,
    required String generatedPath,
    String configuration = 'Debug',
    String sdk = 'iphoneos',
    String arch = 'arm64',
    Map<String, String> defaults = const {},
    Map<String, String> overrides = const {},
  }) => readFilesSync(
    [if (fileSystem.file(debugPath).existsSync()) debugPath else generatedPath],
    configuration: configuration,
    sdk: sdk,
    arch: arch,
    defaults: defaults,
    overrides: overrides,
  );

  static Map<String, String> parseText(
    String text, {
    String configuration = 'Debug',
    String sdk = 'iphoneos',
    String arch = 'arm64',
    Map<String, String> defaults = const {},
    Map<String, String> overrides = const {},
  }) {
    final evaluation = XcconfigEvaluation(
      configuration: configuration,
      sdk: sdk,
      arch: arch,
      defaults: defaults,
      overrides: overrides,
    );
    applyText(evaluation, text);
    return evaluation.resolved();
  }

  /// Applies every logical line of xcconfig [text] to [evaluation].
  /// `#include` lines are skipped: there is no file to resolve them against.
  static void applyText(XcconfigEvaluation evaluation, String text) {
    for (final line in _logicalLines(text.split(RegExp(r'\r?\n')))) {
      evaluation.apply(line);
    }
  }

  /// Process each root and its required or optional includes in text order.
  Future<Map<String, String>> readFiles(
    Iterable<String> paths, {
    String configuration = 'Debug',
    String sdk = 'iphoneos',
    String arch = 'arm64',
    Map<String, String> defaults = const {},
    Map<String, String> overrides = const {},
  }) async {
    final evaluation = XcconfigEvaluation(
      configuration: configuration,
      sdk: sdk,
      arch: arch,
      defaults: defaults,
      overrides: overrides,
    );
    final reader = XcconfigFileReader(evaluation, fileSystem, this.paths);
    for (final path in paths) {
      await reader.read(path, optional: true);
    }
    return evaluation.resolved();
  }

  /// Synchronous twin of [readFiles].
  Map<String, String> readFilesSync(
    Iterable<String> paths, {
    String configuration = 'Debug',
    String sdk = 'iphoneos',
    String arch = 'arm64',
    Map<String, String> defaults = const {},
    Map<String, String> overrides = const {},
  }) {
    final evaluation = XcconfigEvaluation(
      configuration: configuration,
      sdk: sdk,
      arch: arch,
      defaults: defaults,
      overrides: overrides,
    );
    final reader = XcconfigFileReader(evaluation, fileSystem, this.paths);
    for (final path in paths) {
      reader.readSync(path, optional: true);
    }
    return evaluation.resolved();
  }

  /// Join Xcode's backslash-continued physical lines before parsing settings.
  static Iterable<String> _logicalLines(Iterable<String> lines) sync* {
    final comments = XcconfigComments();
    var pending = '';
    for (final raw in lines) {
      final line = comments.strip(raw).trimRight();
      if (_endsWithContinuation(line)) {
        pending += '${line.substring(0, line.length - 1).trim()} ';
        continue;
      }
      yield (pending + line.trimLeft()).trim();
      pending = '';
    }
    if (pending.isNotEmpty) {
      throw const FormatException('Unterminated xcconfig line continuation');
    }
  }

  /// An odd number of trailing backslashes leaves the last one unescaped,
  /// which continues the setting on the next physical line.
  static bool _endsWithContinuation(String line) {
    var trailingBackslashes = 0;
    for (
      var index = line.length - 1;
      index >= 0 && line[index] == r'\';
      index--
    ) {
      trailingBackslashes++;
    }
    return trailingBackslashes.isOdd;
  }
}

/// Reads xcconfig files depth-first, evaluating each `#include` at the point
/// where it appears and rejecting include cycles.
@internal
final class XcconfigFileReader {
  XcconfigFileReader(this._evaluation, this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  static final _include = RegExp(
    r'^#include(\?)?\s+(?:"([^"]+)"|<([^>]+)>)\s*$',
  );

  final XcconfigEvaluation _evaluation;
  final _activeFiles = <String>{};

  Future<void> read(String path, {required bool optional}) async {
    final opened = _enter(path, optional: optional);
    if (opened == null) return;
    try {
      for (final include in _applyLines(
        opened.resolved,
        await opened.file.readAsLines(),
      )) {
        await read(include.path, optional: include.optional);
      }
    } finally {
      _activeFiles.remove(opened.resolved);
    }
  }

  void readSync(String path, {required bool optional}) {
    final opened = _enter(path, optional: optional);
    if (opened == null) return;
    try {
      for (final include in _applyLines(
        opened.resolved,
        opened.file.readAsLinesSync(),
      )) {
        readSync(include.path, optional: include.optional);
      }
    } finally {
      _activeFiles.remove(opened.resolved);
    }
  }

  ({File file, String resolved})? _enter(
    String path, {
    required bool optional,
  }) {
    final file = fileSystem.file(path);
    if (!file.existsSync()) {
      if (optional) return null;
      throw FormatException('Required xcconfig include not found: $path');
    }
    final resolved = paths.normalize(file.absolute.path);
    if (!_activeFiles.add(resolved)) {
      throw FormatException('xcconfig include cycle at $resolved');
    }
    return (file: file, resolved: resolved);
  }

  Iterable<({String path, bool optional})> _applyLines(
    String resolved,
    Iterable<String> lines,
  ) sync* {
    for (final line in XcconfigResolver._logicalLines(lines)) {
      final include = _include.firstMatch(line);
      if (include == null) {
        _evaluation.apply(line);
        continue;
      }
      final includedPath = include[2] ?? include[3];
      yield (
        path: paths.normalize(
          paths.join(paths.dirname(resolved), includedPath),
        ),
        optional: include[1] == '?',
      );
    }
  }
}

/// How specifically a conditional assignment matched the current build.
@internal
typedef XcconfigSpecificity = ({int conditions, int literalCharacters});

/// Accumulates assignments for one configuration/SDK/architecture triple.
@internal
final class XcconfigEvaluation {
  XcconfigEvaluation({
    required this.configuration,
    required this.sdk,
    required this.arch,
    required this.defaults,
    required this.overrides,
    this.bindEagerly = true,
    this.strict = true,
  });

  // The selector may itself contain '='. Match the complete key and its
  // selectors before splitting off the assignment value.
  static final _assignment = RegExp(
    r'^([A-Za-z_][A-Za-z_0-9.]*)(\s*(?:\[[^\]]+\])*)\s*=\s*(.*)$',
  );
  static final _qualifier = RegExp(r'\[([^\]]+)\]');

  final String configuration;
  final String sdk;
  final String arch;
  final Map<String, String> defaults;
  final Map<String, String> overrides;

  /// Expand references already defined when a setting is assigned. When
  /// false, values keep their references for the caller to expand later
  /// against the complete layered settings (see [assigned]).
  final bool bindEagerly;

  /// Throw on lines that are not assignments, instead of skipping them.
  final bool strict;

  final _values = <String, String>{};
  final _specificities = <String, XcconfigSpecificity>{};

  void apply(String raw) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('//') || line.startsWith('#')) return;
    final assignment = _assignment.firstMatch(line);
    if (assignment == null) {
      if (!strict) return;
      throw FormatException('Unsupported xcconfig assignment: $line');
    }
    final key = assignment[1]!;
    final specificity = _matchQualifiers(assignment[2]!);
    if (specificity == null || _isOutranked(key, specificity)) return;

    final assigned = substituteInherited(
      assignment[3]!,
      _values[key] ?? defaults[key],
    );
    // Bind references already available at this point in the include stream.
    // Unknown forward references remain for the final resolution pass.
    _values[key] = bindEagerly
        ? expandBuildSettings(assigned, {
            ...defaults,
            ..._values,
            ...overrides,
          }, preserveUnknown: true)
        : assigned;
    _specificities[key] = specificity;
  }

  /// Specificity of the `[kind=pattern]` qualifiers in [head], or null when
  /// any qualifier does not match the current build.
  XcconfigSpecificity? _matchQualifiers(String head) {
    var conditions = 0;
    var literalCharacters = 0;
    for (final match in _qualifier.allMatches(head)) {
      final qualifier = match[1]!;
      final eq = qualifier.indexOf('=');
      final kind = eq < 0 ? 'config' : qualifier.substring(0, eq);
      final pattern = eq < 0 ? qualifier : qualifier.substring(eq + 1);
      final actual = switch (kind.toLowerCase()) {
        'config' => configuration,
        'sdk' => sdk,
        'arch' => arch,
        _ => throw FormatException(
          'Unsupported xcconfig qualifier: $qualifier',
        ),
      };
      if (!_globMatches(pattern, actual)) return null;
      conditions++;
      literalCharacters += pattern.replaceAll('*', '').length;
    }
    return (conditions: conditions, literalCharacters: literalCharacters);
  }

  static bool _globMatches(String pattern, String actual) => RegExp(
    '^${RegExp.escape(pattern).replaceAll(r'\*', '.*')}\$',
    caseSensitive: false,
  ).hasMatch(actual);

  /// A matching conditional value outranks the unconditional value even if
  /// the latter appears later. Equal conditions retain last-assignment order.
  bool _isOutranked(String key, XcconfigSpecificity candidate) {
    final previous = _specificities[key];
    if (previous == null) return false;
    return candidate.conditions < previous.conditions ||
        (candidate.conditions == previous.conditions &&
            candidate.literalCharacters < previous.literalCharacters);
  }

  /// Final values for every assigned key plus all overrides, with remaining
  /// forward references resolved against the complete setting set. Unknown
  /// references stay literal so a later consumer can still supply them.
  Map<String, String> resolved() {
    final all = {...defaults, ..._values, ...overrides};
    return {
      for (final key in _values.keys)
        key: expandBuildSettings(all[key]!, all, preserveUnknown: true),
      ...overrides,
    };
  }

  /// [defaults] layered under every assigned value, unexpanded unless
  /// [bindEagerly].
  Map<String, String> assigned() => {...defaults, ..._values};

  /// Replaces `$(inherited)` and `${inherited}` in [value] with [inherited],
  /// the value the setting had in the layer below.
  static String substituteInherited(String value, String? inherited) => value
      .replaceAll(r'$(inherited)', inherited ?? '')
      .replaceAll(r'${inherited}', inherited ?? '');
}

/// Removes C-style comments without mistaking quoted values for comments.
/// The state belongs to one xcconfig file so a block may span several lines.
@internal
final class XcconfigComments {
  bool _inBlock = false;

  String strip(String line) {
    final result = StringBuffer();
    var quoted = false;
    var escaped = false;
    for (var index = 0; index < line.length; index++) {
      final character = line[index];
      final next = index + 1 < line.length ? line[index + 1] : '';
      if (_inBlock) {
        if (character == '*' && next == '/') {
          _inBlock = false;
          index++;
        }
        continue;
      }
      if (!quoted && character == '/' && next == '*') {
        _inBlock = true;
        result.write(' ');
        index++;
        continue;
      }
      // A trailing line comment starts after whitespace. Keep unquoted URL
      // values such as https://example.invalid intact.
      if (!quoted &&
          character == '/' &&
          next == '/' &&
          (index == 0 || line[index - 1].trim().isEmpty)) {
        break;
      }
      result.write(character);
      if (character == '"' && !escaped) quoted = !quoted;
      escaped = character == r'\' && !escaped;
    }
    return result.toString();
  }
}
