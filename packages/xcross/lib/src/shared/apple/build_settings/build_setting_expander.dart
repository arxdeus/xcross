// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Expands Xcode build setting references in [value], the way Xcode expands
/// build settings and Info.plist values.
///
/// Supports `$(NAME)` and `${NAME}`, references nested in a name
/// (`$(FOO_$(BAR))`), values that reference other settings (expanded
/// recursively), `$(inherited)` (empty here, xcconfig evaluation substitutes
/// it before expansion) and the modifiers `:rfc1034identifier`,
/// `:c99extidentifier`, `:identifier`, `:lower`, `:upper`, `:base`, `:dir`,
/// `:file`, `:suffix`, `:standardizepath` and `:default=VALUE`.
///
/// A setting [settings] does not define expands to an empty string, as in
/// Xcode, and is reported through [onUnknown] (empty names such as `$()` are
/// not). With [preserveUnknown] the reference is kept verbatim instead, for
/// evaluation passes that may still see the setting defined later.
///
/// Throws a [FormatException] on a reference cycle.
@internal
String expandBuildSettings(
  String value,
  Map<String, String> settings, {
  void Function(String name)? onUnknown,
  bool preserveUnknown = false,
}) => BuildSettingExpander(
  settings,
  onUnknown: onUnknown,
  preserveUnknown: preserveUnknown,
).expand(value, <String>{});

/// One expansion of build setting references, caching resolved settings.
@internal
final class BuildSettingExpander {
  BuildSettingExpander(
    this.settings, {
    required this.onUnknown,
    required this.preserveUnknown,
  });

  final Map<String, String> settings;
  final void Function(String name)? onUnknown;
  final bool preserveUnknown;
  final _cache = <String, String>{};

  String expand(String value, Set<String> stack) {
    if (!value.contains(r'$')) return value;
    final out = StringBuffer();
    var index = 0;
    while (index < value.length) {
      final start = value.indexOf(r'$', index);
      if (start < 0 || start + 1 >= value.length) break;
      final open = value[start + 1];
      final close = switch (open) {
        '(' => ')',
        '{' => '}',
        _ => null,
      };
      if (close == null) {
        out.write(value.substring(index, start + 1));
        index = start + 1;
        continue;
      }
      final end = _matching(value, start + 2, open, close);
      if (end < 0) break;
      out
        ..write(value.substring(index, start))
        ..write(
          _reference(value.substring(start + 2, end), open, close, stack),
        );
      index = end + 1;
    }
    if (index < value.length) out.write(value.substring(index));
    return out.toString();
  }

  /// Index of the [close] that balances an [open] before [from], or -1.
  static int _matching(String value, int from, String open, String close) {
    var depth = 1;
    for (var i = from; i < value.length; i++) {
      final c = value[i];
      if (c == open) depth++;
      if (c == close && --depth == 0) return i;
    }
    return -1;
  }

  String _reference(String body, String open, String close, Set<String> stack) {
    final content = expand(body, stack);
    final colon = content.indexOf(':');
    final name = colon < 0 ? content : content.substring(0, colon);
    final modifiers = colon < 0 ? '' : content.substring(colon + 1);
    final raw = name == 'inherited' ? null : settings[name];
    String resolved;
    if (raw == null) {
      // An explicit `:default=` already says what an unknown setting means.
      if (preserveUnknown &&
          name.isNotEmpty &&
          name != 'inherited' &&
          !modifiers.contains('default=')) {
        return '\$$open$content$close';
      }
      if (name.isNotEmpty && name != 'inherited') onUnknown?.call(name);
      resolved = '';
    } else {
      resolved = _setting(name, raw, stack);
    }
    return _applyModifiers(resolved, modifiers);
  }

  String _setting(String name, String raw, Set<String> stack) {
    if (_cache[name] case final String cached) return cached;
    if (!stack.add(name)) {
      throw FormatException('Build setting reference cycle: $name');
    }
    try {
      return _cache[name] = expand(raw, stack);
    } finally {
      stack.remove(name);
    }
  }

  static String _applyModifiers(String value, String modifiers) {
    if (modifiers.isEmpty) return value;
    var result = value;
    var rest = modifiers;
    while (rest.isNotEmpty) {
      if (rest.startsWith('default=')) {
        // The default value runs to the end and may itself contain ':'.
        if (result.isEmpty) result = rest.substring('default='.length);
        break;
      }
      final colon = rest.indexOf(':');
      final modifier = colon < 0 ? rest : rest.substring(0, colon);
      rest = colon < 0 ? '' : rest.substring(colon + 1);
      result = applyBuildSettingModifier(result, modifier);
    }
    return result;
  }
}

/// Applies one Xcode build setting [modifier] to [value]. Unknown modifiers
/// leave the value unchanged.
@internal
String applyBuildSettingModifier(String value, String modifier) =>
    switch (modifier) {
      'rfc1034identifier' => value.replaceAll(RegExp('[^A-Za-z0-9-]'), '-'),
      'c99extidentifier' ||
      'identifier' => value.replaceAll(RegExp('[^A-Za-z0-9_]'), '_'),
      'lower' => value.toLowerCase(),
      'upper' => value.toUpperCase(),
      'base' => p.posix.basenameWithoutExtension(value),
      'dir' => value.contains('/') ? '${p.posix.dirname(value)}/' : '',
      'file' => p.posix.basename(value),
      'suffix' => p.posix.extension(value),
      'standardizepath' => p.posix.normalize(value),
      _ => value,
    };
