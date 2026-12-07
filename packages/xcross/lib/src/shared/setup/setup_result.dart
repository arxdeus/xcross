// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';

/// Toolchain directories a setup script reported through the file named by
/// `XCROSS_SETUP_RESULT`, one `key=value` per line.
@internal
final class SetupResult {
  const SetupResult({this.llvm = const [], this.swift});

  factory SetupResult.parse(
    String contents, {
    void Function(String line)? onUnknown,
  }) {
    final llvm = <String>[];
    String? swift;
    for (final raw in contents.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final separator = line.indexOf('=');
      final key = separator < 0 ? line : line.substring(0, separator).trim();
      final value = separator < 0 ? '' : line.substring(separator + 1).trim();
      final safe =
          !value.contains(RegExp(r'[\x00-\x1f\x7f]')) &&
          (value.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value));
      if (value.isNotEmpty && !safe) {
        onUnknown?.call(line);
        continue;
      }
      switch (key) {
        case 'llvm' when value.isNotEmpty:
          if (!llvm.contains(value)) llvm.add(value);
        case 'swift' when value.isNotEmpty:
          swift = value;
        default:
          onUnknown?.call(line);
      }
    }
    return SetupResult(llvm: List.unmodifiable(llvm), swift: swift);
  }

  static const environmentVariable = 'XCROSS_SETUP_RESULT';

  final List<String> llvm;
  final String? swift;

  bool get isEmpty => llvm.isEmpty && swift == null;

  /// [toolchains] with this result applied (llvm appended, swift replaced),
  /// and a description of each change.
  ({XcrossConfigToolchains toolchains, List<String> changes}) applyTo(
    XcrossConfigToolchains toolchains,
  ) {
    final changes = <String>[];
    final merged = [...toolchains.llvm];
    for (final directory in llvm) {
      if (merged.contains(directory)) continue;
      merged.add(directory);
      changes.add('toolchains.llvm += $directory');
    }
    final newSwift = swift ?? toolchains.swift;
    if (newSwift != toolchains.swift) {
      changes.add('toolchains.swift = $newSwift');
    }
    return (
      toolchains: XcrossConfigToolchains(swift: newSwift, llvm: merged),
      changes: changes,
    );
  }

  /// [source] (a config whose parsed toolchains are [current]) with only
  /// `toolchains` edited, keeping the rest of the document as written.
  String editYaml(String source, XcrossConfigToolchains current) {
    final applied = applyTo(current).toolchains;
    final added = applied.llvm.skip(current.llvm.length);
    final editor = YamlEditor(source);
    final toolchains = editor.parseAt(const [
      'toolchains',
    ], orElse: () => wrapAsYamlNode(null));
    if (toolchains is! YamlMap) {
      editor.update(
        const ['toolchains'],
        {
          'swift': ?applied.swift,
          if (applied.llvm.isNotEmpty) 'llvm': applied.llvm,
        },
      );
      return editor.toString();
    }
    if (applied.swift case final swift? when swift != current.swift) {
      editor.update(const ['toolchains', 'swift'], swift);
    }
    if (added.isEmpty) return editor.toString();
    final existing = editor.parseAt(const [
      'toolchains',
      'llvm',
    ], orElse: () => wrapAsYamlNode(null));
    if (existing is YamlList) {
      for (final directory in added) {
        editor.appendToList(const ['toolchains', 'llvm'], directory);
      }
    } else {
      final current = existing.value as Object?;
      editor.update(const ['toolchains', 'llvm'], [?current, ...added]);
    }
    return editor.toString();
  }
}
