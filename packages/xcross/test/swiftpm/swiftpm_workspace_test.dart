// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';

import 'swiftpm_test_context.dart';

final _swiftPmRuntime = testSwiftPmRuntime();

final _simulatorRuntime = testSimulatorSwiftPmRuntime();

void main() {
  late Directory temp;
  test(
    'isolates simulator build workspace and binary artifacts from device',
    () {
      final environment = {'XCROSS_CACHE_DIR': p.join(temp.path, 'cache')};
      final device = SwiftPmWorkspace.forProject(
        temp.path,
        environment: environment,
        policy: _swiftPmRuntime.targetPolicy,
      );
      final simulator = SwiftPmWorkspace.forProject(
        temp.path,
        environment: environment,

        policy: _simulatorRuntime.targetPolicy,
      );
      expect(simulator.root, isNot(device.root));
      expect(simulator.binaryArtifactStore, isNot(device.binaryArtifactStore));
      expect(simulator.packages, isNot(device.packages));
      expect(simulator.scratch, isNot(device.scratch));
      expect(
        SwiftPmWorkspace.forProject(
          temp.path,
          environment: environment,

          policy: _simulatorRuntime.targetPolicy,
        ).root,
        simulator.root,
      );
    },
  );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('xcross_swiftpm_workspace-');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  test('deletes only products named after xcross', () async {
    final workspace = SwiftPmWorkspace.forProject(
      temp.path,
      environment: {'XCROSS_CACHE_DIR': p.join(temp.path, 'cache')},
      policy: _swiftPmRuntime.targetPolicy,
    );
    await workspace.deleteRetiredProducts();
    final products = p.join(
      workspace.scratch,
      'out',
      'Products',
      'Release-iphoneos',
    );
    final stale = File(p.join(products, 'libXcrossXcodeDeps.dylib'))
      ..createSync(recursive: true);
    final kept = File(p.join(products, 'libKit.dylib'))..createSync();
    final legacy = Directory(
      p.join(
        workspace.scratch,
        'arm64-apple-ios',
        'debug',
        'XcrossHostPackages.framework',
      ),
    )..createSync(recursive: true);

    await workspace.deleteRetiredProducts();

    expect(stale.existsSync(), isFalse);
    expect(legacy.existsSync(), isFalse);
    expect(kept.existsSync(), isTrue);
  });

  test('uses a stable project key', () {
    final first = SwiftPmWorkspace.forProject(
      temp.path,
      environment: {'XCROSS_CACHE_DIR': p.join(temp.path, 'cache')},
      policy: _swiftPmRuntime.targetPolicy,
    );
    final second = SwiftPmWorkspace.forProject(
      p.join(temp.path, '.'),
      environment: {'XCROSS_CACHE_DIR': p.join(temp.path, 'cache')},
      policy: _swiftPmRuntime.targetPolicy,
    );

    expect(second.root, first.root);
    expect(p.basename(first.root), hasLength(16));
  });

  test('resolves a relative project against the host current directory', () {
    final environment = {'XCROSS_CACHE_DIR': p.join(temp.path, 'cache')};
    final policy = testSwiftPmRuntime(
      environment: environment,
      currentDirectory: '/xcross-host-cwd',
    ).targetPolicy;

    final relative = SwiftPmWorkspace.forProject(
      'proj',
      environment: environment,
      policy: policy,
    );
    final absolute = SwiftPmWorkspace.forProject(
      '/xcross-host-cwd/proj',
      environment: environment,
      policy: policy,
    );

    expect(relative.root, absolute.root);
  }, testOn: '!windows');

  test('uses different keys for different projects', () {
    final firstProject = Directory(p.join(temp.path, 'first'))..createSync();
    final secondProject = Directory(p.join(temp.path, 'second'))..createSync();
    final environment = {'XCROSS_CACHE_DIR': p.join(temp.path, 'cache')};

    final first = SwiftPmWorkspace.forProject(
      firstProject.path,
      environment: environment,
      policy: _swiftPmRuntime.targetPolicy,
    );
    final second = SwiftPmWorkspace.forProject(
      secondProject.path,
      environment: environment,
      policy: _swiftPmRuntime.targetPolicy,
    );

    expect(second.root, isNot(first.root));
  });

  test('honors XCROSS_CACHE_DIR', () {
    final cache = p.join(temp.path, 'custom-cache');
    final workspace = SwiftPmWorkspace.forProject(
      temp.path,
      environment: {'XCROSS_CACHE_DIR': cache},
      policy: _swiftPmRuntime.targetPolicy,
    );

    expect(workspace.cacheRoot, cache);
    expect(p.isWithin(cache, workspace.root), isTrue);
    expect(
      workspace.binaryArtifactStore,
      p.join(cache, 'swiftpm', 'binary-artifacts-v1'),
    );
    expect(
      workspace.binaryArtifactFallback,
      p.join(workspace.root, 'binary-artifacts'),
    );
    expect(workspace.packages, p.join(workspace.root, 'plugins'));
    expect(workspace.scratch, p.join(workspace.root, 'scratch'));
  });

  test('uses LOCALAPPDATA on Windows', () {
    final localAppData = p.join(temp.path, 'local');
    final workspace = SwiftPmWorkspace.forProject(
      temp.path,
      environment: {'LOCALAPPDATA': localAppData},

      policy: testWindowsSwiftPmRuntime(
        environment: {'LOCALAPPDATA': localAppData},
      ).targetPolicy,
    );

    expect(p.isWithin(p.join(localAppData, 'xcross'), workspace.root), isTrue);
  });

  test('uses XDG_CACHE_HOME on POSIX', () {
    final xdg = p.join(temp.path, 'xdg');
    final workspace = SwiftPmWorkspace.forProject(
      temp.path,
      environment: {'XDG_CACHE_HOME': xdg},

      policy: testSwiftPmRuntime(
        environment: {'XDG_CACHE_HOME': xdg},
      ).targetPolicy,
    );

    expect(p.isWithin(p.join(xdg, 'xcross'), workspace.root), isTrue);
  });

  test('falls back to the home cache on POSIX', () {
    final home = p.join(temp.path, 'home');
    final workspace = SwiftPmWorkspace.forProject(
      temp.path,
      environment: {'HOME': home},

      policy: testSwiftPmRuntime(environment: {'HOME': home}).targetPolicy,
    );

    expect(
      p.isWithin(p.join(home, '.cache', 'xcross'), workspace.root),
      isTrue,
    );
  });
}
