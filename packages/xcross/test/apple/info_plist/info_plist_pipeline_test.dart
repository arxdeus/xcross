// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/asset_catalog/app_icon_stager.dart';
import 'package:xcross/src/shared/apple/bundle/bundle_pkg_info.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_contributor.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/info_plist/vm_service_discovery.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../support/native_test_file_system.dart';

@internal
final class PlainContributor extends InfoPlistContributor {
  const PlainContributor();
}

@internal
final class VmServiceContributor extends InfoPlistContributor {
  const VmServiceContributor();
  @override
  void merge(InfoPlistDict plist, InfoPlistContext context) =>
      VmServiceDiscovery.merge(plist);
}

final _pipeline = InfoPlistPipeline(
  fileSystem: const NativeTestFileSystem(),
  paths: p.context,
);

InfoPlistContext _context({
  Map<String, String> settings = const {},
  List<int>? deviceFamilies,
  bool forceVersions = false,
  ScenePolicy? scene = const ScenePolicy.insertRole(
    delegateClass: 'SceneDelegate',
    configurationName: 'flutter',
  ),
}) => InfoPlistContext(
  bundleId: 'com.example.app',
  minimumOsVersion: '13.0',
  marketingVersion: '2.0',
  bundleVersion: '7',
  forceMarketingVersion: forceVersions,
  forceBundleVersion: forceVersions,
  deviceFamilies: deviceFamilies,
  platformKeys: const {
    'CFBundleSupportedPlatforms': ['iPhoneOS'],
    'DTPlatformName': 'iphoneos',
    'DTSDKName': 'iphoneos26.0',
  },
  scene: scene,
  expand: (value) => value.replaceAllMapped(
    RegExp(r'\$\(([A-Za-z0-9_]+)\)|\$\{([A-Za-z0-9_]+)\}'),
    (m) => settings[m.group(1) ?? m.group(2)!] ?? '',
  ),
);

InfoPlistDict _build(
  Map<Object?, Object?>? source, {
  InfoPlistContext? context,
  InfoPlistContributor contributor = const PlainContributor(),
  String? bundleDir,
  AppResourceResult? resources,
  void Function(String key, String name)? onRemovedStoryboard,
}) => _pipeline.build(
  source: source,
  context: context ?? _context(),
  contributor: contributor,
  bundleDir: bundleDir,
  resources: resources,
  onRemovedStoryboard: onRemovedStoryboard,
);

Object? _role(InfoPlistDict plist) => switch (plist) {
  {
    'UIApplicationSceneManifest': {
      'UISceneConfigurations': {
        'UIWindowSceneSessionRoleApplication': final Object? role,
      },
    },
  } =>
    role,
  _ => null,
};

