// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/staged_directory_swap.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

import '../support/native_test_file_system.dart';

void main() {
  StagedDirectorySwap swapper({
    DirectoryRenamer? rename,
    SwapFailurePolicy failurePolicy = SwapFailurePolicy.copyFallback,
    List<Duration> retryDelays = const [Duration.zero, Duration.zero],
  }) => StagedDirectorySwap(
    fileSystem: const NativeTestFileSystem(),
    paths: p.context,
    copier: RecursiveDirectoryCopier(
      fileSystem: const NativeTestFileSystem(),
      paths: p.context,
    ),
    rename: rename,
    retryDelays: retryDelays,
    failurePolicy: failurePolicy,
  );

  late Directory root;
  late String dest;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('xcross_swap-');
    dest = p.join(root.path, 'out', 'Runner.app');
  });
  tearDown(() => root.delete(recursive: true));

  Future<Directory> stageWith(StagedDirectorySwap swap, String content) async {
    final staging = await swap.createStaging(dest);
    expect(p.basename(staging.path), 'Runner.app');
    expect(p.dirname(p.dirname(staging.path)), p.dirname(dest));
    await staging.create();
    await File(p.join(staging.path, 'Info.plist')).writeAsString(content);
    return staging;
  }

  List<String> siblings() => Directory(
    p.dirname(dest),
  ).listSync().map((e) => p.basename(e.path)).toList()..sort();

  for (final replace in [true, false]) {
    group(replace ? 'replace symbols' : 'remove stale symbols', () {
      late String symbols;
      late DirectoryCompanion companion;
      File marker(String path) => File(p.join(path, 'Info.plist'));

      setUp(() async {
        symbols = '$dest.dSYM';
        companion = DirectoryCompanion(
          source: replace ? p.join(root.path, 'new.dSYM') : null,
          destination: symbols,
        );
        for (final path in [dest, symbols]) {
          await Directory(path).create(recursive: true);
          await marker(path).writeAsString('old');
        }
        if (companion.source case final source?) {
          await Directory(source).create();
          await marker(source).writeAsString('new');
        }
      });

      for (final failApp in [false, true]) {
        test(
          '${failApp ? "app" : "symbol"} failure retains previous pair',
          () async {
            final swap = swapper(
              retryDelays: const [],
              rename: (source, target) {
                if (failApp
                    ? source.path.contains('.staging-')
                    : source.path == (companion.source ?? symbols)) {
                  throw const FileSystemException('locked');
                }
                return source.rename(target);
              },
            );
            await expectLater(
              swap.swap(
                await stageWith(swap, 'new'),
                dest,
                companion: companion,
              ),
              throwsA(isA<FileSystemException>()),
            );
            expect(marker(dest).readAsStringSync(), 'old');
            expect(marker(symbols).readAsStringSync(), 'old');
            if (companion.source case final source?) {
              expect(marker(source).readAsStringSync(), 'new');
            }
            expect(siblings(), ['Runner.app', 'Runner.app.dSYM']);
          },
        );
      }

      test('success cleans staging and backups', () async {
        final swap = swapper();
        await swap.swap(
          await stageWith(swap, 'new'),
          dest,
          companion: companion,
        );
        expect(marker(dest).readAsStringSync(), 'new');
        if (replace) expect(marker(symbols).readAsStringSync(), 'new');
        expect(siblings(), ['Runner.app', if (replace) 'Runner.app.dSYM']);
      });
    });
  }

  test('destination missing: staging is renamed into place', () async {
    final swap = swapper();
    await swap.swap(await stageWith(swap, 'new'), dest);
    expect(File(p.join(dest, 'Info.plist')).readAsStringSync(), 'new');
    expect(siblings(), ['Runner.app']);
  });

  test('destination exists: it is replaced, old contents gone', () async {
    await Directory(dest).create(recursive: true);
    await File(p.join(dest, 'stale.txt')).writeAsString('x');
    final swap = swapper();
    await swap.swap(await stageWith(swap, 'new'), dest);
    expect(File(p.join(dest, 'stale.txt')).existsSync(), isFalse);
    expect(File(p.join(dest, 'Info.plist')).readAsStringSync(), 'new');
    expect(siblings(), ['Runner.app']);
  });

  test(
    'stale staging and backup dirs from a crashed run are removed',
    () async {
      final out = p.dirname(dest);
      await Directory(
        p.join(out, '.Runner.app.staging-dead'),
      ).create(recursive: true);
      await Directory(
        p.join(out, '.Runner.app.old-dead'),
      ).create(recursive: true);
      await Directory(
        p.join(out, '.Other.app.staging-keep'),
      ).create(recursive: true);
      final swap = swapper();
      await swap.swap(await stageWith(swap, 'new'), dest);
      expect(siblings(), ['.Other.app.staging-keep', 'Runner.app']);
    },
  );

  test('rename retries, then succeeds', () async {
    var calls = 0;
    final swap = swapper(
      rename: (source, target) async {
        if (++calls == 1) throw const FileSystemException('locked');
        await source.rename(target);
      },
    );
    await swap.swap(await stageWith(swap, 'new'), dest);
    expect(calls, 2);
    expect(siblings(), ['Runner.app']);
  });

  test('persistent rename failure falls back to copy and delete', () async {
    await Directory(dest).create(recursive: true);
    await File(p.join(dest, 'stale.txt')).writeAsString('x');
    final swap = swapper(
      rename: (_, _) async => throw const FileSystemException('locked'),
    );
    await swap.swap(await stageWith(swap, 'new'), dest);
    expect(File(p.join(dest, 'stale.txt')).existsSync(), isFalse);
    expect(File(p.join(dest, 'Info.plist')).readAsStringSync(), 'new');
    expect(siblings(), ['Runner.app']);
  });

  test('discard removes the staging container', () async {
    final swap = swapper();
    await swap.discard(await stageWith(swap, 'new'));
    expect(siblings(), isEmpty);
  });

  test('an absent optional companion preserves copy fallback', () async {
    final swap = swapper(
      rename: (_, _) async => throw const FileSystemException('locked'),
    );
    await swap.swap(
      await stageWith(swap, 'new'),
      dest,
      companion: DirectoryCompanion(source: null, destination: '$dest.dSYM'),
    );
    expect(File(p.join(dest, 'Info.plist')).readAsStringSync(), 'new');
    expect(siblings(), ['Runner.app']);
  });

  test(
    'restoreBackup policy restores previous destination on install rename failure',
    () async {
      await Directory(dest).create(recursive: true);
      await File(p.join(dest, 'Info.plist')).writeAsString('old');
      var failedInstall = false;
      final swap = swapper(
        failurePolicy: SwapFailurePolicy.restoreBackup,
        retryDelays: const [],
        rename: (source, newPath) {
          if (!failedInstall && newPath == dest && source.path != dest) {
            failedInstall = true;
            throw const FileSystemException('install failed');
          }
          return source.rename(newPath);
        },
      );
      await expectLater(
        swap.swap(await stageWith(swap, 'new'), dest),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(p.join(dest, 'Info.plist')).readAsStringSync(), 'old');
      expect(siblings(), ['Runner.app']);
    },
  );

  test(
    'restoreBackup policy preserves backup container and throws XcrossError if restore fails',
    () async {
      await Directory(dest).create(recursive: true);
      await File(p.join(dest, 'Info.plist')).writeAsString('old');
      var installFailed = false;
      final swap = swapper(
        failurePolicy: SwapFailurePolicy.restoreBackup,
        retryDelays: const [],
        rename: (source, newPath) {
          if (newPath == dest && source.path != dest) {
            if (!installFailed) {
              installFailed = true;
              throw const FileSystemException('install failed');
            }
            throw const FileSystemException('restore failed');
          }
          return source.rename(newPath);
        },
      );
      await expectLater(
        swap.swap(await stageWith(swap, 'new'), dest),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            allOf(contains('restore failed'), contains('.backup-')),
          ),
        ),
      );
      final remaining = siblings();
      expect(remaining, hasLength(1));
      expect(remaining.single, contains('.backup-'));
      expect(
        File(
          p.join(p.dirname(dest), remaining.single, 'Runner.app', 'Info.plist'),
        ).readAsStringSync(),
        'old',
      );
    },
  );
}
