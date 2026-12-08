// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';

/// Expands `$(VAR)` references in a build setting value. Unknown variables are
/// left in place so the caller can tell an unresolved path apart.
@internal
typedef SettingExpander = String Function(String value);

/// Where an app target's entitlements came from.
@internal
enum EntitlementsOrigin {
  /// The target's `CODE_SIGN_ENTITLEMENTS` build setting.
  buildSetting,

  /// A heuristic search for a `*.entitlements` file.
  search,
}

/// An entitlements file and its parsed contents.
@internal
@immutable
final class ResolvedEntitlements {
  const ResolvedEntitlements({
    required this.path,
    required this.origin,
    required this.entitlements,
  });

  final String path;
  final EntitlementsOrigin origin;
  final Map<String, Object?> entitlements;
}

/// Locates and reads an Apple app target's entitlements, shared by the
/// Flutter and Compose front ends (#221).
///
/// The Xcode project is authoritative: the target's `CODE_SIGN_ENTITLEMENTS`
/// for the build configuration, resolved relative to the project directory.
/// Only when there is no project or the setting is unset does it fall back to
/// searching for a `*.entitlements` file, which is how a Compose project
/// without a usable Xcode project gets its capabilities.
@internal
final class EntitlementsResolver {
  EntitlementsResolver(
    this.files, {
    p.Context? paths,
    void Function(String message)? warn,
  }) : paths = paths ?? p.context,
       warn = warn ?? _ignore;

  final HostFileSystemInterface files;
  final p.Context paths;
  final void Function(String message) warn;

  static void _ignore(String _) {}

  /// The entitlements of [target] in [project] (or found by searching under
  /// [root] when there is no declared file), or null when it has none or the
  /// file is unusable. A declared but unresolvable or unreadable file does not
  /// fall back to searching: guessing another file would sign the app with
  /// entitlements its target never declared.
  ResolvedEntitlements? resolve({
    PbxProject? project,
    PbxObject? target,
    String configuration = 'Debug',
    SettingExpander? expand,
    String? root,
    String? appName,
    List<String> searchFirst = const [],
    String subject = 'the app',
  }) {
    final declared = project == null || target == null
        ? null
        : declaredSetting(project, target, configuration: configuration);
    final String path;
    final EntitlementsOrigin origin;
    if (declared != null) {
      final resolved = declaredPath(
        project!,
        declared,
        expand: expand ?? (value) => value,
        subject: subject,
      );
      if (resolved == null) return null;
      path = resolved;
      origin = EntitlementsOrigin.buildSetting;
    } else {
      if (root == null || appName == null) return null;
      final found = search(root, appName, searchFirst: searchFirst);
      if (found == null) return null;
      path = found;
      origin = EntitlementsOrigin.search;
    }
    final entitlements = read(path, subject: subject);
    if (entitlements == null) return null;
    return ResolvedEntitlements(
      path: path,
      origin: origin,
      entitlements: entitlements,
    );
  }

  /// The raw `CODE_SIGN_ENTITLEMENTS` of [target], or null when unset.
  String? declaredSetting(
    PbxProject project,
    PbxObject target, {
    required String configuration,
  }) {
    final value = project.buildSetting(
      target,
      'CODE_SIGN_ENTITLEMENTS',
      configuration: configuration,
    );
    if (value == null || value.trim().isEmpty) return null;
    return value.trim();
  }

  /// [declared] expanded with [expand] and made absolute against the project
  /// directory, or null (with a warning) when a variable stays unresolved.
  String? declaredPath(
    PbxProject project,
    String declared, {
    required SettingExpander expand,
    String subject = 'the app',
  }) {
    final expanded = expand(declared);
    if (expanded.contains(r'$(') || expanded.contains(r'${')) {
      warn(
        'Entitlements of $subject were not used: CODE_SIGN_ENTITLEMENTS '
        '"$declared" uses an unknown build setting.',
      );
      return null;
    }
    return paths.isAbsolute(expanded)
        ? paths.normalize(expanded)
        : paths.normalize(paths.join(project.projectDirectory, expanded));
  }

  /// The parsed entitlements at [path], or null with a warning when the file
  /// is missing, unreadable, not a plist, or not a dictionary.
  Map<String, Object?>? read(String path, {String subject = 'the app'}) {
    final Uint8List bytes;
    try {
      bytes = files.file(path).readAsBytesSync();
    } on FileSystemException catch (error) {
      warn(
        'Entitlements file "$path" of $subject could not be read '
        '(${error.message}); the app is built without its entitlements.',
      );
      return null;
    }
    final Object object;
    try {
      object = parsePlist(bytes);
    } on Object catch (error) {
      warn(
        'Entitlements file "$path" of $subject is not a valid plist '
        '($error); the app is built without its entitlements.',
      );
      return null;
    }
    if (object is! Map<Object?, Object?>) {
      warn('Entitlements file "$path" of $subject is not a dictionary.');
      return null;
    }
    return {
      for (final entry in object.entries)
        if (entry.key case final String key) key: entry.value,
    };
  }

