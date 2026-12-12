// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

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
      File(ctx.join(root, 'xtool.yml')).writeAsStringSync('version: 1\n');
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
}
