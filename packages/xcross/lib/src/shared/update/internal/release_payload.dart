// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:archive/archive.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/update/internal/archive_entry_path.dart';
import 'package:xcross/src/shared/update/sim_payload.dart'; // studio: 050

/// The `bin/` + `lib/` (+ `libexec/sim/`) payload unpacked from a release
/// archive.
///
/// A downloaded archive is untrusted input, so every entry is validated before
/// it becomes a path and anything outside the payload directories is ignored
/// rather than written.
@internal
final class ReleasePayload {
  const ReleasePayload(this.host);

  final PlatformHostInterface host;

  /// Directories an update replaces. The Windows zip also ships `LICENSE` and
  /// `THIRD_PARTY_LICENSES/`, which the installers place but updates leave
  /// alone.
  // studio: 050 — `libexec/` holds the simulator payload (P7-S-1), checked
  // against its own manifest like the archive is against SHA256SUMS.txt.
  static const payloadDirs = {'bin', 'lib', SimPayload.directory};

  /// Unpacks [bytes] into [destination] and checks the result is a usable
  /// bundle.
  ///
  /// [asset] selects the container format and names the archive in errors.
  /// [executableName] is the binary the bundle must contain.
  Future<void> extract({
    required List<int> bytes,
    required String asset,
    required String destination,
    required String executableName,
  }) async {
    final Archive archive;
    try {
      archive = asset.endsWith('.zip')
          ? ZipDecoder().decodeBytes(bytes, verify: true)
          : TarDecoder().decodeBytes(
              const GZipDecoder().decodeBytes(bytes, verify: true),
              verify: true,
            );
    } on ArchiveException catch (e) {
      throw XcrossError('refusing to extract $asset: damaged archive ($e)');
    }

    final paths = host.paths.context;
    await host.fileSystem.directory(destination).create(recursive: true);
    for (final entry in archive) {
      // `isFile` stays true for a tar symlink entry, whose payload is a target
      // path rather than content; writing it would produce a plausible-looking
      // but empty binary.
      if (entry.isSymbolicLink) {
        throw XcrossError(
          'refusing to extract $asset: link entry "${entry.name}"',
        );
      }
      if (!entry.isFile) continue;
      final relative = ArchiveEntryPath.sanitize(entry.name);
      final target = relative == null
          ? null
          : paths.joinAll([destination, ...relative.split('/')]);
      if (target == null) {
        throw XcrossError(
          'refusing to extract $asset: unsafe entry "${entry.name}"',
        );
      }
      final segments = relative!.split('/');
      if (segments.length < 2 || !payloadDirs.contains(segments.first)) {
        continue;
      }
      await host.fileSystem
          .directory(paths.dirname(target))
          .create(recursive: true);
      final List<int> content;
      try {
        content = entry.content;
      } on ArchiveException catch (e) {
        throw XcrossError('refusing to extract $asset: damaged archive ($e)');
      }
      await host.fileSystem.file(target).writeAsBytes(content);
    }

    _assertComplete(
      destination: destination,
      asset: asset,
      executableName: executableName,
    );
  }

  /// A half-populated payload must be caught here, before anything installed
  /// is touched.
  void _assertComplete({
    required String destination,
    required String asset,
    required String executableName,
  }) {
    final binary = host.fileSystem.file(
      host.paths.context.join(destination, 'bin', executableName),
    );
    if (!binary.existsSync() || binary.lengthSync() == 0) {
      throw XcrossError('$asset is missing bin/$executableName');
    }
    final libDir = host.fileSystem.directory(
      host.paths.context.join(destination, 'lib'),
    );
    if (!libDir.existsSync() || libDir.listSync().isEmpty) {
      throw XcrossError('$asset is missing its lib/ payload');
    }
    // studio: 050 — optional: a bundle without libexec/ has no simulator.
    final paths = host.paths.context;
    final libexec = host.fileSystem.directory(
      paths.join(destination, SimPayload.directory),
    );
    if (!libexec.existsSync()) return;
    final names = libexec.listSync().map((e) => paths.basename(e.path));
    if (names.any((name) => name != SimPayload.folder)) {
      throw XcrossError(
        '$asset has something other than ${SimPayload.folder}/ in '
        '${SimPayload.directory}/',
      );
    }
    SimPayload.verify(
      host.fileSystem,
      paths,
      paths.join(destination, SimPayload.directory, SimPayload.folder),
      label: asset,
    );
  }
}
