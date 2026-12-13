// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/update/internal/archive_entry_path.dart';

@internal
final class PodResolverCache {
  const PodResolverCache(
    this.fs,
    this.root, {
    required this.createHttpClient,
    this.maxDownload = 128 << 20,
    this.maxEntry = 64 << 20,
    this.maxExpanded = 256 << 20,
    this.maxEntries = 20000,
  });
  final http.Client Function() createHttpClient;
  final int maxDownload;
  final int maxEntry;
  final int maxExpanded;
  final int maxEntries;
  final HostFileSystemInterface fs;
  final String root;

  Future<String> metadata(String path, {bool index = false}) async {
    final target = ArchiveEntryPath.resolve(root, path);
    if (target == null || path.contains('\x00')) {
      throw XcrossError('Unsafe metadata path');
    }
    final file = fs.file(target);
    if (file.existsSync() &&
        (!index ||
            DateTime.now().difference(file.lastModifiedSync()) <
                const Duration(hours: 24))) {
      return file.readAsStringSync();
    }
    final text = utf8.decode(
      await _get(Uri.https('cdn.cocoapods.org', path), 8 << 20),
    );
    await file.parent.create(recursive: true);
    final tmp = await file.parent.createTemp('metadata-');
    try {
      final staged = fs.file(p.join(tmp.path, 'data'));
      await staged.writeAsString(text);
      await staged.rename(file.path);
    } finally {
      await tmp.delete(recursive: true);
    }
    return text;
  }

  Future<String> sources(String name, String json) async {
    final Object? spec = jsonDecode(json);
    final source = switch (spec) {
      {'source': final Map<String, Object?> value} => value,
      _ => throw XcrossError('Missing or invalid source for pod $name.'),
    };
    final Uri uri;
    var github = false;
    if (source case {'git': final String git, 'tag': final String tag}) {
      final repo = Uri.parse(git);
      if (repo.scheme != 'https' ||
          repo.host != 'github.com' ||
          repo.pathSegments.length != 2 ||
          tag.isEmpty ||
          source['submodules'] == true) {
        throw XcrossError(
          'Unsupported Git source for $name. Expected HTTPS GitHub repository and tag without submodules.',
        );
      }
      final slug = repo.path.replaceFirst(RegExp(r'\.git$'), '');
      uri = Uri.https('codeload.github.com', '$slug/zip/refs/tags/$tag');
      github = true;
    } else if (source case {'http': final String url}) {
      uri = Uri.parse(url);
    } else {
      throw XcrossError(
        'Unsupported source for pod $name. Supply an HTTPS archive or install in ios/Pods.',
      );
    }
    final destination = fs.directory(
      p.join(root, 'sources', sha256.convert(utf8.encode(json)).toString()),
    );
    if (!destination.existsSync()) {
      final bytes = await _get(uri, maxDownload);
      for (final hash in [sha256, sha1]) {
        final expected = source[hash == sha256 ? 'sha256' : 'sha1'];
        if (expected != null &&
            hash.convert(bytes).toString() !=
                expected.toString().toLowerCase()) {
          throw XcrossError('Source checksum mismatch for $name');
        }
      }
      await destination.parent.create(recursive: true);
      final temp = await destination.parent.createTemp('extract-');
      try {
        try {
          await _extract(bytes, name, temp.path);
        } on ArchiveException catch (error) {
          throw XcrossError('Invalid source archive for $name: $error');
        }
        try {
          await temp.rename(destination.path);
        } on FileSystemException {
          if (!destination.existsSync()) rethrow;
        }
      } finally {
        if (temp.existsSync()) await temp.delete(recursive: true);
      }
    }
    if (github ||
        source['flatten'] == true ||
        (!uri.path.endsWith('.zip') && source['flatten'] != false)) {
      final entries = await destination
          .list(followLinks: false)
          .take(2)
          .toList();
      if (entries.length == 1 && entries.single is Directory) {
        return entries.single.path;
      }
    }
    return destination.path;
  }

