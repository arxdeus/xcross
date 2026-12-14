// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/cocoapods/prepare_plugins.dart';
import 'package:xcross/src/shared/flutter/project/ios_deployment_target_resolver.dart';
import 'package:xcross/src/shared/flutter/swiftpm/flutter_staging.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';

import '../../swiftpm/swiftpm_test_context.dart';

void main() {
  final runtime = testSwiftPmRuntime();
  final fs = runtime.host.fileSystem;
  final staging = FlutterSwiftPmStaging(runtime, runtime.flutterPolicy);
  test('local subspec resources follow the original plugin identity', () async {
    final dir = await Directory.systemTemp.createTemp('local plugins ');
    addTearDown(() => dir.delete(recursive: true));
    void write(String name, String file, String text) {
      File(p.join(dir.path, name, 'ios', file))
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    }

    write(
      'consumer',
      'consumer.podspec.json',
      '''
      {"name":"consumer",
      "source_files":"Consumer.m","dependencies":{"Native/Extra":["~> 1.0"]}}''',
    );
    write('consumer', 'Consumer.m', '');
    write('provider', 'provider.podspec.json', '''
      {"name":"Native","version":"1.1",
      "default_subspecs":["Core"],"subspecs":[{"name":"Core","source_files":"Core.m"},
      {"name":"Extra","resources":"extra.txt"}]}''');
    write('provider', 'Core.m', '');
    write('provider', 'extra.txt', 'extra');
    final prepared = await preparePlugins(
      createHttpClient: http.Client.new,
      plugins: [
        for (final name in ['consumer', 'provider'])
          IosPlugin(
            name: name,
            fileSystem: fs,
            packageRoot: p.join(dir.path, name),
          ),
      ],
      projectRoot: dir.path,
      workspace: SwiftPmWorkspace.forProject(
        dir.path,
        environment: {'XCROSS_CACHE_DIR': dir.path},
        policy: runtime.flutterPolicy,
      ),
      fileSystem: fs,
    );
    expect(prepared.plugins.map((plugin) => plugin.name), [
      'consumer',
      'provider',
    ]);
    expect(prepared.resources.resources.single.relative, 'extra.txt');
    expect(
      File(prepared.plugins.first.swiftPackageManifest).readAsStringSync(),
      contains('.product(name: "provider", package: "provider")'),
    );
  });
  test(
    'shared Darwin pod, dual-published plugin and native dependency build together',
    () async {
      final directory = await Directory.systemTemp.createTemp('mixed plugins ');
      addTearDown(() => directory.delete(recursive: true));
      final root = directory.path;
      final workspace = SwiftPmWorkspace.forProject(
        root,
        environment: {'XCROSS_CACHE_DIR': root},
        policy: runtime.flutterPolicy,
      );
      File write(String relative, String contents) =>
          File(p.joinAll([root, ...relative.split('/')]))
            ..createSync(recursive: true)
            ..writeAsStringSync(contents);
      write(
        '.flutter-plugins-dependencies',
        jsonEncode({
          'plugins': {
            'ios': [
              {
                'name': 'legacy',
                'path': 'legacy',
                'shared_darwin_source': true,
              },
              {'name': 'dual', 'path': 'dual'},
            ],
          },
        }),
      );
      for (final name in ['legacy', 'dual']) {
        write(
          '$name/pubspec.yaml',
          'flutter: {plugin: {platforms: {ios: {pluginClass: ${name}Plugin}}}}',
        );
      }
      write('dual/ios/dual/Package.swift', 'let package = Package()');
      write('dual/ios/dual.podspec', 'invalid, must not be evaluated');
      write('legacy/darwin/legacy.podspec', 'invalid, prefer resolved JSON');
      write(
        'legacy/darwin/legacy.podspec.json',
        jsonEncode({
          'name': 'legacy',
          'module_name': 'NativeModule',
          'platforms': {'ios': '15.2'},
          'source_files': 'Classes/**/*.swift',
          'resources': 'Resources/a.txt',
          'resource_bundles': {
            'Named': ['Resources/b.txt'],
          },
          'dependencies': <String, List<String>>{
            'Flutter': [],
            'dual': [],
            'Helper': [],
          },
        }),
      );
      write(
        'legacy/darwin/Classes/Plugin.swift',
        '@available(iOS 16, *)\npublic class legacyPlugin {}',
      );
      write('legacy/darwin/Resources/a.txt', 'a');
      write('legacy/darwin/Resources/b.txt', 'b');
      write(
        'ios/Pods/Helper/Helper.podspec.json',
        '{"name":"Helper","source_files":"*.m"}',
      );
      final source = write(
        'ios/Pods/Helper/Native.m',
        'int helper() { return 1; }',
      );
      final framework = Directory(p.join(root, 'Flutter.xcframework'))
        ..createSync();
      final target = IosDeploymentTargetResolver(
        fs,
        p.context,
      ).resolve(root, platform: const IPhoneBuildPlatform());
      expect(target.version, '15.2');
      Future<PreparedPlugins> prepare() => preparePlugins(
        createHttpClient: http.Client.new,
        plugins: PluginDiscovery(fs).discoverSync(root),
        projectRoot: root,
        workspace: workspace,
        fileSystem: fs,
      );
      final prepared = await prepare();
      expect(prepared.plugins.map((p) => p.name), ['legacy', 'dual', 'Helper']);
      final legacy = prepared.plugins.first;
      expect(p.isWithin(workspace.root, legacy.swiftPackageManifest), isTrue);
      expect(
        File(legacy.swiftPackageManifest).readAsStringSync(),
        contains('.product(name: "Helper", package: "Helper")'),
      );
      expect(prepared.plugins[1].generatedPackage, isNull);
      final registrant = staging.manifest.registrantSource(prepared.plugins);
      expect(registrant, contains('import NativeModule\nimport dual'));
      expect(registrant, contains('if #available(iOS 16, *)'));
      expect(registrant, isNot(contains('import Helper')));
      const result = SwiftPmBuildResult(
        libraryPath: 'plugins.a',
        dylibPaths: [],
        modulesDir: null,
        staticLinkArguments: ['-ObjC'],
      );
      final merged = prepared.withResources(result);
      expect(merged.staticLinkArguments, ['-ObjC']);
      expect(merged.podResources.single.relative, 'a.txt');
      expect(
        p.basename(merged.resourceBundles.single.bundlePath),
        'Named.bundle',
      );
      Future<String> fingerprint() async {
        final inputs = await prepare();
        final digest = await staging.discovery.incrementalBuildFingerprint(
          plugins: inputs.plugins,
          flutterXcframework: framework.path,
          deploymentTarget: target,
          verbose: false,
          toolchainIdentity: 'test',
          sdkIdentity: 'test',
        );
        return digest;
      }

      final first = await fingerprint();
      expect(await fingerprint(), first);
      source.writeAsStringSync('int helper() { return 2; }');
      expect(await fingerprint(), isNot(first));
    },
  );
}