void main() {
  group('required keys', () {
    test('overwrites identity, packaging and platform keys', () {
      final plist = _build({
        'CFBundleExecutable': 'Other',
        'CFBundleIdentifier': 'stale',
        'CFBundlePackageType': 'FMWK',
        'MinimumOSVersion': '9.0',
        'DTPlatformName': 'iphonesimulator',
      });
      expect(plist['CFBundleExecutable'], 'Runner');
      expect(plist['CFBundleIdentifier'], 'com.example.app');
      expect(plist['CFBundlePackageType'], 'APPL');
      expect(plist['MinimumOSVersion'], '13.0');
      expect(plist['DTPlatformName'], 'iphoneos');
      expect(plist['CFBundleSupportedPlatforms'], ['iPhoneOS']);
    });

    test('inserts missing Xcode keys with defaults', () {
      final plist = _build({});
      expect(plist['LSRequiresIPhoneOS'], isTrue);
      expect(plist['UIRequiredDeviceCapabilities'], ['arm64']);
      expect(plist['UIDeviceFamily'], [1]);
      expect(plist['CFBundleName'], 'Runner');
      expect(plist['CFBundleInfoDictionaryVersion'], '6.0');
      expect(plist['CFBundleDevelopmentRegion'], 'en');
    });

    test('keeps template values of insert-only keys', () {
      final plist = _build({
        'LSRequiresIPhoneOS': false,
        'UIRequiredDeviceCapabilities': ['armv7'],
        'CFBundleName': 'Mine',
        // Only a string mention: the old XML check saw it as declared.
        'Note': 'UIDeviceFamily',
      });
      expect(plist['LSRequiresIPhoneOS'], isFalse);
      expect(plist['UIRequiredDeviceCapabilities'], ['armv7']);
      expect(plist['CFBundleName'], 'Mine');
      expect(plist['UIDeviceFamily'], [1]);
    });

    test('TARGETED_DEVICE_FAMILY overwrites UIDeviceFamily like Xcode', () {
      final plist = _build({
        'UIDeviceFamily': [1],
      }, context: _context(deviceFamilies: [1, 2]));
      expect(plist['UIDeviceFamily'], [1, 2]);
    });

    test('normalizes a string UIDeviceFamily to ints', () {
      final plist = _build({
        'UIDeviceFamily': ['1', '2'],
      });
      expect(plist['UIDeviceFamily'], [1, 2]);
    });

    test('is idempotent', () {
      final once = _build({
        'CFBundleIdentifier': r'$(PRODUCT_BUNDLE_IDENTIFIER)',
      });
      expect(_build(once), once);
    });
  });

  group('versions', () {
    test('keeps the expanded template values', () {
      final plist = _build(
        {
          'CFBundleShortVersionString': r'$(FLUTTER_BUILD_NAME)',
          'CFBundleVersion': r'$(FLUTTER_BUILD_NUMBER)',
        },
        context: _context(
          settings: {
            'FLUTTER_BUILD_NAME': '1.2.3',
            'FLUTTER_BUILD_NUMBER': '9',
          },
        ),
      );
      expect(plist['CFBundleShortVersionString'], '1.2.3');
      expect(plist['CFBundleVersion'], '9');
    });

    test('fills missing versions from the context', () {
      final plist = _build({});
      expect(plist['CFBundleShortVersionString'], '2.0');
      expect(plist['CFBundleVersion'], '7');
    });

    test('forces the context versions for CLI flags', () {
      final plist = _build({
        'CFBundleShortVersionString': '1.0',
        'CFBundleVersion': '1',
      }, context: _context(forceVersions: true));
      expect(plist['CFBundleShortVersionString'], '2.0');
      expect(plist['CFBundleVersion'], '7');
    });
  });

  group('expansion', () {
    test('expands nested strings in the source only', () {
      final plist = _pipeline.build(
        source: {
          'URL': r'${API}/v1',
          'List': [r'$(API)', 1],
          'Dict': {'Nested': r'$(API)'},
        },
        context: _context(settings: {'API': 'https://x'}),
        contributor: const DefaultsContributor({'Literal': r'$(API)'}),
      );
      expect(plist['URL'], 'https://x/v1');
      expect(plist['List'], ['https://x', 1]);
      expect(plist['Dict'], {'Nested': 'https://x'});
      expect(plist['Literal'], r'$(API)');
    });

    test('sanitizeSource runs before expansion', () {
      final seen = <String>[];
      final context = InfoPlistContext(
        bundleId: 'a.b',
        minimumOsVersion: '13.0',
        expand: (value) {
          seen.add(value);
          return value;
        },
      );
      _pipeline.build(
        source: {'Dropped': r'$(PRODUCT_MODULE_NAME).X', 'Kept': 'k'},
        context: context,
        contributor: const DropContributor('Dropped'),
      );
      expect(seen, isNot(contains(r'$(PRODUCT_MODULE_NAME).X')));
    });

    test('expands with XML-sensitive characters and serializes them', () {
      final plist = _build({
        'API': r'$(API)',
      }, context: _context(settings: {'API': 'a&b<c>"d"'}));
      final xml = InfoPlistPipeline.serialize(plist);
      expect(InfoPlistPipeline.parse(xml)['API'], 'a&b<c>"d"');
    });
  });

  group('source and defaults', () {
    test('defaults sit under the source, extras over it', () {
      final plist = _pipeline.build(
        source: {'A': 'source', 'B': 'source'},
        context: _context(),
        contributor: const DefaultsContributor(
          {'A': 'default', 'C': 'default'},
          extrasMap: {'B': 'extra'},
        ),
      );
      expect(plist['A'], 'source');
      expect(plist['B'], 'extra');
      expect(plist['C'], 'default');
    });

    test('a missing source uses the fallback plist', () {
      final plist = _build(null);
      expect(plist['UILaunchScreen'], isEmpty);
      expect(plist['UISupportedInterfaceOrientations'], [
        'UIInterfaceOrientationPortrait',
      ]);
      expect(_role(plist), isNotNull);
    });

    test('keeps dates and data, rejects unknown values and keys', () {
      final date = DateTime.utc(2026);
      final data = ByteData.sublistView(Uint8List.fromList([1, 2, 3]));
      final plist = _build({'Date': date, 'Data': data});
      expect(plist['Date'], date);
      expect(plist['Data'], same(data));
      expect(() => _build({'Bad': Object()}), throwsA(isA<XcrossError>()));
      expect(() => _build({1: 'x'}), throwsA(isA<XcrossError>()));
      expect(() => _build({'': 'x'}), throwsA(isA<XcrossError>()));
    });
  });

  group('VM service discovery', () {
    test('adds both keys when the template lacks them', () {
      final plist = _build({}, contributor: const VmServiceContributor());
      expect(plist['NSBonjourServices'], ['_dartVmService._tcp']);
      expect(
        plist['NSLocalNetworkUsageDescription'],
        VmServiceDiscovery.debugLocalNetworkUsage,
      );
    });

    test('merges without overwriting app values, idempotently', () {
      final source = {
        'NSBonjourServices': ['_app._tcp'],
        'NSLocalNetworkUsageDescription': 'Mine',
      };
      final once = _build(source, contributor: const VmServiceContributor());
      expect(once['NSBonjourServices'], ['_app._tcp', '_dartVmService._tcp']);
      expect(once['NSLocalNetworkUsageDescription'], 'Mine');
      expect(_build(once, contributor: const VmServiceContributor()), once);
    });

    test('rejects mistyped values', () {
      expect(
        () => _build({
          'NSBonjourServices': 'x',
        }, contributor: const VmServiceContributor()),
        throwsFormatException,
      );
      expect(
        () => _build({
          'NSLocalNetworkUsageDescription': 1,
        }, contributor: const VmServiceContributor()),
        throwsFormatException,
      );
    });
  });

  group('scene manifest, insertRole', () {
    const flutterRole = [
      {
        'UISceneClassName': 'UIWindowScene',
        'UISceneConfigurationName': 'flutter',
        'UISceneDelegateClassName': 'SceneDelegate',
      },
    ];

    test('adds a programmatic SceneDelegate manifest', () {
      final plist = _build({});
      expect(plist['UIApplicationSceneManifest'], {
        'UIApplicationSupportsMultipleScenes': false,
        'UISceneConfigurations': {
          'UIWindowSceneSessionRoleApplication': flutterRole,
        },
      });
    });

    test('replaces only the application role, keeping others', () {
      final plist = _build({
        'UIApplicationSceneManifest': {
          'UIApplicationSupportsMultipleScenes': true,
          'UISceneConfigurations': {
            'UIWindowSceneSessionRoleApplication': [
              {
                'UISceneDelegateClassName':
                    r'$(PRODUCT_MODULE_NAME).SceneDelegate',
                'UISceneStoryboardFile': 'Main',
              },
            ],
            'CPTemplateApplicationSceneSessionRoleApplication': [
              {'UISceneDelegateClassName': 'Runner.CarPlayDelegate'},
            ],
          },
        },
      });
      final manifest = plist['UIApplicationSceneManifest']! as Map;
      expect(manifest['UIApplicationSupportsMultipleScenes'], isTrue);
      final configurations = manifest['UISceneConfigurations']! as Map;
      expect(
        configurations['UIWindowSceneSessionRoleApplication'],
        flutterRole,
      );
      expect(
        configurations['CPTemplateApplicationSceneSessionRoleApplication'],
        [
          {'UISceneDelegateClassName': 'CarPlayDelegate'},
        ],
      );
    });

    test('replaces a non-dict manifest and non-dict configurations', () {
      expect(_role(_build({'UIApplicationSceneManifest': 'x'})), flutterRole);
      expect(
        _role(
          _build({
            'UIApplicationSceneManifest': {'UISceneConfigurations': 'x'},
          }),
        ),
        flutterRole,
      );
    });

    test('replaces a non-array application role', () {
      expect(
        _role(
          _build({
            'UIApplicationSceneManifest': {
              'UISceneConfigurations': {
                'UIWindowSceneSessionRoleApplication': 'x',
              },
            },
          }),
        ),
        flutterRole,
      );
    });

    test('no policy leaves the manifest alone', () {
      final plist = _build({}, context: _context(scene: null));
      expect(plist.containsKey('UIApplicationSceneManifest'), isFalse);
    });
  });

  group('scene manifest, replaceConfigurations', () {
    const compose = ScenePolicy.replaceConfigurations(
      delegateClass: 'XcrossSceneDelegate',
      configurationName: 'Default Configuration',
    );

    test('replaces every role and coerces the multiple-scenes flag', () {
      final manifest = InfoPlistPipeline.sceneManifest({
        'UIApplicationSupportsMultipleScenes': 'YES',
        'UISceneConfigurations': {
          'CPTemplateApplicationSceneSessionRoleApplication': <Object?>[],
        },
        'Other': 1,
      }, compose);
      expect(manifest, {
        'UIApplicationSupportsMultipleScenes': false,
        'UISceneConfigurations': {
          'UIWindowSceneSessionRoleApplication': [
            {
              'UISceneClassName': 'UIWindowScene',
              'UISceneConfigurationName': 'Default Configuration',
              'UISceneDelegateClassName': 'XcrossSceneDelegate',
            },
          ],
        },
        'Other': 1,
      });
      expect(
        InfoPlistPipeline.sceneManifest({
          'UIApplicationSupportsMultipleScenes': true,
        }, compose)['UIApplicationSupportsMultipleScenes'],
        isTrue,
      );
    });
  });

  group('ObjC class names', () {
    test('strips the module prefix of NSPrincipalClass at any depth', () {
      final plist = _build({
        'NSPrincipalClass': 'Runner.App',
        'Unrelated': 'Runner.App',
      });
      expect(plist['NSPrincipalClass'], 'App');
      expect(plist['Unrelated'], 'Runner.App');
    });

    test('leaves an unqualified name unchanged', () {
      final plist = _build({'NSPrincipalClass': 'App'});
      expect(plist['NSPrincipalClass'], 'App');
    });
  });

  group('launch screen', () {
    test('adds the system launch screen when none is declared', () {
      expect(_build({})['UILaunchScreen'], isEmpty);
    });

    test('a declared UILaunchScreen is kept as is', () {
      final plist = _build({
        'UILaunchScreen': {'UIColorName': 'Bg'},
      });
      expect(plist['UILaunchScreen'], {'UIColorName': 'Bg'});
    });

    test('a device-specific launch key counts as declared', () {
      for (final key in ['UILaunchScreen~ipad', 'UILaunchStoryboardName']) {
        final plist = _build({
          key: key.startsWith('UILaunchScreen') ? {} : 'L',
        });
        expect(plist.containsKey('UILaunchScreen'), isFalse, reason: key);
      }
    });
  });

  group('storyboard policy', () {
    late Directory bundle;
    setUp(() {
      bundle = Directory.systemTemp.createTempSync('xcross_info_plist_');
      Directory(p.join(bundle.path, 'Main.storyboardc')).createSync();
      Directory(
        p.join(bundle.path, 'Base.lproj', 'Launch.storyboardc'),
      ).createSync(recursive: true);
    });
    tearDown(() => bundle.deleteSync(recursive: true));

    InfoPlistDict build(InfoPlistDict source) =>
        _build(source, bundleDir: bundle.path, context: _context(scene: null));

    test('keeps compiled storyboards from the root and .lproj', () {
      final plist = build({
        'UIMainStoryboardFile': 'Main',
        'UILaunchStoryboardName': 'Launch',
      });
      expect(plist['UIMainStoryboardFile'], 'Main');
      expect(plist['UILaunchStoryboardName'], 'Launch');
      expect(plist.containsKey('UILaunchScreen'), isFalse);
    });

    test('drops missing storyboards, nested ones included', () {
      final plist = build({
        'UIMainStoryboardFile': 'Missing',
        'UIMainStoryboardFile~ipad': 'Missing',
        'UIApplicationSceneManifest': {
          'UISceneConfigurations': {
            'UIWindowSceneSessionRoleApplication': [
              {'UISceneStoryboardFile': 'Missing', 'Keep': 1},
            ],
          },
        },
      });
      expect(plist.containsKey('UIMainStoryboardFile'), isFalse);
      expect(plist.containsKey('UIMainStoryboardFile~ipad'), isFalse);
      expect(_role(plist), [
        {'Keep': 1},
      ]);
    });

    test('reports each removed storyboard reference', () {
      final removed = <(String, String)>[];
      _build(
        {
          'UIMainStoryboardFile': 'Missing',
          'UILaunchStoryboardName': 'MissingLaunch',
        },
        bundleDir: bundle.path,
        context: _context(scene: null),
        onRemovedStoryboard: (key, name) => removed.add((key, name)),
      );

      expect(removed, [
        ('UIMainStoryboardFile', 'Missing'),
        ('UILaunchStoryboardName', 'MissingLaunch'),
      ]);
    });

    test('an uncompiled launch storyboard becomes UILaunchScreen', () {
      final plist = build({'UILaunchStoryboardName': 'Missing'});
      expect(plist.containsKey('UILaunchStoryboardName'), isFalse);
      expect(plist['UILaunchScreen'], isEmpty);
    });

    test('keeps the project UILaunchScreen (#217)', () {
      final plist = build({
        'UILaunchStoryboardName': 'Missing',
        'UILaunchScreen': {'UIImageName': 'splash'},
      });
      expect(plist['UILaunchScreen'], {'UIImageName': 'splash'});
    });
  });

  group('compiled resources', () {
    test('sets icons and accent color, replacing stale icons', () {
      final plist = _build(
        {'CFBundleIcons~ipad': 'stale'},
        resources: const AppResourceResult(
          icons: AppIconPlist(cfBundleIcons: {'CFBundlePrimaryIcon': {}}),
          accentColorName: 'Accent',
        ),
      );
      expect(plist['CFBundleIcons'], {
        'CFBundlePrimaryIcon': <String, Object?>{},
      });
      expect(plist.containsKey('CFBundleIcons~ipad'), isFalse);
      expect(plist['NSAccentColorName'], 'Accent');
    });

    test('a translated launch storyboard replaces the storyboard keys', () {
      final plist = _build(
        {
          'A': 1,
          'UILaunchStoryboardName': 'LaunchScreen',
          'UILaunchStoryboardName~ipad': 'LaunchScreen',
          'B': 2,
        },
        resources: const AppResourceResult(
          uiLaunchScreen: {'UIColorName': 'LaunchBackground'},
        ),
      );
      expect(plist.keys.take(3), ['A', 'UILaunchScreen', 'B']);
      expect(plist['UILaunchScreen'], {'UIColorName': 'LaunchBackground'});
    });

    test('the project UILaunchScreen wins over a translated one', () {
      final plist = _build({
        'UILaunchStoryboardName': 'LaunchScreen',
        'UILaunchScreen': {'UIImageName': 'mine'},
      }, resources: const AppResourceResult(uiLaunchScreen: {'X': 'y'}));
      expect(plist['UILaunchScreen'], {'UIImageName': 'mine'});
      expect(plist.containsKey('UILaunchStoryboardName'), isFalse);
    });

    test('reads the launch storyboard name and device families', () {
      expect(
        AppResourceCompiler.launchStoryboardNameOfDict({
          'UILaunchStoryboardName~iphone': ' L ',
        }),
        'L',
      );
      expect(AppResourceCompiler.launchStoryboardNameOfDict({}), isNull);
      expect(AppResourceCompiler.deviceFamiliesOfValue(['2', 1]).length, 2);
      expect(AppResourceCompiler.deviceFamiliesOfValue(null).length, 1);
    });
  });

  group('PkgInfo', () {
    test('derives from the dict like contentsFor', () {
      expect(BundlePkgInfo.contentsForDict({}), 'APPL????');
      expect(
        BundlePkgInfo.contentsForDict({
          'CFBundlePackageType': 'AP',
          'CFBundleSignature': 'toolong',
        }),
        'AP??tool',
      );
      expect(
        BundlePkgInfo.contentsForDict({'CFBundleSignature': 7}),
        'APPL????',
      );
      final plist = _build({'CFBundleSignature': 'abcd'});
      expect(
        BundlePkgInfo.contentsForDict(plist),
        BundlePkgInfo.contentsFor(InfoPlistPipeline.serialize(plist)),
      );
    });

    test('write emits Info.plist and PkgInfo from the same dict', () async {
      final dir = Directory.systemTemp.createTempSync('xcross_pkginfo_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final plist = _build({});
      final xml = await _pipeline.write(plist, dir.path);
      expect(File(p.join(dir.path, 'Info.plist')).readAsStringSync(), xml);
      expect(File(p.join(dir.path, 'PkgInfo')).readAsStringSync(), 'APPL????');
      expect(
        PropertyListSerialization.propertyListWithString(xml),
        isA<Map<Object?, Object?>>(),
      );
    });
  });
}

@internal
final class DefaultsContributor extends InfoPlistContributor {
  const DefaultsContributor(this._defaults, {this.extrasMap = const {}});
  final InfoPlistDict _defaults;
  final InfoPlistDict extrasMap;
  @override
  InfoPlistDict defaults(InfoPlistContext context) => _defaults;
  @override
  InfoPlistDict extras(InfoPlistContext context) => extrasMap;
}

@internal
final class DropContributor extends InfoPlistContributor {
  const DropContributor(this.key);
  final String key;
  @override
  InfoPlistDict sanitizeSource(
    InfoPlistDict source,
    InfoPlistContext context,
  ) => {
    for (final MapEntry(:key, :value) in source.entries)
      if (key != this.key) key: value,
  };
}
