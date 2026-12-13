// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_watch_session.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  test(
    'SwiftSourceWatcher tracks Swift/ObjC/C/headers/configs/resources and ignores build artifacts',
    () {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'WatchedApp');
      Directory(ctx.join(root, 'Sources')).createSync(recursive: true);
      Directory(ctx.join(root, '.build')).createSync(recursive: true);
      Directory(ctx.join(root, 'build')).createSync(recursive: true);
      Directory(ctx.join(root, '.git')).createSync(recursive: true);

      final swiftFile = File(ctx.join(root, 'Sources', 'App.swift'))
        ..writeAsStringSync('v1');
      final objcFile = File(ctx.join(root, 'Sources', 'Bridge.m'))
        ..writeAsStringSync('v1');
      final hdrFile = File(ctx.join(root, 'Sources', 'Bridge.h'))
        ..writeAsStringSync('v1');
      final manifestFile = File(ctx.join(root, 'Package.swift'))
        ..writeAsStringSync('v1');
      final pbxFile = File(ctx.join(root, 'App.xcodeproj', 'project.pbxproj'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('v1');
      File(
        ctx.join(root, 'xcross_project.yaml'),
      ).writeAsStringSync('swift:\n  product: Demo\n');
      File(
        ctx.join(root, '.build', 'ignored.swift'),
      ).writeAsStringSync('ignored');
      File(
        ctx.join(root, 'build', 'ignored.plist'),
      ).writeAsStringSync('ignored');
      File(ctx.join(root, '.git', 'HEAD')).writeAsStringSync('ref');

      final watcher = SwiftSourceWatcher(
        root,
        fileSystem: harness.host.fileSystem,
        paths: ctx,
      );
      expect(
        watcher.sourceFiles(),
        containsAll([
          ctx.normalize(swiftFile.path),
          ctx.normalize(objcFile.path),
          ctx.normalize(hdrFile.path),
          ctx.normalize(manifestFile.path),
          ctx.normalize(pbxFile.path),
        ]),
      );
      expect(watcher.sourceFiles().join('\n'), isNot(contains('ignored')));

      watcher.snapshot();
      expect(watcher.changedFiles(), isEmpty);

      swiftFile.writeAsStringSync('v2');
      final added = File(ctx.join(root, 'Sources', 'Config.xcconfig'))
        ..writeAsStringSync('X = 1');
      objcFile.deleteSync();

      final changed = watcher.changedFiles();
      expect(
        changed,
        unorderedEquals([
          ctx.normalize(swiftFile.path),
          ctx.normalize(added.path),
          ctx.normalize(objcFile.path),
        ]),
      );

      watcher.invalidate([swiftFile.path]);
      expect(watcher.changedFiles(), [ctx.normalize(swiftFile.path)]);
    },
  );

  test(
    'SwiftWatchSession rebuilds on edit, leaves app running on no-change or error, and relaunches cleanly',
    () async {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'WatchSessionApp');
      Directory(ctx.join(root, 'Sources')).createSync(recursive: true);
      final src = File(ctx.join(root, 'Sources', 'Main.swift'))
        ..writeAsStringSync('v1');

      final watcher = SwiftSourceWatcher(
        root,
        fileSystem: harness.host.fileSystem,
        paths: ctx,
      );

      var rebuildCount = 0;
      var failNextRebuild = false;
      final launchedPaths = <String>[];

      final session = SwiftWatchSession(
        watcher: watcher,
        log: harness.log,
        rebuild: () async {
          rebuildCount++;
          if (failNextRebuild) {
            failNextRebuild = false;
            throw StateError('compile error');
          }
          return PackResult(
            outputPath: ctx.join(root, 'App_$rebuildCount.app'),
            bundleId: 'com.acme.watch',
            projectRoot: root,
          );
        },
        runSession: ({required pack, required onRestartRequested}) async {
          launchedPaths.add(pack.outputPath);
          if (launchedPaths.length == 1) {
            // 1) Restart requested without edits -> no rebuild.
            expect(await onRestartRequested(), isFalse);
            // 2) Edit triggers failed rebuild -> stays running (false) and invalidates.
            src.writeAsStringSync('v2-broken');
            failNextRebuild = true;
            expect(await onRestartRequested(), isFalse);
            // 3) Retry without another edit succeeds because invalidate marked it dirty.
            expect(await onRestartRequested(), isTrue);
          }
        },
      );

      await session.run(
        PackResult(
          outputPath: ctx.join(root, 'App_0.app'),
          bundleId: 'com.acme.watch',
          projectRoot: root,
        ),
      );

      expect(rebuildCount, 2);
      expect(launchedPaths, [
        ctx.join(root, 'App_0.app'),
        ctx.join(root, 'App_2.app'),
      ]);
    },
  );

  test(
    'skips directory symlinks, broken links, .xcross and Pods case-insensitively, and ignores FileSystemException',
    () {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'watch-edge-cases');
      final externalDir = ctx.join(harness.rootDir.path, 'watch-outside');
      Directory(ctx.join(root, 'Sources')).createSync(recursive: true);
      Directory(ctx.join(root, 'PODS')).createSync(recursive: true);
      Directory(ctx.join(root, '.XCROSS')).createSync(recursive: true);
      Directory(ctx.join(root, 'DeniedDir')).createSync(recursive: true);
      Directory(externalDir).createSync(recursive: true);

      final appSwift = File(ctx.join(root, 'Sources', 'App.swift'))
        ..writeAsStringSync('v1');
      final upperSwift = File(ctx.join(root, 'Sources', 'Helper.SWIFT'))
        ..writeAsStringSync('v1');
      File(ctx.join(root, 'PODS', 'Pod.swift')).writeAsStringSync('ignored');
      File(ctx.join(root, '.XCROSS', 'Gen.swift')).writeAsStringSync('ignored');
      File(ctx.join(externalDir, 'Ext.swift')).writeAsStringSync('external');
      final unreadableFile = File(ctx.join(root, 'Sources', 'Unreadable.swift'))
        ..writeAsStringSync('cant-read');

      // Real directory symlink, self-referencing/cyclic link, broken link,
      // and a path whose typeSync statSync throws FileSystemException.
      Link(ctx.join(root, 'Sources', 'LinkedDir')).createSync(externalDir);
      Link(
        ctx.join(root, 'Sources', 'BrokenLink.swift'),
      ).createSync(ctx.join(root, 'Sources', 'Missing.swift'));
      Link(
        ctx.join(root, 'Sources', 'CycleA'),
      ).createSync(ctx.join(root, 'Sources', 'CycleB'));
      Link(
        ctx.join(root, 'Sources', 'CycleB'),
      ).createSync(ctx.join(root, 'Sources', 'CycleA'));
      final statFailFile = File(ctx.join(root, 'Sources', 'StatFail.swift'))
        ..writeAsStringSync('stat-fail');

      final faultyFs = FaultyWatchFileSystem(
        delegate: harness.host.fileSystem,
        deniedDirPath: ctx.join(root, 'DeniedDir'),
        deniedFilePath: unreadableFile.path,
        statDeniedFilePath: statFailFile.path,
      );

      final watcher = SwiftSourceWatcher(
        root,
        fileSystem: faultyFs,
        paths: ctx,
      );
      watcher.snapshot();

      // Edits in skipped dirs & symlinked external files trigger nothing.
      File(ctx.join(root, 'PODS', 'Pod.swift')).writeAsStringSync('ignored-v2');
      File(
        ctx.join(root, '.XCROSS', 'Gen.swift'),
      ).writeAsStringSync('ignored-v2');
      File(ctx.join(externalDir, 'Ext.swift')).writeAsStringSync('external-v2');
      expect(watcher.changedFiles(), isEmpty);

      // Edits to valid watched files trigger exact paths; dot-segment
      // invalidation matches canonicalized map key cleanly.
      appSwift.writeAsStringSync('v2');
      upperSwift.writeAsStringSync('v2');
      final changes = watcher.changedFiles();
      expect(changes, unorderedEquals([appSwift.path, upperSwift.path]));

      watcher.invalidate([
        ctx.join(root, 'Sources', '.', '..', 'Sources', 'App.swift'),
      ]);
      expect(watcher.changedFiles(), [appSwift.path]);
    },
  );
}

