// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/apple_resource_stager.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/cocoapods/pod_resources.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_resources.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/product_embedder.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

import '../../support/test_file_system.dart';

void main() {
  const fs = IoFileSystem(longPathPrefix: true);
  late String root;
  late String app;
  final stager = AppleResourceStager(fileSystem: fs, paths: p.context);
  void put(String path) {
    File(p.joinAll([root, ...path.split('/')]))
      ..createSync(recursive: true)
      ..writeAsStringSync(path);
  }

  PodResources plan(PodSpec spec) =>
      podResources(fs, [(spec: spec, root: root)]);
  final fails = throwsA(isA<FlutterBuildError>());
  setUp(() {
    root = Directory.systemTemp.createTempSync('pod resource ').path;
    app = p.join(root, 'Runner.app');
    Directory(app).createSync();
  });
  tearDown(() => Directory(root).deleteSync(recursive: true));

  test(
    'embeds exact pod bundle names and stages loose resources alongside app files',
    () async {
      put('Assets/PrivacyInfo.xcprivacy');
      put('Assets/Ignore.xcprivacy');
      put('Assets/en.lproj/Pod.strings');
      put('Assets/Images.bundle/a.png');
      put('Assets/Icons.xcassets/Contents.json');
      put('Runner.app/en.lproj/App.strings');
      final result = plan(
        const PodSpec(
          name: 'Example',
          resourceBundles: {
            'Exact-Privacy': ['Assets/*.xcprivacy'],
          },
          excludeFiles: ['Assets/Ignore.xcprivacy'],
          resources: [
            'Assets/**/*.strings',
            'Assets/*.bundle',
            'Assets/*.xcassets',
          ],
        ),
      );
      expect(
        result.bundles.single.resources!.single.relative,
        'PrivacyInfo.xcprivacy',
      );
      final embedder = SwiftPmProductEmbedder(
        fs,
        p.context,
        copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
      );
      await embedder.copyResourceBundles(
        result.bundles,
        app,
        infoPlist: (_, _) => 'generated',
      );
      expect(
        File(
          p.join(app, 'Exact-Privacy.bundle', 'PrivacyInfo.xcprivacy'),
        ).readAsStringSync(),
        'Assets/PrivacyInfo.xcprivacy',
      );
      expect(
        File(
          p.join(app, 'Exact-Privacy.bundle', 'Info.plist'),
        ).readAsStringSync(),
        'generated',
      );
      final merged = withPodCatalogs(
        const StagedIosResources(
          assetCatalogs: ['App.xcassets'],
          appIconName: 'AppIcon',
        ),
        result.resources,
      );
      expect(merged.assetCatalogs, [
        'App.xcassets',
        p.join(root, 'Assets', 'Icons.xcassets'),
      ]);
      expect(merged.appIconName, 'AppIcon');
      await stagePodResources(
        stager,
        app,
        result.resources,
        '13.0',
        collisionError: FlutterBuildError.new,
      );
      expect(
        File(p.join(app, 'en.lproj', 'Pod.strings')).readAsStringSync(),
        'Assets/en.lproj/Pod.strings',
      );
      expect(File(p.join(app, 'en.lproj', 'App.strings')).existsSync(), isTrue);
      expect(File(p.join(app, 'Images.bundle', 'a.png')).existsSync(), isTrue);
      expect(Directory(p.join(app, 'Icons.xcassets')).existsSync(), isFalse);
    },
  );
  test('rejects invalid bundle paths and reserved destinations', () {
    for (final name in ['', '..', '../Foo', r'A\B', 'C:bad']) {
      expect(
        () => plan(PodSpec(name: 'A', resourceBundles: {name: const []})),
        fails,
      );
    }
    for (final name in [
      'Runner',
      'INFO.plist',
      'Frameworks',
      '_CodeSignature',
    ]) {
      put('Assets/$name');
      expect(
        () => plan(PodSpec(name: 'A', resources: ['Assets/$name'])),
        fails,
      );
    }
  });
  test('does not follow links inside matched resource directories', () {
    put('private.txt');
    put('Assets/Data.bundle/public.txt');
    Link(
      p.join(root, 'Assets', 'Data.bundle', 'link'),
    ).createSync(p.join(root, 'private.txt'));
    expect(
      () => plan(const PodSpec(name: 'A', resources: ['Assets/Data.bundle'])),
      fails,
    );
  }, skip: Platform.isWindows);
  test('rejects duplicate loose names and bundle collisions', () {
    put('A/foo.txt');
    put('B/Foo.txt');
    put('A/data.bundle/foo');
    expect(
      () => plan(const PodSpec(name: 'A', resources: ['A/*.txt', 'B/*.txt'])),
      fails,
    );
    expect(
      () => plan(
        const PodSpec(
          name: 'A',
          resources: ['A/data.bundle'],
          resourceBundles: {'Data': []},
        ),
      ),
      fails,
    );
  });
  test(
    'does not replace existing app resources even with different casing',
    () async {
      put('Runner.app/File.txt');
      put('A/file.txt');
      final result = plan(const PodSpec(name: 'A', resources: ['A/file.txt']));
      await expectLater(
        stagePodResources(
          stager,
          app,
          result.resources,
          '13.0',
          collisionError: FlutterBuildError.new,
        ),
        fails,
      );
      expect(
        File(p.join(app, 'File.txt')).readAsStringSync(),
        'Runner.app/File.txt',
      );
    },
  );
}
