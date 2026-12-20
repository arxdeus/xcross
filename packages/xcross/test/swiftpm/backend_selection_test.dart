// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/swiftpm/backend_selection.dart';
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';

void main() {
  late Directory root;
  late ProjectSettings settings;
  setUp(() {
    root = Directory.systemTemp.createTempSync('swift-backend-');
    settings = ProjectSettings(
      fileSystem: detectPlatformHost().fileSystem,
      projectRoot: root.path,
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  SwiftPmBackend select([String? flag]) =>
      resolveSwiftBackend(settings: settings, overrideName: flag);

  test('defaults to Swift Build and keeps command overrides local', () {
    expect(select(), isA<SwiftBuildBackend>());
    expect(select('native-legacy').name, 'native');
    expect(select().name, 'swiftbuild');
    expect(root.listSync(), isEmpty);
  });

  test('reads the backend and Swift metadata from the same .yml', () {
    File(p.join(root.path, 'xcross_project.yml')).writeAsStringSync(
      'swift_backend: native-legacy\nswift:\n  product: Sample\n',
    );
    final reader = SwiftProjectConfigReader(settings.fileSystem, p.context);
    expect(reader.loadIfExists(root.path)?.product, 'Sample');
    expect(select(), isA<NativeSwiftPmBackend>());
    expect(select('swiftbuild'), isA<SwiftBuildBackend>());
    expect(select(), isA<NativeSwiftPmBackend>());
  });

  test('reads xcross.swift_backend in pubspec without a project file', () {
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync(
      'name: sample\nxcross:\n  swift_backend: native-legacy\n',
    );
    expect(select().name, 'native');
  });

  for (final invalid in ['native', 'unknown', '[swiftbuild]']) {
    test('rejects $invalid unless overridden on the command line', () {
      File(settings.path).writeAsStringSync('swift_backend: $invalid\n');
      expect(
        select,
        throwsA(
          isA<XcrossError>().having(
            (error) => error.toString(),
            'message',
            allOf(contains('xcross_project.yaml'), contains('swift_backend')),
          ),
        ),
      );
      expect(select('swiftbuild'), isA<SwiftBuildBackend>());
    });
  }
}