@internal
final class FaultyWatchFileSystem implements HostFileSystemInterface {
  FaultyWatchFileSystem({
    required this.delegate,
    required this.deniedDirPath,
    required this.deniedFilePath,
    required this.statDeniedFilePath,
  });

  final HostFileSystemInterface delegate;
  final String deniedDirPath;
  final String deniedFilePath;
  final String statDeniedFilePath;

  @override
  File file(String path) {
    if (path == deniedFilePath) {
      return FaultyWatchFile(delegate.file(path), failOnRead: true);
    }
    if (path == statDeniedFilePath) {
      return FaultyWatchFile(delegate.file(path), failOnStat: true);
    }
    return delegate.file(path);
  }

  @override
  Directory directory(String path) => path == deniedDirPath
      ? FaultyWatchDirectory(delegate.directory(path))
      : delegate.directory(path);

  @override
  Link link(String path) => delegate.link(path);

  @override
  void makeExecutable(String path) => delegate.makeExecutable(path);

  @override
  void setPermissions(String path, int mode) =>
      delegate.setPermissions(path, mode);

  @override
  Future<void> createArchiveLink(String destination, String target) =>
      delegate.createArchiveLink(destination, target);
}

@internal
final class FaultyWatchDirectory implements Directory {
  FaultyWatchDirectory(this._inner);

  final Directory _inner;

  @override
  String get path => _inner.path;

  @override
  bool existsSync() => _inner.existsSync();

  @override
  FileStat statSync() => _inner.statSync();

  @override
  String resolveSymbolicLinksSync() => _inner.resolveSymbolicLinksSync();

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => throw FileSystemException('permission denied', _inner.path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class FaultyWatchFile implements File {
  FaultyWatchFile(
    this._inner, {
    this.failOnRead = false,
    this.failOnStat = false,
  });

  final File _inner;
  final bool failOnRead;
  final bool failOnStat;

  @override
  String get path => _inner.path;

  @override
  bool existsSync() => _inner.existsSync();

  @override
  FileStat statSync() {
    if (failOnStat) {
      throw FileSystemException('stat permission denied', _inner.path);
    }
    return _inner.statSync();
  }

  @override
  Uint8List readAsBytesSync() {
    if (failOnRead) {
      throw FileSystemException('file disappeared', _inner.path);
    }
    return _inner.readAsBytesSync();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
