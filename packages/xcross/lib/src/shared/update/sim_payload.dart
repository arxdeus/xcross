// studio: 050 — the simulator inside the engine bundle (P7-S-1, P7-S-10).
//
// The bundle ships one pinned simulator at `<engine root>/libexec/sim/`: the
// window program, the engine program and the guest libraries, plus
// `sim-manifest.json` with the path, size and SHA-256 of every other file
// (made by the simulator's payload step, `sim-prototype\pack1\tools\pack1\
// payload.py`). The installers and `xcross update` replace the whole folder;
// nothing of the user's lives there (device data, window settings and the
// pipeline cache are in the simulator's data folder, `XCROSS_SIM_DATA` or
// `<LOCALAPPDATA>\xcross\sim`).
@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/update/internal/archive_entry_path.dart';

/// One file of the payload as its manifest names it.
@internal
@immutable
final class SimPayloadFile {
  const SimPayloadFile({
    required this.path,
    required this.size,
    required this.sha256,
  });

  /// `/`-separated, relative to the payload folder.
  final String path;
  final int size;

  /// Lowercase hex.
  final String sha256;
}

/// The manifest of a simulator payload.
@internal
@immutable
final class SimPayloadManifest {
  const SimPayloadManifest({required this.version, required this.files});

  final String version;
  final List<SimPayloadFile> files;

  int get totalSize => files.fold(0, (sum, file) => sum + file.size);
}

/// Reads and checks the simulator payload of an engine bundle.
@internal
abstract final class SimPayload {
  /// The payload directory of the bundle that holds the simulator.
  static const directory = 'libexec';

  /// The simulator's folder inside [directory].
  static const folder = 'sim';

  static const manifestName = 'sim-manifest.json';
  static const format = 1;

  /// Files every payload must list (the locator starts these).
  static const required = ['sim-window2.exe', 'engine/build/engrun.exe'];

  static final _digest = RegExp(r'^[0-9a-f]{64}$');

  /// Parses [contents] of `sim-manifest.json`; throws [XcrossError].
  static SimPayloadManifest parse(String contents) {
    final Object? decoded;
    try {
      decoded = jsonDecode(contents);
    } on FormatException catch (error) {
      throw XcrossError('$manifestName is not JSON: ${error.message}');
    }
    if (decoded is! Map<String, Object?> || decoded['format'] != format) {
      throw XcrossError('$manifestName is not a format $format manifest');
    }
    final list = decoded['files'];
    if (list is! List || list.isEmpty) {
      throw XcrossError('$manifestName lists no files');
    }
    final seen = <String>{};
    final files = <SimPayloadFile>[];
    for (final entry in list) {
      if (entry is! Map<String, Object?>) {
        throw XcrossError('$manifestName has an entry that is not an object');
      }
      final path = entry['path'];
      final size = entry['size'];
      final digest = entry['sha256'];
      if (path is! String ||
          size is! int ||
          size < 0 ||
          digest is! String ||
          !_digest.hasMatch(digest)) {
        throw XcrossError('$manifestName has a malformed entry: $entry');
      }
      // The same rule as for archive entries: a manifest must never name a
      // file outside the payload folder.
      if (ArchiveEntryPath.sanitize(path) != path || path == manifestName) {
        throw XcrossError('$manifestName names an unsafe path: "$path"');
      }
      if (!seen.add(path.toLowerCase())) {
        throw XcrossError('$manifestName lists $path more than once');
      }
      files.add(SimPayloadFile(path: path, size: size, sha256: digest));
    }
    final version = decoded['version'];
    return SimPayloadManifest(
      version: version is String && version.isNotEmpty ? version : 'unnamed',
      files: List.unmodifiable(files),
    );
  }

  /// What is wrong with the payload in [root] (empty: it matches its
  /// manifest): a missing or changed file, a file the manifest does not list,
  /// a missing program.
  static List<String> problems(
    HostFileSystemInterface fileSystem,
    p.Context paths,
    String root,
  ) {
    final SimPayloadManifest manifest;
    try {
      manifest = read(fileSystem, paths, root);
    } on XcrossError catch (error) {
      return [error.message];
    }
    final problems = <String>[];
    final listed = <String>{};
    for (final file in manifest.files) {
      listed.add(file.path.toLowerCase());
      final entity = fileSystem.file(
        paths.joinAll([root, ...file.path.split('/')]),
      );
      if (!entity.existsSync()) {
        problems.add('missing ${file.path}');
        continue;
      }
      final bytes = entity.readAsBytesSync();
      if (bytes.length != file.size) {
        problems.add(
          'size of ${file.path} is ${bytes.length}, the manifest says '
          '${file.size}',
        );
      } else if (sha256.convert(bytes).toString() != file.sha256) {
        problems.add('SHA-256 of ${file.path} does not match the manifest');
      }
    }
    for (final name in required) {
      if (!listed.contains(name)) problems.add('the manifest lacks $name');
    }
    // Listed entries start with the directory's own (host) path, which on
    // Windows carries the `\\?\` prefix; cut that off rather than compare
    // differently spelled absolute paths.
    final directory = fileSystem.directory(root);
    final prefix = directory.path.replaceAll(RegExp(r'[\\/]+$'), '');
    for (final entity
        in directory.listSync(recursive: true).whereType<File>()) {
      final relative = entity.path
          .substring(prefix.length)
          .replaceAll(r'\', '/')
          .replaceFirst(RegExp('^/+'), '');
      if (relative == manifestName) continue;
      if (!listed.contains(relative.toLowerCase())) {
        problems.add('$relative is not in the manifest');
      }
    }
    return problems;
  }

  /// The manifest of the payload in [root]; throws [XcrossError].
  static SimPayloadManifest read(
    HostFileSystemInterface fileSystem,
    p.Context paths,
    String root,
  ) {
    final file = fileSystem.file(paths.join(root, manifestName));
    if (!file.existsSync()) {
      throw XcrossError('the simulator payload has no $manifestName');
    }
    return parse(file.readAsStringSync());
  }

  /// Throws [XcrossError] unless the payload in [root] matches its manifest.
  /// [label] names the payload in the message (an archive, a folder).
  static SimPayloadManifest verify(
    HostFileSystemInterface fileSystem,
    p.Context paths,
    String root, {
    required String label,
  }) {
    final found = problems(fileSystem, paths, root);
    if (found.isNotEmpty) {
      final shown = found.take(5).join('\n  ');
      final more = found.length > 5 ? '\n  (${found.length - 5} more)' : '';
      throw XcrossError(
        'the simulator payload of $label is damaged:\n  $shown$more',
      );
    }
    return read(fileSystem, paths, root);
  }
}
