// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/cli/shared/host_file_handle.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/update/internal/archive_entry_path.dart';

/// Prepares the input of `xcross install`: the user's file is never modified;
/// signing and installation work on a copy under a work folder.
@internal
final class AppBundleInput {
  const AppBundleInput({required this.fileSystem, required this.paths});

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// A private copy of the app bundle under [work]: an `.ipa` is extracted
  /// (exactly one `Payload/*.app`), an `.app` is copied. [forSigning]
  /// rewrites binary Info.plists (app and extensions) as XML, which the
  /// signer edits; without it the copy stays byte-identical, so an existing
  /// signature still holds.
  String prepare(String input, String work, {bool forSigning = true}) {
    final trimmed = input.replaceAll(RegExp(r'[\\/]+$'), '');
    final lower = trimmed.toLowerCase();
    final String appPath;
    if (trimmed.isNotEmpty &&
        fileSystem.directory(trimmed).existsSync() &&
        lower.endsWith('.app')) {
      appPath = paths.join(work, paths.basename(trimmed));
      _copyDirectory(fileSystem.directory(trimmed), appPath);
    } else if (fileSystem.file(input).existsSync() &&
        input.toLowerCase().endsWith('.ipa')) {
      appPath = _extractIpa(input, work);
    } else {
      throw XcrossError(
        '${paths.basename(trimmed.isEmpty ? input : trimmed)} is not an '
        'existing .ipa file or .app directory.',
      );
    }
    if (forSigning) _xmlInfoPlists(appPath);
    return appPath;
  }

  /// `CFBundleIdentifier` from the bundle's Info.plist (binary or XML).
  String bundleId(String appPath) {
    final id = _infoPlist(appPath)['CFBundleIdentifier'];
    if (id is! String || id.isEmpty) {
      throw XcrossError(
        '${paths.basename(appPath)} has no CFBundleIdentifier.',
      );
    }
    return id;
  }

  /// Whether the main executable may be App Store encrypted (`SC_Info`):
  /// such apps install but do not start after re-signing.
  bool looksEncrypted(String appPath) =>
      fileSystem.directory(paths.join(appPath, 'SC_Info')).existsSync();

  void _xmlInfoPlists(String appPath) {
    final bundles = [
      appPath,
      if (fileSystem.directory(paths.join(appPath, 'PlugIns')).existsSync())
        for (final entity
            in fileSystem.directory(paths.join(appPath, 'PlugIns')).listSync())
          if (entity is Directory && entity.path.endsWith('.appex'))
            entity.path,
    ];
    for (final bundle in bundles) {
      final file = fileSystem.file(paths.join(bundle, 'Info.plist'));
      if (!file.existsSync()) continue;
      final bytes = file.readAsBytesSync();
      if (!_isBinary(bytes)) continue;
      file.writeAsStringSync(
        PropertyListSerialization.stringWithPropertyList(
          _decode(bytes, bundle),
        ),
      );
    }
  }

  Map<String, Object> _infoPlist(String bundle) {
    final file = fileSystem.file(paths.join(bundle, 'Info.plist'));
    if (!file.existsSync()) {
      throw XcrossError('${paths.basename(bundle)} has no Info.plist.');
    }
    return _decode(file.readAsBytesSync(), bundle);
  }

  Map<String, Object> _decode(Uint8List bytes, String bundle) {
    final Object root;
    try {
      root = _isBinary(bytes)
          ? PropertyListSerialization.propertyListWithData(
              ByteData.sublistView(bytes),
            )
          : PropertyListSerialization.propertyListWithString(
              utf8.decode(bytes),
            );
      // The parser reports malformed input with assorted error types.
    } on Object {
      throw XcrossError(
        '${paths.basename(bundle)}/Info.plist is not a valid property list.',
      );
    }
    if (root is! Map) {
      throw XcrossError(
        '${paths.basename(bundle)}/Info.plist is not a dictionary.',
      );
    }
    return {
      for (final MapEntry(:key, :value) in root.entries)
        if (value != null) '$key': value as Object,
    };
  }

