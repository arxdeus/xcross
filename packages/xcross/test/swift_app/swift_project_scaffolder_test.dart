// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_discovery.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swift_app/scaffold/swift_project_scaffolder.dart';

void main() {
  late Directory root;
  late p.Context paths;
  late SwiftProjectScaffolder scaffolder;
  late SwiftProjectDiscovery discovery;

  setUp(() {
    root = Directory.systemTemp.createTempSync('swift-scaffolder-test-');
    final host = detectPlatformHost();
    paths = host.paths.context;
    scaffolder = SwiftProjectScaffolder(host.fileSystem, paths);
    discovery = SwiftProjectDiscovery(host.fileSystem, paths);
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('validates project names and derives Swift module identifier', () {
    for (final invalid in ['', '123App', '-bad', 'my app', 'my.app', 'a/b']) {
      expect(
        () => SwiftProjectScaffolder.validateName(invalid),
        throwsA(isA<XcrossError>()),
        reason: invalid,
      );
    }

    expect(SwiftProjectScaffolder.moduleIdentifier('MyApp'), 'MyApp');
    expect(
      SwiftProjectScaffolder.moduleIdentifier('my-cool_app'),
      'my_cool_app',
    );
    expect(SwiftProjectScaffolder.moduleIdentifier('_Private2'), '_Private2');
  });

  test(
    'scaffolds complete library SwiftUI project with SourceKit-LSP config',
    () async {
      final projectDir = p.join(root.path, 'my-swift-app');
      final result = await scaffolder.scaffold(
        SwiftScaffoldOptions(name: 'my-swift-app', targetDirectory: projectDir),
      );

      expect(result.packageName, 'my-swift-app');
      expect(result.moduleName, 'my_swift_app');
      expect(result.productName, 'my_swift_app');
      expect(result.bundleId, 'com.example.my_swift_app');
      expect(
        result.createdFiles,
        containsAll([
          'Package.swift',
          'xcross_project.yaml',
          'Sources/my_swift_app/my_swift_appApp.swift',
          'Sources/my_swift_app/ContentView.swift',
          '.gitignore',
          '.sourcekit-lsp/config.json',
        ]),
      );

      final packageSwift = File(
        p.join(projectDir, 'Package.swift'),
      ).readAsStringSync();
      expect(packageSwift, contains('// swift-tools-version: 6.0'));
      expect(packageSwift, contains('platforms: [.iOS(.v17)]'));
      expect(packageSwift, contains('.library('));
      expect(packageSwift, contains('name: "my_swift_app"'));
      expect(packageSwift, contains('.target('));

      final manifest = parseManifestFallback(packageSwift);
      expect(manifest.name, 'my-swift-app');
      expect(manifest.iosDeploymentTarget, '17.0');
      expect(manifest.libraryProducts.single.name, 'my_swift_app');

      final projectYamlText = File(
        p.join(projectDir, 'xcross_project.yaml'),
      ).readAsStringSync();
      final projectConfig = SwiftProjectConfig.parse(projectYamlText);
      expect(projectConfig.orgId, 'com.example');
      expect(projectConfig.product, 'my_swift_app');
      expect(projectConfig.skipLsp, isFalse);

      final appSwift = File(
        p.join(projectDir, 'Sources', 'my_swift_app', 'my_swift_appApp.swift'),
      ).readAsStringSync();
      expect(appSwift, contains('import SwiftUI'));
      expect(appSwift, contains('@main'));
      expect(appSwift, contains('struct my_swift_appApp: App'));

      final contentView = File(
        p.join(projectDir, 'Sources', 'my_swift_app', 'ContentView.swift'),
      ).readAsStringSync();
      expect(contentView, contains('import SwiftUI'));
      expect(contentView, contains('struct ContentView: View'));

      final gitignore = File(
        p.join(projectDir, '.gitignore'),
      ).readAsStringSync();
      expect(gitignore.trim().split('\n'), [
        '.build/',
        'build/',
        '.xcross/',
        '.DS_Store',
      ]);

      final lspJson =
          jsonDecode(
                File(
                  p.join(projectDir, '.sourcekit-lsp', 'config.json'),
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      expect(lspJson['swiftPM'], {'swiftSDK': 'arm64-apple-ios'});

      final discovered = discovery.discover(projectDir);
      expect(discovered.kind, SwiftProjectKind.swiftPackage);
      expect(discovered.product, 'my_swift_app');
      expect(discovered.bundleId, 'com.example.my_swift_app');
      expect(discovered.iosDeploymentTarget, '17.0');
    },
  );

  test(
    'supports executableProduct mode, explicit bundleId, and skipLsp',
    () async {
      final projectDir = p.join(root.path, 'ExecApp');
      final result = await scaffolder.scaffold(
        SwiftScaffoldOptions(
          name: 'ExecApp',
          targetDirectory: projectDir,
          bundleId: 'dev.xcross.ExecApp',
          executableProduct: true,
          skipLsp: true,
        ),
      );

      expect(result.bundleId, 'dev.xcross.ExecApp');
      final packageSwift = File(
        p.join(projectDir, 'Package.swift'),
      ).readAsStringSync();
      expect(packageSwift, contains('.executable('));
      expect(packageSwift, contains('.executableTarget('));

      final manifest = parseManifestFallback(packageSwift);
      expect(manifest.executableProducts.single.name, 'ExecApp');
      expect(manifest.executableTargets.single.name, 'ExecApp');

      final projectConfig = SwiftProjectConfig.parse(
        File(p.join(projectDir, 'xcross_project.yaml')).readAsStringSync(),
      );
      expect(projectConfig.orgId, isNull);
      expect(projectConfig.bundleId, 'dev.xcross.ExecApp');
      expect(projectConfig.product, 'ExecApp');
      expect(projectConfig.skipLsp, isTrue);

      expect(
        File(p.join(projectDir, '.sourcekit-lsp', 'config.json')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'supports configurable swiftSdk and triple in SourceKit-LSP config',
    () async {
      final projectDir = p.join(root.path, 'CustomSdkApp');
      await scaffolder.scaffold(
        SwiftScaffoldOptions(
          name: 'CustomSdkApp',
          targetDirectory: projectDir,
          swiftSdk: 'arm64-apple-ios-simulator',
          triple: 'arm64-apple-ios17.0-simulator',
        ),
      );

      final lspJson =
          jsonDecode(
                File(
                  p.join(projectDir, '.sourcekit-lsp', 'config.json'),
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      expect(lspJson['swiftPM'], {
        'swiftSDK': 'arm64-apple-ios-simulator',
        'triple': 'arm64-apple-ios17.0-simulator',
      });
    },
  );

  test('refuses non-empty target directory unless overwrite is true', () async {
    final projectDir = p.join(root.path, 'Existing');
    Directory(projectDir).createSync();

    // Empty existing directory succeeds.
    await scaffolder.scaffold(
      SwiftScaffoldOptions(name: 'Existing', targetDirectory: projectDir),
    );
    expect(File(p.join(projectDir, 'Package.swift')).existsSync(), isTrue);

    // Non-empty directory fails without overwrite: true.
    await expectLater(
      scaffolder.scaffold(
        SwiftScaffoldOptions(name: 'Existing', targetDirectory: projectDir),
      ),
      throwsA(
        isA<XcrossError>().having(
          (e) => e.message,
          'message',
          contains('non-empty directory'),
        ),
      ),
    );

    // Succeeds when overwrite: true.
    final overwritten = await scaffolder.scaffold(
      SwiftScaffoldOptions(
        name: 'Existing',
        targetDirectory: projectDir,
        overwrite: true,
      ),
    );
    expect(overwritten.packageName, 'Existing');
  });

  test(
    'quotes YAML string scalars in xcross_project.yaml and rejects invalid identifier dots',
    () async {
      for (final badId in ['.com.example', 'com.example.', 'com..example']) {
        await expectLater(
          scaffolder.scaffold(
            SwiftScaffoldOptions(
              name: 'DotTest',
              targetDirectory: p.join(root.path, 'bad-org'),
              orgId: badId,
            ),
          ),
          throwsA(isA<XcrossError>()),
          reason: 'orgId: $badId',
        );
        await expectLater(
          scaffolder.scaffold(
            SwiftScaffoldOptions(
              name: 'DotTest',
              targetDirectory: p.join(root.path, 'bad-bundle'),
              bundleId: badId,
            ),
          ),
          throwsA(isA<XcrossError>()),
          reason: 'bundleId: $badId',
        );
      }

      final projectDir = p.join(root.path, 'true');
      await scaffolder.scaffold(
        SwiftScaffoldOptions(
          name: 'true',
          targetDirectory: projectDir,
          orgId: 'null',
        ),
      );
      final projectYamlText = File(
        p.join(projectDir, 'xcross_project.yaml'),
      ).readAsStringSync();
      expect(projectYamlText, contains('org_id: "null"'));
      expect(projectYamlText, contains('product: "true"'));
      final parsed = SwiftProjectConfig.parse(projectYamlText);
      expect(parsed.orgId, 'null');
      expect(parsed.product, 'true');

      final yesBundleDir = p.join(root.path, 'yes');
      await scaffolder.scaffold(
        SwiftScaffoldOptions(
          name: 'yes',
          targetDirectory: yesBundleDir,
          bundleId: 'yes',
        ),
      );
      final yesConfig = SwiftProjectConfig.parse(
        File(p.join(yesBundleDir, 'xcross_project.yaml')).readAsStringSync(),
      );
      expect(yesConfig.bundleId, 'yes');
      expect(yesConfig.product, 'yes');
    },
  );
}
