// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_resolver_cache.dart';

import '../../support/test_file_system.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pod-cache-');
    addTearDown(() => root.delete(recursive: true));
  });
  PodResolverCache cache({
    int download = 8192,
    int entry = 1024,
    int total = 8192,
    int count = 10,
  }) => PodResolverCache(
    const IoFileSystem(longPathPrefix: true),
    root.path,
    createHttpClient: http.Client.new,
    maxDownload: download,
    maxEntry: entry,
    maxExpanded: total,
    maxEntries: count,
  );
  Future<String> fetch(PodResolverCache target, List<int> bytes) =>
      http.runWithClient(
        () => target.sources(
          'Foo',
          '{"source":{"http":"https://example.org/a.zip"}}',
        ),
        () => MockClient((_) async => http.Response.bytes(bytes, 200)),
      );
  Archive files([String path = 'a.m']) => Archive()
    ..addFile(ArchiveFile.bytes(path, utf8.encode('abc')))
    ..addFile(ArchiveFile.bytes('b.m', utf8.encode('def')));
  test(
    'reports invalid source metadata before attempting a download',
    () async {
      for (final json in ['null', '[]', '{}', '{"source":42}']) {
        await expectLater(
          cache().sources('Foo', json),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.toString(),
              'message',
              contains('source for pod Foo'),
            ),
          ),
        );
      }
    },
  );
  test('metadata uses CocoaPods CDN and caches the result', () async {
    const path = 'Specs/a/b/c/Foo/1/Foo.podspec.json';
    await http.runWithClient(
      () => cache().metadata(path),
      () => MockClient((request) async {
        expect(request.url.toString(), 'https://cdn.cocoapods.org/$path');
        return http.Response('{}', 200);
      }),
    );
    expect(await cache().metadata(path), '{}');
    await expectLater(
      cache().metadata('../escape'),
      throwsA(isA<XcrossError>()),
    );
  });
  test(
    'download, entry, total and count limits leave no partial cache',
    () async {
      final zip = ZipEncoder().encode(files());
      for (final target in [
        cache(download: zip.length - 1),
        cache(entry: 2),
        cache(total: 5),
        cache(count: 1),
      ]) {
        await expectLater(fetch(target, zip), throwsA(isA<XcrossError>()));
      }
      final result = await fetch(
        cache(download: zip.length, entry: 3, total: 6, count: 2),
        zip,
      );
      expect(File(p.join(result, 'a.m')).readAsStringSync(), 'abc');
    },
  );
  test(
    'ZIP cannot inflate past an understated central directory size',
    () async {
      final archive = Archive()
        ..addFile(ArchiveFile.bytes('large', List.filled(4096, 65)));
      final zip = ZipEncoder().encode(archive);
      final directory = ZipDirectory()..read(InputMemoryStream(zip));
      final offset = directory.centralDirectoryOffset;
      expect(zip[offset + 10], 8); // Deflate.
      zip.setRange(offset + 24, offset + 28, [1, 0, 0, 0]);
      await expectLater(
        fetch(cache(entry: 1), zip),
        throwsA(isA<XcrossError>()),
      );
    },
  );
  test('gzip limit includes tar padding and headers', () async {
    final tar = TarEncoder().encode(files());
    final bytes = gzip.encode(tar);
    await expectLater(
      fetch(cache(total: tar.length - 1), bytes),
      throwsA(isA<XcrossError>()),
    );
    final result = await fetch(cache(total: tar.length), bytes);
    expect(File(p.join(result, 'b.m')).readAsStringSync(), 'def');
  });
  group('archive links', () {
    // The link order puts chained links before the links they depend on.
    Archive framework() => Archive()
      ..addFile(ArchiveFile.symlink('F.framework/F', 'Versions/Current/F'))
      ..addFile(
        ArchiveFile.symlink('F.framework/Headers', 'Versions/Current/Headers'),
      )
      ..addFile(ArchiveFile.symlink('F.framework/Versions/Current', 'A'))
      ..addFile(ArchiveFile.symlink('F.framework/Missing', 'nowhere'))
      ..addFile(ArchiveFile.symlink('F.framework/Loop', '.'))
      ..addFile(
        ArchiveFile.bytes('F.framework/Versions/A/F', utf8.encode('bin')),
      )
      ..addFile(
        ArchiveFile.bytes(
          'F.framework/Versions/A/Headers/F.h',
          utf8.encode('header'),
        ),
      );
    List<int> zip(Archive archive) => ZipEncoder().encode(archive);
    List<int> tarGz(Archive archive) =>
        gzip.encode(TarEncoder().encode(archive));

    for (final (format, encode) in [('ZIP', zip), ('tar.gz', tarGz)]) {
      test('$format links become copies', () async {
        final result = p.join(
          await fetch(cache(total: 1 << 16, count: 20), encode(framework())),
          'F.framework',
        );
        String read(String path) =>
            File(p.join(result, path)).readAsStringSync();
        expect(read('F'), 'bin');
        expect(read('Headers/F.h'), 'header');
        expect(read('Versions/Current/Headers/F.h'), 'header');
        for (final path in ['F', 'Headers', 'Versions/Current']) {
          expect(FileSystemEntity.isLinkSync(p.join(result, path)), isFalse);
        }
        for (final path in ['Missing', 'Loop']) {
          expect(
            FileSystemEntity.typeSync(p.join(result, path)),
            FileSystemEntityType.notFound,
          );
        }
      });
      test('$format links cannot leave the archive', () async {
        for (final target in ['../../x', '/etc/passwd', 'C:/x', r'..\..\x']) {
          final archive = files()
            ..addFile(ArchiveFile.symlink('dir/link', target));
          await expectLater(
            fetch(cache(total: 1 << 16), encode(archive)),
            throwsA(
              isA<XcrossError>().having(
                (e) => e.message,
                'message',
                contains('Unsafe archive link'),
              ),
            ),
            reason: target,
          );
        }
      });
    }
    test('copies count toward the extraction limits', () async {
      await expectLater(
        fetch(cache(count: 8), zip(framework())),
        throwsA(isA<XcrossError>()),
      );
    });
  });
  test('invalid archives and unsafe paths are rejected', () async {
    for (final bytes in [
      utf8.encode('plain'),
      gzip.encode([1, 2]),
      ZipEncoder().encode(files('../bad')),
      gzip.encode(TarEncoder().encode(files('/bad'))),
    ]) {
      await expectLater(fetch(cache(), bytes), throwsA(isA<XcrossError>()));
    }
  });
}