  /// Parses a plist file's [bytes]: binary (`bplist00`) or XML, tolerating
  /// the UTF-8 byte-order mark Windows editors prepend (the XML reader
  /// rejects it). CRLF line endings are handled by the XML reader itself.
  static Object parsePlist(Uint8List bytes) {
    const binaryMagic = [0x62, 0x70, 0x6c, 0x69, 0x73, 0x74]; // bplist
    if (bytes.length >= binaryMagic.length &&
        Iterable<int>.generate(
          binaryMagic.length,
        ).every((i) => bytes[i] == binaryMagic[i])) {
      return PropertyListSerialization.propertyListWithData(
        ByteData.sublistView(bytes),
      );
    }
    var xml = utf8.decode(bytes);
    if (xml.startsWith('\uFEFF')) xml = xml.substring(1);
    return PropertyListSerialization.propertyListWithString(xml);
  }

  /// The path of the app's entitlements file found by searching, or null.
  ///
  /// [searchFirst] directories are tried in order (the `@main` Swift file's
  /// directory, the `iosApp` layouts), then `iosApp` under [root], and only
  /// then a bounded scan of [root].
  String? search(
    String root,
    String appName, {
    List<String> searchFirst = const [],
  }) {
    for (final directory in [
      ...searchFirst,
      paths.join(root, 'iosApp', 'iosApp'),
      paths.join(root, 'iosApp'),
    ]) {
      final found = _preferred(_filesIn(files.directory(directory)), appName);
      if (found != null) return found;
    }
    final scanned = <String>[];
    _scan(files.directory(root), scanned, 0);
    scanned.sort();
    return _preferred(scanned, appName);
  }

  /// Depth the scan descends to. An app target's entitlements sit next to its
  /// Info.plist, a couple of directories below the root at most; anything deeper
  /// is a vendor checkout or generated output.
  static const _maxDepth = 4;

  /// Directories that never hold the app target, and are expensive or wrong to
  /// walk: build output holds copies of the entitlements, and a dependency
  /// manager's tree holds other projects' ones.
  static const _pruned = {
    '.git',
    '.gradle',
    '.dart_tool',
    '.idea',
    'build',
    'node_modules',
    'Pods',
    'DerivedData',
    'vendor',
  };

  void _scan(Directory directory, List<String> out, int depth) {
    if (depth > _maxDepth) return;
    final List<FileSystemEntity> entries;
    try {
      entries = directory.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final entry in entries) {
      final name = paths.basename(entry.path);
      if (entry is Directory) {
        if (_pruned.contains(name) || name.startsWith('.')) continue;
        _scan(entry, out, depth + 1);
      } else if (entry is File && name.endsWith('.entitlements')) {
        out.add(entry.path);
      }
    }
  }

  static List<String> _filesIn(Directory directory) {
    if (!directory.existsSync()) return const [];
    return [
      for (final entity in directory.listSync(followLinks: false))
        if (entity is File && entity.path.endsWith('.entitlements'))
          entity.path,
    ]..sort();
  }

  /// Picks between candidates: the app's own name wins, then an `iosApp`
  /// directory, then a lone candidate. Anything else is ambiguity, and guessing
  /// would enable capabilities on an App ID for a target that never asked.
  String? _preferred(List<String> candidates, String appName) {
    if (candidates.isEmpty) return null;
    final wanted = appName.toLowerCase();
    for (final candidate in candidates) {
      if (paths.basenameWithoutExtension(candidate).toLowerCase() == wanted) {
        return candidate;
      }
    }
    final inIosApp = [
      for (final candidate in candidates)
        if (paths.split(candidate).contains('iosApp')) candidate,
    ];
    if (inIosApp.length == 1) return inIosApp.single;
    return candidates.length == 1 ? candidates.single : null;
  }
}

final _settingReference = RegExp(
  r'\$\(([A-Za-z0-9_]+)(?::[^)]*)?\)|\$\{([A-Za-z0-9_]+)(?::[^}]*)?\}',
);

/// Expands `$(NAME)` and `${NAME}` in [value] from [settings], leaving unknown
/// references in place. A stand-in [SettingExpander] for front ends until the
/// shared build-setting expander replaces it.
@internal
String expandSettingReferences(String value, Map<String, String> settings) {
  var current = value;
  for (var round = 0; round < 4 && current.contains(r'$'); round++) {
    final next = current.replaceAllMapped(
      _settingReference,
      (match) => settings[match.group(1) ?? match.group(2)!] ?? match.group(0)!,
    );
    if (next == current) break;
    current = next;
  }
  return current;
}
