// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/update/posix_update_policy.dart';
import 'package:xcross/src/host/windows/update/windows_update_policy.dart';
import 'package:xcross/src/shared/update/internal/file_swap.dart';
import 'package:xcross/src/shared/update/update_host_policy.dart';

import '../host_operations_fixtures.dart';
import 'file_swap_fixtures.dart';

void main() {
  final host = LinuxHost();
  final cleaner = StaleBackupCleaner(
    fileSystem: host.fileSystem,
    paths: host.paths.context,
  );
  late Directory root;
  late Directory staged;
  late Directory installed;

  File stagedFile(String name, String contents) =>
      File(p.join(staged.path, name))..writeAsStringSync(contents);

  String target(String name) => p.join(installed.path, name);

  setUp(() {
    root = Directory.systemTemp.createTempSync('file-swap-test-');
    staged = Directory(p.join(root.path, 'staged'))..createSync();
    installed = Directory(p.join(root.path, 'installed'))..createSync();
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test(
    'concrete POSIX operations map both source and destination namespaces',
    () async {
      final mapped = FixtureMappedFileSystem(root);
      Directory(mapped.physical('/logical')).createSync(recursive: true);
      Directory(mapped.physical('/stage')).createSync(recursive: true);
      File(mapped.physical('/logical/xcross')).writeAsStringSync('old');
      File(mapped.physical('/stage/xcross')).writeAsStringSync('new');
      File(mapped.physical('/stage/added')).writeAsStringSync('added');
      final host = LinuxHost(fileSystem: mapped);
      final swap = FileSwap(
        log: fixtureLog(),
        operations: PosixFileSwapOperations(host),
      );
      await swap.replace(source: '/stage/xcross', target: '/logical/xcross');
      await swap.replace(source: '/stage/added', target: '/logical/added');
      expect(
        File(mapped.physical('/logical/xcross')).readAsStringSync(),
        'new',
      );
      expect(swap.entries.first.backup, isNotNull);
      await swap.rollback();
      expect(
        File(mapped.physical('/logical/xcross')).readAsStringSync(),
        'old',
      );
      expect(File(mapped.physical('/logical/added')).existsSync(), isFalse);
    },
  );

  test(
    'remapped existing files and new files rollback in reverse transaction order',
    () async {
      final mapped = FixtureRemappedOperations(root);
      mapped.file('/logical/first').writeAsStringSync('old first');
      mapped.file('/logical/second').writeAsStringSync('old second');
      mapped.file('/stage/first').writeAsStringSync('new first');
      mapped.file('/stage/second').writeAsStringSync('new second');
      mapped.file('/stage/added').writeAsStringSync('new added');
      final swap = FileSwap(log: fixtureLog(), operations: mapped);
      await swap.replace(source: '/stage/first', target: '/logical/first');
      await swap.replace(source: '/stage/second', target: '/logical/second');
      await swap.replace(source: '/stage/added', target: '/logical/added');
      expect(
        swap.entries.take(2).every((entry) => entry.backup != null),
        isTrue,
      );
      expect(swap.entries.last.backup, isNull);
      mapped.moves.clear();
      await swap.rollback();
      expect(mapped.file('/logical/first').readAsStringSync(), 'old first');
      expect(mapped.file('/logical/second').readAsStringSync(), 'old second');
      expect(mapped.file('/logical/added').existsSync(), isFalse);
      expect(
        mapped.moves
            .where(
              (entry) =>
                  entry.endsWith('-> /logical/first') ||
                  entry.endsWith('-> /logical/second'),
            )
            .toList(),
        [contains('-> /logical/second'), contains('-> /logical/first')],
      );
    },
  );

  test(
    'remapped promotion failure restores backup without recording replacement',
    () async {
      final mapped = FixtureRemappedOperations(root, failPromotion: true);
      mapped.file('/logical/first').writeAsStringSync('old');
      mapped.file('/stage/first').writeAsStringSync('new');
      final swap = FileSwap(log: fixtureLog(), operations: mapped);
      await expectLater(
        swap.replace(source: '/stage/first', target: '/logical/first'),
        throwsA(isA<FileSystemException>()),
      );
      expect(mapped.file('/logical/first').readAsStringSync(), 'old');
      expect(swap.entries, isEmpty);
      expect(
        mapped
            .file('/logical/.first${FileSwap.incomingMarker}$pid')
            .existsSync(),
        isFalse,
      );
    },
  );

  test(
    testOn: '!windows',

    'mapped Windows backups remain for deferred cleanup after verification',
    () async {
      File(target('xcross.exe')).writeAsStringSync('old');
      stagedFile('xcross.exe', 'new');
      final operations = FixtureMappedWindowsOperations(LinuxHost());
      final swap = FileSwap(log: fixtureLog(), operations: operations);
      await swap.replace(
        source: p.join(staged.path, 'xcross.exe'),
        target: target('xcross.exe'),
      );
      final backup = swap.entries.single.backup!;
      await swap.discardBackups();
      expect(File(backup).readAsStringSync(), 'old');
      expect(File(target('xcross.exe')).readAsStringSync(), 'new');
      File(
        backup,
      ).setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
      cleaner.sweep([installed.path]);
      expect(File(backup).existsSync(), isFalse);
    },
  );

  test(
    testOn: '!windows',
    'replaces an existing file and parks the previous one',
    () async {
      File(target('xcross')).writeAsStringSync('old');
      stagedFile('xcross', 'new');

      final swap = FileSwap(
        log: fixtureLog(),
        operations: PosixFileSwapOperations(LinuxHost()),
      );
      await swap.replace(
        source: p.join(staged.path, 'xcross'),
        target: target('xcross'),
      );

      expect(File(target('xcross')).readAsStringSync(), 'new');
      expect(swap.entries, hasLength(1));
      expect(swap.entries.single.backup, isNotNull);
      expect(File(swap.entries.single.backup!).readAsStringSync(), 'old');
    },
  );

  test(
    testOn: '!windows',
    'installs a file that was not there before',
    () async {
      stagedFile('libnew.so', 'fresh');

      final swap = FileSwap(
        log: fixtureLog(),
        operations: PosixFileSwapOperations(LinuxHost()),
      );
      await swap.replace(
        source: p.join(staged.path, 'libnew.so'),
        target: target('libnew.so'),
      );

      expect(File(target('libnew.so')).readAsStringSync(), 'fresh');
      expect(swap.entries.single.backup, isNull);
    },
  );

  test(
    testOn: '!windows',
    'rollback restores every replaced file, newest first',
    () async {
      File(target('xcross')).writeAsStringSync('old-bin');
      File(target('libx.so')).writeAsStringSync('old-lib');
      stagedFile('xcross', 'new-bin');
      stagedFile('libx.so', 'new-lib');

      final swap = FileSwap(
        log: fixtureLog(),
        operations: PosixFileSwapOperations(LinuxHost()),
      );
      await swap.replace(
        source: p.join(staged.path, 'xcross'),
        target: target('xcross'),
      );
      await swap.replace(
        source: p.join(staged.path, 'libx.so'),
        target: target('libx.so'),
      );
      expect(File(target('xcross')).readAsStringSync(), 'new-bin');

      await swap.rollback();

      expect(File(target('xcross')).readAsStringSync(), 'old-bin');
      expect(File(target('libx.so')).readAsStringSync(), 'old-lib');
      expect(swap.entries, isEmpty);
    },
  );

  test(
    testOn: '!windows',
    'rollback keeps the replacement when its backup is missing',
    () async {
      File(target('xcross')).writeAsStringSync('old');
      stagedFile('xcross', 'new');

      final swap = FileSwap(
        log: fixtureLog(),
        operations: PosixFileSwapOperations(LinuxHost()),
      );
      await swap.replace(
        source: p.join(staged.path, 'xcross'),
        target: target('xcross'),
      );
      File(swap.entries.single.backup!).deleteSync();

      await swap.rollback();

      expect(File(target('xcross')).readAsStringSync(), 'new');
    },
  );

  test(
    testOn: '!windows',
    'a successful swap leaves only the installed files behind',
    () async {
      File(target('xcross')).writeAsStringSync('old');
      stagedFile('xcross', 'new');

      final swap = FileSwap(
        log: fixtureLog(),
        operations: PosixFileSwapOperations(LinuxHost()),
      );
      await swap.replace(
        source: p.join(staged.path, 'xcross'),
        target: target('xcross'),
      );
      await swap.discardBackups();

      expect(installed.listSync().map((e) => p.basename(e.path)), [
        'xcross',
      ], reason: 'no .new- or .old- leftovers');
    },
  );

  test(
    testOn: '!windows',
    'rollback removes a file the update newly added',
    () async {
      stagedFile('libnew.so', 'fresh');

      final swap = FileSwap(
        log: fixtureLog(),
        operations: PosixFileSwapOperations(LinuxHost()),
      );
      await swap.replace(
        source: p.join(staged.path, 'libnew.so'),
        target: target('libnew.so'),
      );
      await swap.rollback();

      expect(File(target('libnew.so')).existsSync(), isFalse);
      expect(installed.listSync(), isEmpty);
    },
  );

  test('a failed replace leaves no staged file behind', () async {
    // A directory where the incoming file wants to be makes the rename fail
    // after the copy has already landed.
    stagedFile('xcross', 'new');
    Directory(target('xcross')).createSync();

    final swap = FileSwap(
      log: fixtureLog(),
      operations: PosixFileSwapOperations(LinuxHost()),
    );
    await expectLater(
      swap.replace(
        source: p.join(staged.path, 'xcross'),
        target: target('xcross'),
      ),
      throwsA(isA<Object>()),
    );

    expect(
      installed
          .listSync()
          .map((e) => p.basename(e.path))
          .where((n) => n.contains(FileSwap.incomingMarker)),
      isEmpty,
    );
  });

  test(
    testOn: '!windows',
    'sweepStaleBackups collects what a previous run could not',
    () {
      final stale = File(
        p.join(installed.path, '.xcross${FileSwap.backupMarker}999'),
      )..writeAsStringSync('stale');
      stale.setLastModifiedSync(
        DateTime.now().subtract(const Duration(hours: 2)),
      );
      File(target('xcross')).writeAsStringSync('current');

      cleaner.sweep([installed.path]);

      expect(installed.listSync().map((e) => p.basename(e.path)), ['xcross']);
    },
  );

  // A backup this young may belong to an update running right now in another
  // process, whose rollback still needs it.
  test('sweepStaleBackups spares a freshly parked backup', () {
    File(
      p.join(installed.path, '.xcross${FileSwap.backupMarker}999'),
    ).writeAsStringSync('in flight');

    cleaner.sweep([installed.path]);

    expect(installed.listSync(), hasLength(1));
  });

  // A bare `contains('.old-')` test would delete unrelated files that happen
  // to sit in a shared /usr/local/lib.
  test('sweepStaleBackups spares unrelated files', () {
    final bystanders = [
      'libfoo.so.old-2024',
      'backup.old-copy',
      'xcross',
      '.hidden',
    ];
    for (final name in bystanders) {
      final file = File(p.join(installed.path, name))
        ..writeAsStringSync('keep');
      file.setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 30)),
      );
    }

    cleaner.sweep([installed.path]);

    expect(
      installed.listSync().map((e) => p.basename(e.path)).toSet(),
      bystanders.toSet(),
    );
  });

  test('sweepStaleBackups ignores a directory that does not exist', () {
    cleaner.sweep([p.join(root.path, 'missing')]);
  });
}

@internal
final class FixtureMappedWindowsOperations implements FileSwapOperations {
  FixtureMappedWindowsOperations(PlatformHostInterface host)
    : delegate = WindowsFileSwapOperations(host);
  final WindowsFileSwapOperations delegate;
  @override
  Future<bool> exists(String path) => delegate.exists(path);
  @override
  Future<void> copy(String source, String target) =>
      delegate.copy(source, target);
  @override
  Future<void> move(String source, String target) =>
      delegate.move(source, target);
  @override
  Future<void> delete(String path) async {
    if (path.contains(FileSwap.backupMarker)) {
      throw FileSystemException('mapped fixture', path);
    }
    await delegate.delete(path);
  }
}
