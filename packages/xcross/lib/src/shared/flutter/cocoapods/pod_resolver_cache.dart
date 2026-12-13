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
  const PodResolverCache(this.fs, this.root);
  final HostFileSystemInterface fs;
  final String root;

  Future<String> metadata(String path, {bool index = false}) async {
    final file = fs.file(p.join(root, path));
    if (file.existsSync() &&
        (!index ||
            DateTime.now().difference(file.lastModifiedSync()) <
                const Duration(hours: 24))) {
      return file.readAsStringSync();
    }
    final text = utf8.decode(await _get(Uri.https('cdn.cocoapods.org', path)));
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
    final spec = jsonDecode(json) as Map<String, dynamic>;
    final source = spec['source'];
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
      final bytes = await _get(uri);
      for (final hash in [sha256, sha1]) {
        final expected = source[hash == sha256 ? 'sha256' : 'sha1'];
        if (expected != null &&
            hash.convert(bytes).toString() !=
                expected.toString().toLowerCase()) {
          throw XcrossError('Source checksum mismatch for $name');
        }
      }
      final archive = switch (bytes.take(2).toList()) {
        [80, 75] => ZipDecoder().decodeBytes(bytes, verify: true),
        [31, 139] => TarDecoder().decodeBytes(
          const GZipDecoder().decodeBytes(bytes, verify: true),
          verify: true,
        ),
        _ => throw XcrossError(
          'Unsupported archive for $name. Expected ZIP or tar.gz.',
        ),
      };
      await destination.parent.create(recursive: true);
      final temp = await destination.parent.createTemp('extract-');
      try {
        var count = 0;
        for (final entry in archive.files) {
          if (!entry.isFile && !entry.isSymbolicLink) continue;
          final path = ArchiveEntryPath.resolve(temp.path, entry.name);
          if (path == null || entry.isSymbolicLink) {
            throw XcrossError('Unsafe archive entry for $name: ${entry.name}');
          }
          final file = fs.file(path);
          await file.parent.create(recursive: true);
          await file.writeAsBytes(entry.content as List<int>);
          count++;
        }
        if (count == 0) throw XcrossError('Empty source archive for $name');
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
}

Future<Uint8List> _get(Uri initial) async {
  var uri = initial;
  final client = http.Client();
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
      return await response.stream.toBytes().timeout(
        const Duration(minutes: 3),
      );
    }
    throw XcrossError('Too many CocoaPods redirects from ${uri.host}');
  } finally {
    client.close();
  }
}
