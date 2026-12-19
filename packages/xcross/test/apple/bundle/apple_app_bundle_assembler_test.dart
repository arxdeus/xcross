// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/apple_app_bundle_assembler.dart';
import 'package:xcross/src/shared/apple/bundle/apple_bundle_embedder.dart';
import 'package:xcross/src/shared/apple/bundle/apple_extension_folders.dart';
import 'package:xcross/src/shared/apple/bundle/staged_directory_swap.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_contributor.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/swiftpm/product_embedder.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

import '../../host_operations_fixtures.dart';
import '../mach_o_linkedit_aligner_test.dart';
import '../support/linkable_macho_fixture.dart';
import '../support/native_test_file_system.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync(
      'xcross-apple-app-bundle-assembler-',
    );
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  String plistXml(Map<String, Object> entries) =>
      PropertyListSerialization.stringWithPropertyList(entries);

  test(
    'assembles .app, strips framework headers, aligns Mach-O, embeds entitlements, runs postAssemble, and swaps atomically',
    () async {
      final execSrc = p.join(root.path, 'built', 'Demo');
      final fwSrc = p.join(root.path, 'built', 'DynKit.framework');
      final extSrc = p.join(root.path, 'built', 'Share.appex');
      final appDest = p.join(root.path, 'out', 'Demo.app');

      Directory(p.join(fwSrc, 'Headers')).createSync(recursive: true);
      Directory(p.join(fwSrc, 'Modules')).createSync(recursive: true);
      Directory(p.dirname(execSrc)).createSync(recursive: true);
      Directory(extSrc).createSync(recursive: true);

      File(execSrc).writeAsBytesSync(linkableMachO());
      File(p.join(fwSrc, 'Headers', 'DynKit.h')).writeAsStringSync('// header');
      File(p.join(fwSrc, 'Info.plist')).writeAsStringSync(
        plistXml({
          'CFBundleExecutable': 'DynKit',
          'CFBundleIdentifier': 'com.example.dynkit',
        }),
      );
      File(p.join(fwSrc, 'DynKit')).writeAsBytesSync(
        buildMachO(indirectCount: 1, strings: [0, 97, 0, 0, 0]),
      );

      File(p.join(extSrc, 'Info.plist')).writeAsStringSync(
        plistXml({
          'CFBundleExecutable': 'Share',
          'CFBundleIdentifier': 'com.example.demo.share',
        }),
      );
      File(p.join(extSrc, 'Share')).writeAsBytesSync(linkableMachO());

      final events = <String>[];
      const fs = NativeTestFileSystem();
      final assembler = AppleAppBundleAssembler(
        fileSystem: fs,
        paths: p.context,
        copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
        log: fixtureLog(),
      );

      final out = await assembler.assemble(
        AppleBundleSpec(
          destinationAppPath: appDest,
          executableSourcePath: execSrc,
          executableName: 'Demo',
          sdkName: 'iphoneos18.5',
          dynamicFrameworks: [fwSrc],
          extensions: [
            AppleEmbeddedBundle(sourcePath: extSrc, bundleName: 'Share.appex'),
          ],
          embedSwiftBackDeployLibraries: false,
          embedsEntitlements: true,
          relativeEntitlements: const {
            '': {'aps-environment': 'production'},
            'PlugIns/Share.appex': {
              'com.apple.security.application-groups': [
                'group.com.example.demo',
              ],
            },
          },
          stageResourcesAndInfoPlist: (stagingDir) async {
            events.add('resources');
            File(p.join(stagingDir, 'Info.plist')).writeAsStringSync(
              plistXml({
                'CFBundleExecutable': 'Demo',
                'CFBundleIdentifier': 'com.example.demo',
              }),
            );
            return const {};
          },
          onEmbeddedEntitlement: (path) =>
              events.add('entitled:${p.basename(path)}'),
          postAssemble: (stagingDir) async {
            events.add('post:${File(p.join(stagingDir, 'Demo')).existsSync()}');
          },
        ),
      );

      expect(out, appDest);
      expect(events, [
        'resources',
        'entitled:Share',
        'entitled:Demo',
        'post:true',
      ]);
      expect(
        Directory(
          p.join(appDest, 'Frameworks', 'DynKit.framework', 'Headers'),
        ).existsSync(),
        isFalse,
      );
      expect(
        Directory(
          p.join(appDest, 'Frameworks', 'DynKit.framework', 'Modules'),
        ).existsSync(),
        isFalse,
      );
      expect(
        MachOCodeSignature.embeddedEntitlementsXml(
          File(p.join(appDest, 'Demo')).readAsBytesSync(),
        ),
        contains('aps-environment'),
      );
      expect(
        MachOCodeSignature.embeddedEntitlementsXml(
          File(
            p.join(appDest, 'PlugIns', 'Share.appex', 'Share'),
          ).readAsBytesSync(),
        ),
        contains('group.com.example.demo'),
      );
    },
  );

  test(
    'embeds an ExtensionKit extension in Extensions/ with its entitlements',
    () async {
      final execSrc = p.join(root.path, 'built', 'Demo');
      final shareSrc = p.join(root.path, 'built', 'Share.appex');
      final reportSrc = p.join(root.path, 'built', 'Report.appex');
      final appDest = p.join(root.path, 'out', 'Demo.app');
      Directory(p.dirname(execSrc)).createSync(recursive: true);
      File(execSrc).writeAsBytesSync(linkableMachO());
      for (final (dir, name) in [(shareSrc, 'Share'), (reportSrc, 'Report')]) {
        Directory(dir).createSync(recursive: true);
        File(p.join(dir, 'Info.plist')).writeAsStringSync(
          plistXml({
            'CFBundleExecutable': name,
            'CFBundleIdentifier': 'com.example.demo.${name.toLowerCase()}',
          }),
        );
        File(p.join(dir, name)).writeAsBytesSync(linkableMachO());
      }

      const fs = NativeTestFileSystem();
      final assembler = AppleAppBundleAssembler(
        fileSystem: fs,
        paths: p.context,
        copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
        log: fixtureLog(),
      );
      await assembler.assemble(
        AppleBundleSpec(
          destinationAppPath: appDest,
          executableSourcePath: execSrc,
          executableName: 'Demo',
          sdkName: 'iphoneos18.5',
          extensions: [
            AppleEmbeddedBundle(
              sourcePath: shareSrc,
              bundleName: 'Share.appex',
            ),
            AppleEmbeddedBundle(
              sourcePath: reportSrc,
              bundleName: 'Report.appex',
              folder: AppleExtensionFolders.forProductType(
                'com.apple.product-type.extensionkit-extension',
              ),
            ),
          ],
          embedSwiftBackDeployLibraries: false,
          embedsEntitlements: true,
          relativeEntitlements: const {
            'Extensions/Report.appex': {
              'com.apple.developer.family-controls': true,
            },
          },
          stageResourcesAndInfoPlist: (stagingDir) async {
            File(p.join(stagingDir, 'Info.plist')).writeAsStringSync(
              plistXml({
                'CFBundleExecutable': 'Demo',
                'CFBundleIdentifier': 'com.example.demo',
              }),
            );
            return const {};
          },
        ),
      );

      expect(
        Directory(p.join(appDest, 'PlugIns', 'Share.appex')).existsSync(),
        isTrue,
      );
      expect(
        Directory(p.join(appDest, 'Extensions', 'Report.appex')).existsSync(),
        isTrue,
      );
      expect(
        Directory(p.join(appDest, 'PlugIns', 'Report.appex')).existsSync(),
        isFalse,
      );
      expect(
        MachOCodeSignature.embeddedEntitlementsXml(
          File(
            p.join(appDest, 'Extensions', 'Report.appex', 'Report'),
          ).readAsBytesSync(),
        ),
        contains('com.apple.developer.family-controls'),
      );
    },
  );

  test(
    'failure during staging preserves previous .app and cleans staging dir',
    () async {
      final execSrc = p.join(root.path, 'built', 'Demo');
      final appDest = p.join(root.path, 'out', 'Demo.app');
      Directory(p.dirname(execSrc)).createSync(recursive: true);
      Directory(appDest).createSync(recursive: true);
      File(execSrc).writeAsStringSync('new-binary');
      File(p.join(appDest, 'Demo')).writeAsStringSync('previous-binary');

      const fs = NativeTestFileSystem();
      final assembler = AppleAppBundleAssembler(
        fileSystem: fs,
        paths: p.context,
        copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
        log: fixtureLog(),
        failurePolicy: SwapFailurePolicy.restoreBackup,
        retryDelays: const [],
      );

      await expectLater(
        assembler.assemble(
          AppleBundleSpec(
            destinationAppPath: appDest,
            executableSourcePath: execSrc,
            executableName: 'Demo',
            sdkName: 'iphonesimulator18.5',
            embedSwiftBackDeployLibraries: false,
            alignAllMachOs: false,
            postAssemble: (_) async => throw StateError('boom'),
          ),
        ),
        throwsStateError,
      );

      expect(
        File(p.join(appDest, 'Demo')).readAsStringSync(),
        'previous-binary',
      );
      expect(
        Directory(
          p.join(root.path, 'out'),
        ).listSync().map((e) => p.basename(e.path)),
        ['Demo.app'],
      );
    },
  );

  test(
    'SwiftPmProductEmbedder compiles processed .xcassets and .xcstrings while keeping .copy() verbatim',
    () async {
      final pkgSrc = p.join(root.path, 'pkg');
      final builtBundle = p.join(root.path, 'build', 'DemoKit.bundle');
      final destRoot = p.join(root.path, 'App.app');
      final processedCatalog = p.join(pkgSrc, 'Media.xcassets');
      final copiedCatalog = p.join(pkgSrc, 'Raw.xcassets');
      final processedStrings = p.join(pkgSrc, 'Localizable.xcstrings');
      final copiedStrings = p.join(pkgSrc, 'Verbatim.xcstrings');

      Directory(
        p.join(processedCatalog, 'Logo.imageset'),
      ).createSync(recursive: true);
      Directory(
        p.join(copiedCatalog, 'Raw.imageset'),
      ).createSync(recursive: true);
      Directory(builtBundle).createSync(recursive: true);
      Directory(destRoot).createSync(recursive: true);

      final png = img.encodePng(img.Image(width: 8, height: 8));
      File(p.join(processedCatalog, 'Contents.json')).writeAsStringSync(
        jsonEncode({
          'info': {'author': 'xcode', 'version': 1},
        }),
      );
      File(
        p.join(processedCatalog, 'Logo.imageset', 'logo.png'),
      ).writeAsBytesSync(png);
      File(
        p.join(processedCatalog, 'Logo.imageset', 'Contents.json'),
      ).writeAsStringSync(
        jsonEncode({
          'images': [
            {'filename': 'logo.png', 'idiom': 'universal', 'scale': '1x'},
          ],
          'info': {'author': 'xcode', 'version': 1},
        }),
      );

      File(
        p.join(copiedCatalog, 'Raw.imageset', 'raw.txt'),
      ).writeAsStringSync('raw');
      final xcstringsPayload = jsonEncode({
        'sourceLanguage': 'en',
        'version': '1.0',
        'strings': {
          'greeting': {
            'localizations': {
              'en': {
                'stringUnit': {'state': 'translated', 'value': 'Hi'},
              },
            },
          },
        },
      });
      File(processedStrings).writeAsStringSync(xcstringsPayload);
      File(copiedStrings).writeAsStringSync(xcstringsPayload);

      const fs = NativeTestFileSystem();
      final embedder = SwiftPmProductEmbedder(
        fs,
        p.context,
        copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
      );
      await embedder.copyResourceBundles(
        [
          SwiftPmResourceBundle(
            bundlePath: builtBundle,
            copyRules: const ['Raw.xcassets', 'Verbatim.xcstrings'],
            resources: [
              SwiftPmBundleResource(
                source: processedCatalog,
                relative: 'Media.xcassets',
              ),
              SwiftPmBundleResource(
                source: processedStrings,
                relative: 'Localizable.xcstrings',
              ),
              SwiftPmBundleResource(
                source: copiedCatalog,
                relative: 'Raw.xcassets',
              ),
              SwiftPmBundleResource(
                source: copiedStrings,
                relative: 'Verbatim.xcstrings',
              ),
            ],
          ),
        ],
        destRoot,
        log: fixtureLog(),
      );

      final outBundle = p.join(destRoot, 'DemoKit.bundle');
      expect(File(p.join(outBundle, 'Assets.car')).existsSync(), isTrue);
      expect(
        Directory(p.join(outBundle, 'Media.xcassets')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(outBundle, 'en.lproj', 'Localizable.strings')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(outBundle, 'Localizable.xcstrings')).existsSync(),
        isFalse,
      );
      // `.copy(...)` rules stay verbatim.
      expect(
        File(
          p.join(outBundle, 'Raw.xcassets', 'Raw.imageset', 'raw.txt'),
        ).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(outBundle, 'Verbatim.xcstrings')).existsSync(),
        isTrue,
      );
    },
  );

  test(
    'InfoPlistContext.normalizeObjCClassNames toggles module-prefix stripping',
    () {
      const fs = NativeTestFileSystem();
      final pipeline = InfoPlistPipeline(fileSystem: fs, paths: p.context);
      const source = {
        'UIApplicationSceneManifest': {
          'UISceneConfigurations': {
            'UIWindowSceneSessionRoleApplication': [
              {'UISceneDelegateClassName': 'MyApp.SceneDelegate'},
            ],
          },
        },
      };

      final normalized = pipeline.build(
        source: source,
        context: InfoPlistContext(
          bundleId: 'com.example.demo',
          minimumOsVersion: '16.0',
          expand: (v) => v,
        ),
        contributor: const TestNoopInfoPlistContributor(),
      );
      expect(
        ((normalized['UIApplicationSceneManifest']!
                as Map)['UISceneConfigurations']!
            as Map)['UIWindowSceneSessionRoleApplication'],
        [
          {'UISceneDelegateClassName': 'SceneDelegate'},
        ],
      );

      final preserved = pipeline.build(
        source: source,
        context: InfoPlistContext(
          bundleId: 'com.example.demo',
          minimumOsVersion: '16.0',
          normalizeObjCClassNames: false,
          expand: (v) => v,
        ),
        contributor: const TestNoopInfoPlistContributor(),
      );
      expect(
        ((preserved['UIApplicationSceneManifest']!
                as Map)['UISceneConfigurations']!
            as Map)['UIWindowSceneSessionRoleApplication'],
        [
          {'UISceneDelegateClassName': 'MyApp.SceneDelegate'},
        ],
      );
    },
  );
}

@internal
final class TestNoopInfoPlistContributor extends InfoPlistContributor {
  const TestNoopInfoPlistContributor();
}