  Future<void> _extract(Uint8List bytes, String name, String root) async {
    var remaining = maxExpanded;
    var count = 0;
    final entries = <String, Uint8List Function()>{};
    void add(
      String filename,
      int size,
      Uint8List Function() read, {
      required bool directory,
    }) {
      if (++count > maxEntries ||
          size < 0 ||
          size > maxEntry ||
          size > remaining) {
        throw XcrossError('Source archive exceeds extraction limits for $name');
      }
      remaining -= size;
      if (directory && (filename == './' || filename == '.')) return;
      if (filename.length > 4096) {
        throw XcrossError('Archive path too long for $name');
      }
      final path = ArchiveEntryPath.resolve(root, filename);
      if (path == null ||
          filename.contains('\x00') ||
          entries.containsKey(path)) {
        throw XcrossError('Unsafe archive entry for $name: $filename');
      }
      if (!directory) entries[path] = read;
    }

    switch (bytes.take(4).toList()) {
      case [80, 75, 3, 4]:
        // Walk headers lazily. ZipDecoder can inflate symlinks before callbacks.
        for (final header in ZipDirectory().headers(
          InputMemoryStream(bytes),
          verify: true,
        )) {
          final type = (header.externalFileAttributes >> 16) & 0xf000;
          if (type != 0 && type != 0x8000 && type != 0x4000 ||
              header.generalPurposeBitFlag.isOdd ||
              !const {0, 8}.contains(header.compressionMethod)) {
            throw XcrossError(
              'Unsupported ZIP entry for $name: ${header.filename}',
            );
          }
          add(header.filename, header.uncompressedSize, () {
            final file = header.file!
              ..verify = true
              ..throwOnError = true;
            if (file.flags.isOdd ||
                file.unsupportedMethod != null ||
                file.compressionMethod !=
                    (header.compressionMethod == 0
                        ? CompressionType.none
                        : CompressionType.deflate)) {
              throw XcrossError('Unsupported ZIP compression for $name');
            }
            // archive 4.7.1 caps inflation at the central directory size and
            // checks the actual length and CRC with verification enabled.
            return file.getStream().toUint8List();
          }, directory: type == 0x4000 || header.filename.endsWith('/'));
        }
      case [31, 139, 8, _]:
        final tar = const GZipDecoder().decodeBytes(
          bytes,
          verify: true,
          maxOutputSize: maxExpanded,
        );
        TarDecoder().decodeBytes(
          tar,
          verify: true,
          keepEntries: false,
          callback: (entry) {
            if (entry.isSymbolicLink || entry.isHardLink) {
              throw XcrossError('Unsafe archive link for $name');
            }
            add(
              entry.name,
              entry.size,
              () => entry.content,
              directory: !entry.isFile,
            );
          },
        );
      default:
        throw XcrossError(
          'Unsupported archive for $name. Expected ZIP or tar.gz.',
        );
    }
    if (entries.isEmpty) throw XcrossError('Empty source archive for $name');
    for (final entry in entries.entries) {
      final file = fs.file(entry.key);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(entry.value());
    }
  }

  Future<Uint8List> _get(Uri initial, int limit) async {
    var uri = initial;
    final client = createHttpClient();
    try {
      for (var i = 0; i < 6; i++) {
        if (uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty) {
          throw XcrossError(
            'Only HTTPS URLs are allowed for CocoaPods downloads.',
          );
        }
        final response = await client
            .send(http.Request('GET', uri)..followRedirects = false)
            .timeout(const Duration(seconds: 30));
        final location = response.headers['location'];
        if (response.statusCode >= 300 &&
            response.statusCode < 400 &&
            location != null) {
          await response.stream.listen(null).cancel();
          uri = uri.resolve(location);
          continue;
        }
        if (response.statusCode != 200) {
          throw XcrossError(
            'CocoaPods download failed: HTTP ${response.statusCode} from ${uri.host}${uri.path}',
          );
        }
        final bytes = BytesBuilder(copy: false);
        final timer = Stopwatch()..start();
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 30),
        )) {
          if (timer.elapsed > const Duration(minutes: 3)) {
            throw XcrossError('CocoaPods download timed out');
          }
          if (chunk.length > limit - bytes.length) {
            throw XcrossError('CocoaPods download exceeds $limit bytes');
          }
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      }
      throw XcrossError('Too many CocoaPods redirects from ${uri.host}');
    } finally {
      client.close();
    }
  }
}
