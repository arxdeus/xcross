// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:darwin_sdk_kit/shared/tbd/tbd_bundle_patch.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/apple/windows_command_line_spiller.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/flutter/build/app_extension_builder.dart';
import 'package:xcross/src/shared/flutter/build/ios_app_extensions.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/extensions/app_extension_plist.dart';
import 'package:xcross/src/shared/flutter/extensions/app_extension_resources.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

import '../flutter_test_runtime.dart';

IosAppExtension _extension({
  String name = 'Share Extension',
  String? deploymentTarget,
  String bundleId = 'com.example.App.Share-Extension',
  List<String> sources = const [
    '/ios/Share Extension/ShareViewController.swift',
  ],
  List<String> resources = const [],
  List<String> appGroups = const [],
}) => IosAppExtension(
  name: name,
  bundleId: bundleId,
  infoPlistPath: null,
  sources: sources,
  resources: resources,
  entitlementsPath: null,
  swiftVersion: '5.0',
  deploymentTarget: deploymentTarget,
  appGroups: appGroups,
);

void main() {
  test(
    'compiles extension for ARM64 simulator with simulator linker platform',
    () {
      final args = AppExtensionBuilder.compileArguments(
        iosSdk: '/sim-sdk',
        resourceDir: '/swift',
        sources: ['/Extension.swift'],
        outputPath: '/Extension',
        deploymentTarget: const IosDeploymentTarget(
          '16.0',
          platform: SimulatorBuildPlatform(),
        ),
        flutterSlice: '/simulator',
        moduleCache: '/cache',
        ld64lld: '/ld64.lld',
        sdkVersion: '26.5',
        moduleName: 'Extension',
      );
      expect(
        args,
        containsAllInOrder(['-target', 'arm64-apple-ios16.0-simulator']),
      );
      expect(
        args,
        containsAllInOrder(['-platform_version', '-Xlinker', 'ios-simulator']),
      );
    },
  );

  group('compileArguments', () {
    List<String> argumentsWith({
      String? pluginsLibrary,
      String? pluginModulesDir,
      String moduleName = 'Share_Extension',
    }) => AppExtensionBuilder.compileArguments(
      iosSdk: '/sdk/iPhoneOS.sdk',
      resourceDir: '/sdk/toolchain/usr/lib/swift',
      sources: const ['/ios/Share Extension/ShareViewController.swift'],
      outputPath: '/out/Share Extension.appex/Share Extension',
      deploymentTarget: const IosDeploymentTarget(
        '15.0',
        platform: IPhoneBuildPlatform(),
      ),
      flutterSlice: '/engine/Flutter.xcframework/ios-arm64',
      moduleCache: '/out/.module-cache',
      moduleName: moduleName,
      ld64lld: '/usr/bin/ld64.lld',
      sdkVersion: '26.5',
      pluginsLibrary: pluginsLibrary,
      pluginModulesDir: pluginModulesDir,
    );

    test('names the Swift module after the target', () {
      // swiftc otherwise infers the module from the output file name and
      // falls back to `main` for `Share Extension`, so the real principal
      // class stops matching the one written into the Info.plist and iOS
      // shows a black screen instead of the share sheet.
      expect(
        argumentsWith(),
        containsAllInOrder(['-module-name', 'Share_Extension']),
      );
    });

    test('marks the binary as app-extension safe', () {
      final arguments = argumentsWith();

      expect(arguments, contains('-application-extension'));
      expect(
        arguments,
        containsAllInOrder(['-Xcc', '-fapplication-extension']),
      );
    });

    test('entry point is _NSExtensionMain, not main', () {
      expect(
        argumentsWith(),
        containsAllInOrder(['-e', '-Xlinker', '_NSExtensionMain']),
      );
    });

    test('rpath reaches the host app Frameworks two levels up', () {
      expect(
        argumentsWith(),
        containsAllInOrder([
          '-rpath',
          '-Xlinker',
          '@executable_path/../../Frameworks',
        ]),
      );
    });

    test('uses the Darwin SDK Swift resources, not the host toolchain', () {
      expect(
        argumentsWith(),
        containsAllInOrder(['-resource-dir', '/sdk/toolchain/usr/lib/swift']),
      );
    });

    test('links and imports the plugins library when present', () {
      final arguments = argumentsWith(
        pluginsLibrary: '/build/libFlutterPluginsGenerated.dylib',
        pluginModulesDir: '/build/Modules',
      );

      expect(arguments, containsAllInOrder(['-I', '/build/Modules']));
      expect(
        arguments,
        containsAllInOrder([
          '-Xlinker',
          '/build/libFlutterPluginsGenerated.dylib',
        ]),
      );
    });

    test('omits plugin flags for a project without plugins', () {
      final arguments = argumentsWith();

      expect(arguments, isNot(contains('-I')));
      expect(arguments.where((a) => a.endsWith('.dylib')), isEmpty);
    });

    test(
      'passes -arch and -platform_version explicitly for non-Apple clang',
      () {
        expect(
          argumentsWith(),
          containsAllInOrder([
            '-arch',
            '-Xlinker',
            'arm64',
            '-Xlinker',
            '-platform_version',
            '-Xlinker',
            'ios',
            '-Xlinker',
            '15.0',
            '-Xlinker',
            '26.5',
          ]),
        );
      },
    );
  });

  group('expandExtensionVars', () {
    test('substitutes the app group into CUSTOM_GROUP_ID', () {
      final xml = AppExtensionPlist.expandExtensionVars(
        r'<key>AppGroupId</key><string>$(CUSTOM_GROUP_ID)</string>',
        extension: _extension(appGroups: const ['group.com.example.Shared']),
      );

      expect(xml, contains('<string>group.com.example.Shared</string>'));
    });

    test('substitutes the bundle identifier', () {
      final xml = AppExtensionPlist.expandExtensionVars(
        r'<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>',
        extension: _extension(),
      );

      expect(xml, contains('com.example.App.Share-Extension'));
    });

    test('leaves CUSTOM_GROUP_ID alone when no app group is declared', () {
      const source = r'<string>$(CUSTOM_GROUP_ID)</string>';

      expect(
        AppExtensionPlist.expandExtensionVars(source, extension: _extension()),
        source,
      );
    });
  });

  group('replaceStoryboardWithPrincipalClass', () {
    test('swaps the storyboard for the module-qualified principal class', () {
      final xml = testExtensionResources().replaceStoryboardWithPrincipalClass(
        '<dict>\n'
        '\t\t<key>NSExtensionMainStoryboard</key>\n'
        '\t\t<string>MainInterface</string>\n'
        '</dict>',
        extension: _extension(),
      );

      expect(xml, isNot(contains('NSExtensionMainStoryboard')));
      expect(xml, contains('<key>NSExtensionPrincipalClass</key>'));
      expect(
        xml,
        contains('<string>Share_Extension.ShareViewController</string>'),
      );
    });

    test('leaves a plist that already names a principal class', () {
      const source =
          '<dict><key>NSExtensionPrincipalClass</key>'
          '<string>Custom.Controller</string></dict>';

      expect(
        testExtensionResources().replaceStoryboardWithPrincipalClass(
          source,
          extension: _extension(),
        ),
        source,
      );
    });

    test('keeps the storyboard key when no controller class can be found', () {
      const source =
          '<dict><key>NSExtensionMainStoryboard</key>'
          '<string>MainInterface</string></dict>';

      expect(
        testExtensionResources().replaceStoryboardWithPrincipalClass(
          source,
          extension: _extension(sources: const ['/ios/Helpers.swift']),
        ),
        source,
      );
    });
  });

  group('buildAll', () {
    test('skips a non-Swift extension instead of failing the app', () async {
      // An Objective-C extension target must not sink the whole app build.
      final built = await testExtensionBuilder().buildAll(
        projectRoot: '/project',
        extensions: [
          _extension(sources: const ['/ios/Share Extension/View.m']),
        ],
        deploymentTarget: const IosDeploymentTarget(
          '15.0',
          platform: IPhoneBuildPlatform(),
        ),
        outputDir: '/out',
        flutterXcframework: '/engine/Flutter.xcframework',
        versions: IosBundleVersions.fallback,
      );

      expect(built, isEmpty);
    });

    test('does nothing for a project with no extensions', () async {
      expect(
        await testExtensionBuilder().buildAll(
          projectRoot: '/project',
          extensions: const [],
          deploymentTarget: const IosDeploymentTarget(
            '15.0',
            platform: IPhoneBuildPlatform(),
          ),
          outputDir: '/out',
          flutterXcframework: '/engine/Flutter.xcframework',
          versions: IosBundleVersions.fallback,
        ),
        isEmpty,
      );
    });

    test(
      testOn: '!windows',
      'spills swiftc arguments and isolates widget pod products by target',
      () async {
        final temp = Directory.systemTemp.createTempSync('xcross_appex_spill_');
        addTearDown(() => temp.deleteSync(recursive: true));

        final configRoot = Directory(p.join(temp.path, 'config'))..createSync();
        final sdkBundle = Directory(
          p.join(
            configRoot.path,
            'xcross',
            'swift-sdks',
            'xcross-darwin.artifactbundle',
          ),
        )..createSync(recursive: true);
        for (final name in ['info.json', 'swift-sdk.json', 'toolset.json']) {
          File(p.join(sdkBundle.path, name)).writeAsStringSync('{}');
        }
        File(
          p.join(sdkBundle.path, TbdBundlePatch.stampName),
        ).writeAsStringSync('ok');
        Directory(
          p.join(
            sdkBundle.path,
            'Developer',
            'Platforms',
            'iPhoneOS.platform',
            'Developer',
            'SDKs',
            'iPhoneOS18.5.sdk',
            'System',
            'Library',
            'Frameworks',
          ),
        ).createSync(recursive: true);
        for (final root in ['Toolchains', 'Runtimes']) {
          File(
              p.joinAll([
                sdkBundle.path,
                'Developer',
                root,
                'XcodeDefault.xctoolchain',
                'usr',
                if (root == 'Toolchains') ...[
                  'lib',
                  'swift',
                  'iphoneos',
                ] else
                  'bin',
                'layouts-arm64.yaml',
              ]),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('layout: ok\n');
        }

        final projectRoot = Directory(p.join(temp.path, 'project'))
          ..createSync();
        final extSource =
            File(
                p.join(
                  projectRoot.path,
                  'ios',
                  'Share Extension',
                  'ShareViewController.swift',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsStringSync(
                'import UIKit\nclass ShareViewController: UIViewController {}\n',
              );
        final xcframework = Directory(p.join(temp.path, 'Flutter.xcframework'));
        Directory(
          p.join(xcframework.path, 'ios-arm64', 'Flutter.framework'),
        ).createSync(recursive: true);
        final outDir = p.join(temp.path, 'out');

        final probeRuntime = testIPhoneRuntime(
          environment: {'XDG_CONFIG_HOME': configRoot.path},
        );
        final spiller = WindowsCommandLineSpiller.forFileSystem(
          fileSystem: probeRuntime.host.fileSystem,
          paths: probeRuntime.host.paths.context,
          threshold: 64,
        );
        final runtime = testIPhoneRuntime(
          environment: {'XDG_CONFIG_HOME': configRoot.path},
          commandLineSpiller: spiller,
        );
        final resources = AppExtensionResources(
          fileSystem: runtime.host.fileSystem,
          log: runtime.runner.log,
        );
        final recorded = <List<String>>[];
        final builder = AppExtensionBuilder.withSeams(
          runtime,
          resources,
          locateSwiftc: () async => '/bin/swiftc',
          resolveLd64Lld: () async => '/bin/ld64.lld',
          runChecked: (executable, arguments, {required label}) async {
            recorded.add(arguments);
            final name = recorded.length == 1
                ? 'DartNativeWidgets'
                : 'Share Extension';
            File(p.join(outDir, '$name.appex', name))
              ..createSync(recursive: true)
              ..writeAsStringSync('binary');
          },
        );

        final built = await builder.buildAll(
          projectRoot: projectRoot.path,
          extensions: [
            _extension(
              name: 'DartNativeWidgets',
              deploymentTarget: '16.1',
              sources: [extSource.path],
            ),
            _extension(sources: [extSource.path]),
          ],
          buildExtensionPods: (target, version) async {
            if (target == 'Share Extension') return null;
            expect(target, 'DartNativeWidgets');
            expect(version, '16.1');
            return const PodProducts(
              modulesDir: '/widget/modules',
              moduleMaps: ['/widget/Widget.modulemap'],
              headerPaths: ['/widget/headers'],
              frameworkPaths: ['/widget/frameworks'],
              libraries: ['/widget/libWidget.a'],
              linkFlags: ['-framework', 'ActivityKit'],
            );
          },
          deploymentTarget: const IosDeploymentTarget(
            '15.0',
            platform: IPhoneBuildPlatform(),
          ),
          outputDir: outDir,
          flutterXcframework: xcframework.path,
          versions: IosBundleVersions.fallback,
        );

        expect(built, hasLength(2));
        expect(recorded, hasLength(2));
        String response(List<String> args) {
          final rspArg = args.singleWhere((arg) => arg.startsWith('@'));
          return File(rspArg.substring(1)).readAsStringSync();
        }

        final widget = response(recorded.first);
        final share = response(recorded.last);
        expect(share, contains('-application-extension'));
        expect(share, isNot(contains('/widget/')));
        expect(share, isNot(contains('ActivityKit')));
        for (final input in [
          '-application-extension',
          '/widget/modules',
          '-fmodule-map-file=/widget/Widget.modulemap',
          '-I/widget/headers',
          '/widget/frameworks',
          '/widget/libWidget.a',
          'ActivityKit',
        ]) {
          expect(widget, contains(input));
        }
        expect(
          File(
            p.join(built.first.bundlePath, 'DartNativeWidgets'),
          ).existsSync(),
          isTrue,
        );
        expect(
          File(p.join(built.first.bundlePath, 'Info.plist')).readAsStringSync(),
          contains('16.1'),
        );
      },
    );
  });

  group('AppExtensionPlist.setAppGroups', () {
    test(
      testOn: '!windows',
      'round-trips app groups through a built appex Info.plist',
      () async {
        final xml = AppExtensionPlist.setAppGroups('<dict>\n</dict>', const [
          'group.com.example.Shared',
          'group.com.example.Other',
        ]);

        final dir = await Directory.systemTemp.createTemp(
          'xcross_appex_groups-',
        );
        addTearDown(() => dir.delete(recursive: true));
        await File(p.join(dir.path, 'Info.plist')).writeAsString(xml);

        // The sign/install stage recovers the groups without the Xcode project.
        expect(
          AppExtensionEntitlements(
            fileSystem: testIPhoneRuntime().host.fileSystem,
            paths: testIPhoneRuntime().host.paths,
          ).appGroupsOf(dir.path),
          ['group.com.example.Shared', 'group.com.example.Other'],
        );
      },
    );

    test('leaves the plist untouched when there are no groups', () {
      const source = '<dict>\n</dict>';

      expect(AppExtensionPlist.setAppGroups(source, const []), source);
    });

    test('replaces a previous group list instead of appending', () {
      final once = AppExtensionPlist.setAppGroups('<dict>\n</dict>', const [
        'group.old',
      ]);
      final twice = AppExtensionPlist.setAppGroups(once, const ['group.new']);

      expect(twice, isNot(contains('group.old')));
      expect(twice, contains('group.new'));
    });
  });

  group('AppExtensionPlist.forceKeys', () {
    String forced(String xml) => AppExtensionPlist.forceKeys(
      xml,
      bundleId: 'com.example.App.Share-Extension',
      executableName: 'Share Extension',
      bundleName: 'Share Extension',
      minimumOsVersion: '15.0',
      versions: const IosBundleVersions(
        shortVersion: '2.4.1',
        bundleVersion: '37',
      ),
    );

    test('sets the identity keys installd validates', () {
      final xml = forced('<dict>\n</dict>');

      expect(xml, contains('<string>com.example.App.Share-Extension</string>'));
      expect(xml, contains('<key>CFBundleExecutable</key>'));
      // installd rejects an appex with no display name.
      expect(xml, contains('<key>CFBundleDisplayName</key>'));
      expect(xml, contains('<string>XPC!</string>'));
      expect(xml, contains('<key>MinimumOSVersion</key>'));
    });

    test('versions match the host app instead of being hardcoded', () {
      // iOS refuses an extension whose versions differ from its host app's.
      final xml = forced('<dict>\n</dict>');

      expect(xml, contains('<string>2.4.1</string>'));
      expect(xml, contains('<string>37</string>'));
      expect(xml, isNot(contains('<string>1.0.0</string>')));
    });

    test('overwrites an existing value instead of duplicating the key', () {
      final xml = forced(
        '<dict><key>CFBundleIdentifier</key><string>stale</string></dict>',
      );

      expect(xml, isNot(contains('stale')));
      expect(RegExp('<key>CFBundleIdentifier</key>').allMatches(xml).length, 1);
    });
  });

  group('copyResources', () {
    late Directory tmp;
    late Directory bundle;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('xcross_copy_resources-');
      bundle = Directory(p.join(tmp.path, 'Share Extension.appex'));
      await bundle.create(recursive: true);
    });

    tearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });

    Future<String> writeResource(String relative, String contents) async {
      final file = File(p.join(tmp.path, 'src', relative));
      await file.parent.create(recursive: true);
      await file.writeAsString(contents);
      return file.path;
    }

    test(
      testOn: '!windows',
      'keeps localized resources inside their .lproj directory',
      () async {
        final english = await writeResource(
          p.join('en.lproj', 'Localizable.strings'),
          '"key" = "english";',
        );
        final german = await writeResource(
          p.join('de.lproj', 'Localizable.strings'),
          '"key" = "german";',
        );

        await testExtensionResources().copyResources(
          extension: _extension(resources: [english, german]),
          bundleDir: bundle.path,
        );

        // Flattening onto the bundle root would make one language overwrite the
        // other, and iOS would find no localization at all.
        expect(
          File(
            p.join(bundle.path, 'en.lproj', 'Localizable.strings'),
          ).readAsStringSync(),
          '"key" = "english";',
        );
        expect(
          File(
            p.join(bundle.path, 'de.lproj', 'Localizable.strings'),
          ).readAsStringSync(),
          '"key" = "german";',
        );
      },
    );

    test(
      testOn: '!windows',
      'copies unlocalized resources to the bundle root',
      () async {
        final resource = await writeResource('config.json', '{}');

        await testExtensionResources().copyResources(
          extension: _extension(resources: [resource]),
          bundleDir: bundle.path,
        );

        expect(File(p.join(bundle.path, 'config.json')).existsSync(), isTrue);
      },
    );

    test(
      testOn: '!windows',
      'places a compiled storyboard next to its localization',
      () async {
        final storyboard = await writeResource(
          p.join('Base.lproj', 'MainInterface.storyboard'),
          '<document/>',
        );
        final compiled = Directory(
          p.join(p.dirname(storyboard), 'MainInterface.storyboardc'),
        );
        await compiled.create(recursive: true);
        await File(
          p.join(compiled.path, 'Info.plist'),
        ).writeAsString('<plist/>');

        await testExtensionResources().copyResources(
          extension: _extension(resources: [storyboard]),
          bundleDir: bundle.path,
        );

        expect(
          File(
            p.join(
              bundle.path,
              'Base.lproj',
              'MainInterface.storyboardc',
              'Info.plist',
            ),
          ).existsSync(),
          isTrue,
        );
      },
    );

    test(
      testOn: '!windows',
      'skips an uncompiled storyboard rather than shipping it',
      () async {
        final storyboard = await writeResource(
          'MainInterface.storyboard',
          '<document/>',
        );

        await testExtensionResources().copyResources(
          extension: _extension(resources: [storyboard]),
          bundleDir: bundle.path,
        );

        expect(
          File(p.join(bundle.path, 'MainInterface.storyboard')).existsSync(),
          isFalse,
        );
      },
    );
  });
}

@internal
AppExtensionResources testExtensionResources() {
  final runtime = testIPhoneRuntime();
  return AppExtensionResources(
    fileSystem: runtime.host.fileSystem,
    log: runtime.runner.log,
  );
}

@internal
AppExtensionBuilder testExtensionBuilder() {
  final runtime = testIPhoneRuntime();
  return AppExtensionBuilder(
    runtime,
    AppExtensionResources(
      fileSystem: runtime.host.fileSystem,
      log: runtime.runner.log,
    ),
  );
}
