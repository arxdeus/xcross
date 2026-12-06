import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/compose/project/ios_app_config.dart';
import 'package:xcross/src/shared/compose/swift/swift_host_paths.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Content-hash watcher over a KMP module's Kotlin sources.
///
/// Deliberately separate from the Flutter [SourceWatcher]: that one is scoped
/// to `lib/**.dart` and is owned by the frontend_server reload path, while a
/// Compose rebuild is driven by `src/**` Kotlin/Gradle inputs. Sharing one
/// class would mean a config object whose options are always wrong for one of
/// the two callers.
///
/// Hash-based rather than mtime-based for the same reason as the Flutter
/// watcher: mtime is unreliable on virtiofs/WSL mounts and across the Gradle
/// daemon's own writes, and a spurious "changed" here costs a ~2 minute
/// Kotlin/Native rebuild.
@internal
final class KotlinSourceWatcher {
  KotlinSourceWatcher(
    this.projectRoot, {
    required this.files,
    List<String>? searchRoots,
    this.iosAppDir,
  }) : _searchRoots = searchRoots == null
           ? null
           : List.unmodifiable(searchRoots);

  /// KMP project root (the directory holding `settings.gradle.kts`).
  final String projectRoot;
  final HostFileSystemInterface files;

  /// `--ios-app-dir`, absolute or relative to [projectRoot]. Null resolves the
  /// iOS app directory the way the build does.
  final String? iosAppDir;

  final List<String>? _searchRoots;

  final Map<String, int> _hashes = {};

  /// Extensions that can change what the built framework contains.
  ///
  /// Gradle files matter as much as Kotlin here: a dependency bump in
  /// `build.gradle.kts` changes the framework without touching a single
  /// `.kt` file. `.swift` covers SwiftUI hosts: the rebuild re-detects the
  /// project, so a newly added Swift import is checked by the preflight. Only
  /// the Swift files discovery reads count (see [isSwiftHostSource]), so a
  /// `pod install` or an edited test target does not trigger a rebuild.
  static const _watchedExtensions = {
    '.kt',
    '.swift',
    '.kts',
    '.klib',
    '.toml',
    '.properties',
  };

  /// Files outside [_watchedExtensions] that change the build: the Swift
  /// packages the SwiftUI host links are declared in the Xcode project and
  /// pinned in `Package.resolved`.
  static const _watchedNames = {'project.pbxproj', 'Package.resolved'};

  /// Directories that never contain hand-edited sources. `build/` is the big
  /// one: it holds Gradle's own outputs, which change on every build and would
  /// make every check report "changed" forever.
  static const _skippedDirectories = {
    'build',
    '.gradle',
    '.git',
    '.idea',
    '.kotlin',
    'DerivedData',
  };

  /// Every watched source file under the project, as absolute paths.
  List<String> sourceFiles() {
    final hostDirectory = _hostDirectory();
    final hostSources = hostDirectory == null
        ? const <String>{}
        : {
            for (final s in swiftHostSources(files, hostDirectory))
              p.normalize(p.absolute(s)),
          };
    final paths = <String>[];
    for (final root in _roots(hostDirectory)) {
      final directory = files.directory(root);
      if (!directory.existsSync()) continue;
      final pending = <Directory>[directory];
      while (pending.isNotEmpty) {
        final List<FileSystemEntity> entries;
        try {
          entries = pending.removeLast().listSync(followLinks: false);
        } on FileSystemException {
          continue;
        }
        for (final entity in entries) {
          final name = p.basename(entity.path);
          if (entity is Directory) {
            if (name.startsWith('.') || _skippedDirectories.contains(name)) {
              continue;
            }
            pending.add(entity);
          } else if (entity is File &&
              (_watchedNames.contains(name) ||
                  _watchedExtensions.contains(p.extension(name)) &&
                      (p.extension(name) != '.swift' ||
                          hostSources.contains(
                            p.normalize(entity.absolute.path),
                          )))) {
            paths.add(entity.absolute.path);
          }
        }
      }
    }
    paths.sort();
    return paths;
  }

  /// Record the current content of every watched file as the baseline.
  void snapshot() {
    _hashes
      ..clear()
      ..addAll({for (final path in sourceFiles()) path: ?_contentHash(path)});
  }

  /// Whether any watched file changed since [snapshot]. Advances the baseline,
  /// so an immediate second call returns false.
  bool hasChanges() => changedFiles().isNotEmpty;

  /// Watched files added, removed, or edited since the last snapshot.
  /// NOT a pure query: it advances the baseline as it walks.
  List<String> changedFiles() {
    final changed = <String>[];
    final seen = <String>{};
    for (final path in sourceFiles()) {
      seen.add(path);
      final hash = _contentHash(path);
      if (hash == null) continue;
      if (_hashes[path] != hash) {
        _hashes[path] = hash;
        changed.add(path);
      }
    }
    // A deleted file changes the build just as much as an edited one.
    for (final path in _hashes.keys.toList()) {
      if (!seen.contains(path)) {
        _hashes.remove(path);
        changed.add(path);
      }
    }
    return changed;
  }

  /// Drop [paths] from the baseline so the next check reports them as
  /// changed again. Used after a failed build: the walk already advanced the
  /// baseline, so without this a retry would see "no changes" and skip the
  /// rebuild the user is waiting for.
  void invalidate(Iterable<String> paths) {
    for (final path in paths) {
      _hashes.remove(path);
    }
  }

  /// The searched trees, plus an iOS app directory kept outside them (an
  /// `--ios-app-dir ../ios`), whose Swift sources and Xcode project still
  /// change the build.
  List<String> _roots(String? hostDirectory) {
    final roots = _searchRoots ?? [projectRoot];
    if (hostDirectory == null ||
        roots.any(
          (root) =>
              p.equals(root, hostDirectory) || p.isWithin(root, hostDirectory),
        )) {
      return roots;
    }
    return [...roots, hostDirectory];
  }

  /// The iOS app directory the build reads, or null when there is none or the
  /// configured one has gone missing (the next rebuild reports that).
  String? _hostDirectory() {
    try {
      return IosAppConfigLoader(
        files,
      ).resolve(projectRoot, explicit: iosAppDir);
    } on XcrossError {
      return null;
    }
  }

  // Null when the file cannot be read (deleted mid-walk, permissions).
  int? _contentHash(String path) {
    try {
      return _fnv1a(files.file(path).readAsBytesSync());
    } on Object catch (_) {
      return null;
    }
  }

  // 64-bit FNV-1a, matching the Flutter watcher's hash.
  static int _fnv1a(List<int> bytes) {
    var hash = int.parse('-340d631b7bdddcdb', radix: 16);
    for (final byte in bytes) {
      hash = (hash ^ byte) * 0x100_0000_01B3;
    }
    return hash & int.parse('7FFFFFFFFFFFFFFF', radix: 16);
  }
}