  static bool _isBinary(Uint8List bytes) =>
      bytes.length >= 8 &&
      ascii.decode(bytes.sublist(0, 8), allowInvalid: true) == 'bplist00';

  String _extractIpa(String ipa, String work) {
    final ipaName = paths.basename(ipa);
    final stream = InputFileStream.withFileHandle(
      HostRandomAccessFileHandle.read(fileSystem.file(ipa)),
    );
    try {
      final Archive archive;
      try {
        archive = ZipDecoder().decodeStream(stream, verify: true);
        // archive reports damaged zips with assorted exception types.
      } on Object {
        throw XcrossError('$ipaName is not a readable zip archive.');
      }

      final apps = <String>{};
      final sanitizedEntries = <(ArchiveFile, String)>[];
      for (final entry in archive.files) {
        if (entry.isSymbolicLink) {
          throw XcrossError(
            'Refusing to extract $ipaName: symlink entry "${entry.name}".',
          );
        }
        final sanitized = ArchiveEntryPath.sanitize(entry.name);
        if (sanitized == null) {
          throw XcrossError(
            'Refusing to extract $ipaName: unsafe entry "${entry.name}".',
          );
        }
        sanitizedEntries.add((entry, sanitized));
        if (sanitized.split('/') case [
          'Payload',
          final app,
          ...,
        ] when app.endsWith('.app') && app.length > '.app'.length) {
          apps.add(app);
        }
      }
      if (apps.length != 1) {
        throw XcrossError(
          '$ipaName has ${apps.length} app bundles under Payload/.',
        );
      }

      final workRoot = paths.normalize(paths.absolute(work));
      final appName = apps.single;
      final root = ArchiveEntryPath.resolve(workRoot, appName);
      if (root == null || !paths.isWithin(workRoot, root)) {
        throw XcrossError(
          'Refusing to extract $ipaName: unsafe app bundle name "$appName".',
        );
      }

      final prefix = 'Payload/$appName/';
      fileSystem.directory(root).createSync(recursive: true);
      for (final (entry, sanitized) in sanitizedEntries) {
        if (!sanitized.startsWith(prefix)) continue;
        final relative = sanitized.substring(prefix.length);
        if (relative.isEmpty) continue;
        final resolved = ArchiveEntryPath.resolve(root, relative);
        if (resolved == null || !paths.isWithin(root, resolved)) {
          throw XcrossError(
            'Refusing to extract $ipaName: entry "${entry.name}" escapes '
            'bundle root.',
          );
        }
        if (!entry.isFile) {
          fileSystem.directory(resolved).createSync(recursive: true);
          continue;
        }
        final target = fileSystem.file(resolved);
        target.parent.createSync(recursive: true);
        final output = OutputFileStream.withFileHandle(
          HostRandomAccessFileHandle.write(target),
        );
        try {
          entry.writeContent(output);
        } on Object {
          throw XcrossError('$ipaName has a damaged entry "${entry.name}".');
        } finally {
          output.closeSync();
        }
        if (entry.mode & 0x49 != 0) fileSystem.makeExecutable(resolved);
      }
      return root;
    } finally {
      stream.closeSync();
    }
  }

  void _copyDirectory(Directory source, String target) {
    fileSystem.directory(target).createSync(recursive: true);
    for (final entity in source.listSync(recursive: true, followLinks: false)) {
      final relative = paths.relative(entity.path, from: source.path);
      final destination = paths.join(target, relative);
      if (entity is Link) {
        fileSystem
            .directory(paths.dirname(destination))
            .createSync(recursive: true);
        fileSystem.link(destination).createSync(entity.targetSync());
      } else if (entity is Directory) {
        fileSystem.directory(destination).createSync(recursive: true);
      } else if (entity is File) {
        fileSystem
            .directory(paths.dirname(destination))
            .createSync(recursive: true);
        entity.copySync(fileSystem.file(destination).path);
      }
    }
  }
}
