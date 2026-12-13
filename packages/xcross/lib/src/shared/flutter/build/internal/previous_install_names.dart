import 'package:meta/meta.dart';
import 'package:yaml/yaml.dart';

final _tapiHeader = RegExp(r'^---[ \t]+!tapi-tbd[ \t]*(?=\r?\n)');
final _previous = RegExp(
  r'^\$ld\$previous\$([^$]+)\$([^$]*)\$2\$([^$]+)\$([^$]+)\$(\S+)\$$',
);
final _version = RegExp(r'^\d+(?:\.\d+){0,2}$');
final _invalidCharacter = RegExp(r'[\x00-\x1f\x7f]');

@internal
Map<String, String> previousInstallNames(
  String source, {
  required String installName,
  required int minimumOs,
}) {
  if (minimumOs < 0 || minimumOs > 0xffffffff || !_absolute(installName)) {
    return const {};
  }
  final Object? document;
  try {
    document = loadYaml(source.trimLeft().replaceFirst(_tapiHeader, '---'));
  } on YamlException {
    return const {};
  }
  if (document is! YamlMap ||
      document['tbd-version'] is! int ||
      document['tbd-version'] != 4 ||
      document['install-name'] != installName) {
    return const {};
  }
  final targets = _deviceTargets(document['targets']);
  final exports = document['exports'];
  if (targets.isEmpty || exports is! YamlList) return const {};

  final target = targets.contains('arm64-ios') ? 'arm64-ios' : 'arm64e-ios';
  final names = <String, String>{};
  final ambiguous = <String>{};
  for (final group in exports) {
    if (group is! YamlMap ||
        !_deviceTargets(group['targets']).contains(target)) {
      continue;
    }
    final symbols = group['symbols'];
    if (symbols is! YamlList) continue;
    for (final entry in symbols.whereType<String>()) {
      final match = _previous.firstMatch(entry);
      if (match == null || _invalidCharacter.hasMatch(entry)) continue;
      final prior = match[1]!;
      final compatibility = match[2]!;
      final start = _packed(match[3]!);
      final end = _packed(match[4]!);
      final symbol = match[5]!;
      if (!_absolute(prior) ||
          prior == installName ||
          (compatibility.isNotEmpty && _packed(compatibility) == null) ||
          start == null ||
          end == null ||
          minimumOs < start ||
          minimumOs >= end) {
        continue;
      }
      if (names.putIfAbsent(symbol, () => prior) != prior) {
        ambiguous.add(symbol);
      }
    }
  }
  ambiguous.forEach(names.remove);
  return names;
}

Set<String> _deviceTargets(Object? value) {
  if (value is! YamlList || value.any((target) => target is! String)) return {};
  return {'arm64-ios', 'arm64e-ios'}..retainAll(value);
}

bool _absolute(String name) =>
    name.startsWith('/') &&
    !_invalidCharacter.hasMatch(name) &&
    name.trim() == name &&
    name
        .substring(1)
        .split('/')
        .every((part) => part.isNotEmpty && part != '.' && part != '..');

int? _packed(String version) {
  if (!_version.hasMatch(version)) return null;
  final parts = version.split('.');
  var result = 0;
  for (var i = 0; i < 3; i++) {
    final part = i < parts.length ? int.tryParse(parts[i]) : 0;
    if (part == null || part > (i == 0 ? 0xffff : 0xff)) return null;
    result = (result << 8) | part;
  }
  return result;
}
