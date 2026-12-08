// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';
import 'package:xcross/src/shared/flutter/build/info_plist.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xml/xml.dart';

import '../flutter_test_runtime.dart';

const _minimalPlist =
    '<?xml version="1.0"?>\n'
    '<plist version="1.0">\n'
    '<dict>\n'
    '</dict>\n'
    '</plist>\n';

void main() {
  test(
    'simulator platform metadata handles formatted template keys and selected SDK version',
    () {
      final xml = testSimulatorRuntime().policy.transformPlist(
        '<plist><dict><key> CFBundleSupportedPlatforms </key><array><string>iPhoneOS</string></array></dict></plist>',
        sdkName: 'iphonesimulator26.4',
      );
      expect(xml, contains('<string>iPhoneSimulator</string>'));
      expect(xml, contains('<string>iphonesimulator26.4</string>'));
      expect(xml, contains('<string>26.4</string>'));
    },
  );

  test('forces simulator platform metadata over stale device template keys', () {
    final xml = testSimulatorRuntime().policy.transformPlist(
      InfoPlist.applyIosRequiredKeys(
        '<plist><dict><key>DTPlatformName</key><string>iphoneos</string><key>DTSDKName</key><string>iphoneos26.5</string><key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array></dict></plist>',
        bundleId: 'dev.test.simulator',
        deploymentTarget: const IosDeploymentTarget(
          '15.0',
          platform: SimulatorBuildPlatform(),
        ),
      ),
    );
    expect(xml, contains('<string>iphonesimulator</string>'));
    expect(xml, contains('<string>iPhoneSimulator</string>'));
    expect(xml, isNot(contains('<string>iPhoneOS</string>')));
    expect(xml, isNot(contains('<string>iphoneos</string>')));
  });

  group('expandVars', () {
    test(r'replaces $(KEY) and ${KEY}, unknown keys become empty and are '
        'reported like Xcode', () {
      final unknown = <String>[];
      final result = InfoPlist.expandVars(r'v=$(VER) n=${NAME} x=$(MISSING)', {
        'VER': '1.0',
        'NAME': 'App',
      }, onUnknown: unknown.add);

      expect(result, 'v=1.0 n=App x=');
      expect(unknown, ['MISSING']);
    });
  });

  test('expands only <string> values, never keys', () {
    final unknown = <String>[];
    final expanded = InfoPlist.expandXmlVars(
      r'<plist><dict><key>$(NAME)</key><string>$(NAME):$(GONE)</string>'
      r'<key>N</key><integer>$(NAME)</integer></dict></plist>',
      {'NAME': 'App'},
      onUnknown: unknown.add,
    );
    expect(
      expanded,
      r'<plist><dict><key>$(NAME)</key><string>App:</string>'
      r'<key>N</key><integer>$(NAME)</integer></dict></plist>',
    );
    expect(unknown, ['GONE']);
  });

  test('escapes substituted xcconfig text in the final plist XML', () {
    final expanded = InfoPlist.expandXmlVars(
      r'<?xml version="1.0"?><plist><dict><key>Name</key><string>$(DISPLAY_NAME)</string></dict></plist>',
      {'DISPLAY_NAME': 'Fish & Chips <Good>'},
    );
    expect(expanded, contains('Fish &amp; Chips &lt;Good>'));
    final finalPlist = InfoPlist.applyDebugVmServiceDiscovery(expanded);
    expect(
      XmlDocument.parse(
        finalPlist,
      ).rootElement.getElement('dict')!.findElements('string').first.innerText,
      'Fish & Chips <Good>',
    );
  });

  group('applyIosRequiredKeys', () {
    test('writes TARGETED_DEVICE_FAMILY as UIDeviceFamily like Xcode', () {
      final result = InfoPlist.applyIosRequiredKeys(
        _minimalPlist,
        bundleId: 'com.example.app',
        deploymentTarget: const IosDeploymentTarget(
          '15.0',
          platform: IPhoneBuildPlatform(),
        ),
        deviceFamily: const [1, 2],
      );
      expect(
        result,
        contains(
          '<key>UIDeviceFamily</key>\n'
          '\t<array><integer>1</integer><integer>2</integer></array>',
        ),
      );
    });

    test('inserts all mandatory keys with sensible defaults', () {
      final result = applyIPhoneRequiredKeys(
        _minimalPlist,
        bundleId: 'com.example.app',
        deploymentTarget: const IosDeploymentTarget(
          '15.6',
          platform: IPhoneBuildPlatform(),
        ),
      );

      expect(
        result,
        contains(
          '<key>CFBundleExecutable</key>\n'
          '\t<string>${PlistDefaults.executable}</string>',
        ),
      );
      expect(
        result,
        contains(
          '<key>CFBundleIdentifier</key>\n\t<string>com.example.app</string>',
        ),
      );
      expect(
        result,
        contains('<key>CFBundlePackageType</key>\n\t<string>APPL</string>'),
      );
      expect(
        result,
        contains(
          '<key>${IosDeploymentConstants.minimumOsVersionKey}</key>\n'
          '\t<string>15.6</string>',
        ),
      );
      expect(result, contains('<key>LSRequiresIPhoneOS</key>'));
      expect(result, contains('<key>CFBundleSupportedPlatforms</key>'));
      expect(result, contains('<key>UIRequiredDeviceCapabilities</key>'));
      expect(result, contains('<key>UIDeviceFamily</key>'));
      expect(result, contains('<key>DTPlatformName</key>'));
      expect(result, contains('<key>DTSDKName</key>'));
      expect(result, contains('<key>DTPlatformVersion</key>'));
    });

    test(
      'overwrites an existing MinimumOSVersion value with resolved target',
      () {
        const plist =
            '<?xml version="1.0"?>\n'
            '<plist version="1.0">\n'
            '<dict>\n'
            '\t<key>MinimumOSVersion</key>\n'
            '\t<string>15.5</string>\n'
            '</dict>\n'
            '</plist>\n';

        final result = applyIPhoneRequiredKeys(
          plist,
          bundleId: 'com.example.app',
          deploymentTarget: const IosDeploymentTarget(
            '15.6',
            platform: IPhoneBuildPlatform(),
          ),
        );

        expect(
          result,
          contains('<key>MinimumOSVersion</key>\n\t<string>15.6</string>'),
        );
        expect(result, isNot(contains('<string>15.5</string>')));
        expect('<key>MinimumOSVersion</key>'.allMatches(result).length, 1);
      },
    );

    // Regression check: this runs on every build, so without the presence
    // guards in `_ensureKey` a rebuild would pile up duplicate <key> pairs.
    test('applying twice does not duplicate ensure-only keys', () {
      final once = applyIPhoneRequiredKeys(
        _minimalPlist,
        bundleId: 'com.example.app',
        deploymentTarget: const IosDeploymentTarget(
          '13.0',
          platform: IPhoneBuildPlatform(),
        ),
      );
      final twice = applyIPhoneRequiredKeys(
        once,
        bundleId: 'com.example.app',
        deploymentTarget: const IosDeploymentTarget(
          '13.0',
          platform: IPhoneBuildPlatform(),
        ),
      );

      expect('<key>UIDeviceFamily</key>'.allMatches(twice).length, 1);
      expect('<key>LSRequiresIPhoneOS</key>'.allMatches(twice).length, 1);
      expect('<key>DTPlatformVersion</key>'.allMatches(twice).length, 1);
      expect('<key>CFBundleExecutable</key>'.allMatches(twice).length, 1);
    });
  });

  group('applySceneLifecycle', () {
    test('adds a programmatic SceneDelegate manifest', () {
      final result = InfoPlist.applySceneLifecycle(_minimalPlist);

      expect(result, contains('<key>UIApplicationSceneManifest</key>'));
      expect(result, contains('<string>UIWindowScene</string>'));
      expect(
        result,
        contains(
          '<key>UISceneDelegateClassName</key>\n'
          '\t\t\t\t\t<string>SceneDelegate</string>',
        ),
      );
      expect(result, isNot(contains('UISceneStoryboardFile')));
    });

    test('completes an existing empty manifest', () {
      const xml =
          '<?xml version="1.0"?>\n'
          '<plist version="1.0">\n'
          '<dict>\n'
          '\t<key>UIApplicationSceneManifest</key>\n'
          '\t<dict/>\n'
          '</dict>\n'
          '</plist>\n';

      final result = InfoPlist.applySceneLifecycle(xml);

      expect('UIApplicationSceneManifest'.allMatches(result).length, 1);
      expect(result, contains('<string>SceneDelegate</string>'));
    });

    test('replaces only the application scene role', () {
      const xml =
          '<?xml version="1.0"?>\n'
          '<plist version="1.0">\n'
          '<dict>\n'
          '\t<key>UIApplicationSceneManifest</key>\n'
          '\t<dict>\n'
          '\t\t<key>UISceneConfigurations</key>\n'
          '\t\t<dict>\n'
          '\t\t\t<key>UIWindowSceneSessionRoleApplication</key>\n'
          '\t\t\t<array><dict>\n'
          '\t\t\t\t<key>UISceneDelegateClassName</key>\n'
          '\t\t\t\t<string>Runner.CustomSceneDelegate</string>\n'
          '\t\t\t</dict></array>\n'
          '\t\t\t<key>UIWindowSceneSessionRoleExternalDisplay</key>\n'
          '\t\t\t<array><dict>\n'
          '\t\t\t\t<key>UISceneDelegateClassName</key>\n'
          '\t\t\t\t<string>Runner.ExternalSceneDelegate</string>\n'
          '\t\t\t</dict></array>\n'
          '\t\t</dict>\n'
          '\t</dict>\n'
          '</dict>\n'
          '</plist>\n';

      final result = InfoPlist.applySceneLifecycle(xml);

      expect(result, contains('<string>SceneDelegate</string>'));
      expect(result, isNot(contains('CustomSceneDelegate')));
      expect(result, contains('UIWindowSceneSessionRoleExternalDisplay'));
      expect(result, contains('Runner.ExternalSceneDelegate'));
    });

    test(
      'replaces a self-closing application role without touching others',
      () {
        const xml =
            '<?xml version="1.0"?>\n'
            '<plist version="1.0">\n'
            '<dict>\n'
            '\t<key>UIApplicationSceneManifest</key>\n'
            '\t<dict>\n'
            '\t\t<key>UISceneConfigurations</key>\n'
            '\t\t<dict>\n'
            '\t\t\t<key>UIWindowSceneSessionRoleApplication</key>\n'
            '\t\t\t<array/>\n'
            '\t\t\t<key>UIWindowSceneSessionRoleExternalDisplay</key>\n'
            '\t\t\t<array><dict>\n'
            '\t\t\t\t<key>UISceneDelegateClassName</key>\n'
            '\t\t\t\t<string>Runner.ExternalSceneDelegate</string>\n'
            '\t\t\t</dict></array>\n'
            '\t\t</dict>\n'
            '\t</dict>\n'
            '</dict>\n'
            '</plist>\n';

        final result = InfoPlist.applySceneLifecycle(xml);

        expect(result, contains('<string>SceneDelegate</string>'));
        expect(result, contains('UIWindowSceneSessionRoleExternalDisplay'));
        expect(result, contains('Runner.ExternalSceneDelegate'));
      },
    );

    test('replaces a non-dict manifest with the scene manifest', () {
      const xml =
          '<?xml version="1.0"?>\n'
          '<plist version="1.0">\n'
          '<dict>\n'
          '\t<key>UIApplicationSceneManifest</key>\n'
          '\t<string>invalid</string>\n'
          '\t<key>UILaunchScreen</key>\n'
          '\t<dict/>\n'
          '</dict>\n'
          '</plist>\n';

      final result = InfoPlist.applySceneLifecycle(xml);

      expect(result, isNot(contains('<string>invalid</string>')));
      expect(result, contains('UIWindowSceneSessionRoleApplication'));
      expect(result, contains('<string>SceneDelegate</string>'));
      expect(result, contains('<key>UILaunchScreen</key>'));
      expect('UIApplicationSceneManifest'.allMatches(result), hasLength(1));
    });

    test('replaces a non-array application role without duplicating', () {
      const xml =
          '<?xml version="1.0"?>\n'
          '<plist version="1.0">\n'
          '<dict>\n'
          '\t<key>UIApplicationSceneManifest</key>\n'
          '\t<dict>\n'
          '\t\t<key>UISceneConfigurations</key>\n'
          '\t\t<dict>\n'
          '\t\t\t<key>UIWindowSceneSessionRoleApplication</key>\n'
          '\t\t\t<string>bogus</string>\n'
          '\t\t\t<key>CPTemplateApplicationSceneSessionRoleApplication</key>\n'
          '\t\t\t<array/>\n'
          '\t\t</dict>\n'
          '\t</dict>\n'
          '</dict>\n'
          '</plist>\n';

      final result = InfoPlist.applySceneLifecycle(xml);

      expect(result, isNot(contains('bogus')));
      expect(
        'UIWindowSceneSessionRoleApplication'.allMatches(result),
        hasLength(1),
      );
      expect(result, contains('<string>SceneDelegate</string>'));
      expect(
        result,
        contains('CPTemplateApplicationSceneSessionRoleApplication'),
      );
    });

    test('replaces non-dict scene configurations', () {
      const xml =
          '<?xml version="1.0"?>\n'
          '<plist version="1.0">\n'
          '<dict>\n'
          '\t<key>UIApplicationSceneManifest</key>\n'
          '\t<dict>\n'
          '\t\t<key>UISceneConfigurations</key>\n'
          '\t\t<array/>\n'
          '\t</dict>\n'
          '</dict>\n'
          '</plist>\n';

      final result = InfoPlist.applySceneLifecycle(xml);

      expect(result, isNot(contains('<array/>')));
      expect('UISceneConfigurations'.allMatches(result), hasLength(1));
      expect(result, contains('<string>SceneDelegate</string>'));
    });

    test('adds the application role to a partial manifest', () {
      const xml =
          '<?xml version="1.0"?>\n'
          '<plist version="1.0">\n'
          '<dict>\n'
          '\t<key>UIApplicationSceneManifest</key>\n'
          '\t<dict>\n'
          '\t\t<key>UISceneConfigurations</key>\n'
          '\t\t<dict/>\n'
          '\t</dict>\n'
          '</dict>\n'
          '</plist>\n';

      final result = InfoPlist.applySceneLifecycle(xml);

      expect(result, contains('UIWindowSceneSessionRoleApplication'));
      expect(result, contains('<string>SceneDelegate</string>'));
    });

    test('is idempotent', () {
      final once = InfoPlist.applySceneLifecycle(_minimalPlist);
      final twice = InfoPlist.applySceneLifecycle(once);

      expect(twice, once);
    });
  });

  group('normalizeObjCClassNames', () {
    test('strips the Swift module prefix from NSPrincipalClass', () {
      const xml =
          '<key>NSPrincipalClass</key>\n\t<string>Runner.AppDelegate</string>';

      expect(
        InfoPlist.normalizeObjCClassNames(xml),
        '<key>NSPrincipalClass</key>\n\t<string>AppDelegate</string>',
      );
    });

    test('strips the Swift module prefix from UISceneDelegateClassName', () {
      const xml =
          '<key>UISceneDelegateClassName</key>\n'
          '\t<string>MyModule.SceneDelegate</string>';

      expect(
        InfoPlist.normalizeObjCClassNames(xml),
        '<key>UISceneDelegateClassName</key>\n\t<string>SceneDelegate</string>',
      );
    });

    test('leaves an unqualified class name unchanged', () {
      const xml = '<key>NSPrincipalClass</key>\n\t<string>AppDelegate</string>';

      expect(InfoPlist.normalizeObjCClassNames(xml), xml);
    });

    test('does not touch unrelated keys even if the value contains a dot', () {
      const xml =
          '<key>CFBundleExecutable</key>\n\t<string>Runner.App</string>';

      expect(InfoPlist.normalizeObjCClassNames(xml), xml);
    });
  });

  group('stripUnsatisfiableStoryboards', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('xcross_info_plist_');
      Directory(
        p.join(tmp.path, 'Main.storyboardc'),
      ).createSync(recursive: true);
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    test(
      testOn: '!windows',
      'keeps the project UILaunchScreen through plist post-processing (#217)',
      () {
        const xml =
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<plist version="1.0">\n'
            '<dict>\n'
            '\t<key>UILaunchScreen</key>\n'
            '\t<dict>\n'
            '\t\t<key>UIColorName</key>\n'
            '\t\t<string>LaunchScreenBackground</string>\n'
            '\t\t<key>UIImageName</key>\n'
            '\t\t<string>splash_logo</string>\n'
            '\t</dict>\n'
            '</dict>\n'
            '</plist>\n';

        var result = testIPhoneRuntime().storyboards
            .stripUnsatisfiableStoryboards(xml, tmp.path);
        result = InfoPlist.applySceneLifecycle(result);
        result = InfoPlist.normalizeObjCClassNames(result);

        final launch = XmlDocument.parse(result)
            .findAllElements('key')
            .firstWhere((k) => k.innerText == 'UILaunchScreen')
            .nextElementSibling!;
        expect(launch.findElements('string').map((s) => s.innerText), [
          'LaunchScreenBackground',
          'splash_logo',
        ]);
        expect('UILaunchScreen'.allMatches(result), hasLength(1));
      },
    );

    test(
      testOn: '!windows',
      'keeps UIMainStoryboardFile when the storyboard is compiled',
      () {
        const xml = '<key>UIMainStoryboardFile</key>\n\t<string>Main</string>';

        expect(
          testIPhoneRuntime().storyboards.stripUnsatisfiableStoryboards(
            xml,
            tmp.path,
          ),
          xml,
        );
      },
    );

    test(
      testOn: '!windows',
      'keeps UILaunchStoryboardName compiled into Base.lproj like Xcode',
      () {
        Directory(
          p.join(tmp.path, 'Base.lproj', 'LaunchScreen.storyboardc'),
        ).createSync(recursive: true);
        const xml =
            '<key>UILaunchStoryboardName</key>\n\t<string>LaunchScreen</string>';

        expect(
          testIPhoneRuntime().storyboards.stripUnsatisfiableStoryboards(
            xml,
            tmp.path,
          ),
          xml,
        );
      },
    );

    test(
      testOn: '!windows',
      'replaces a missing UILaunchStoryboardName with UILaunchScreen',
      () {
        const xml =
            '<key>UILaunchStoryboardName</key>\n\t<string>Missing</string>';

        expect(
          testIPhoneRuntime().storyboards.stripUnsatisfiableStoryboards(
            xml,
            tmp.path,
          ),
          '<key>UILaunchScreen</key>\n\t<dict/>',
        );
      },
    );

    test(
      testOn: '!windows',
      'strips a missing UILaunchStoryboardName without duplicating an '
      'existing UILaunchScreen',
      () {
        const xml =
            '<key>UILaunchScreen</key>\n\t<dict/>\n'
            '<key>UILaunchStoryboardName</key>\n\t<string>Missing</string>';

        final result = testIPhoneRuntime().storyboards
            .stripUnsatisfiableStoryboards(xml, tmp.path);

        expect(result, '<key>UILaunchScreen</key>\n\t<dict/>\n');
        expect('UILaunchScreen'.allMatches(result).length, 1);
      },
    );

    test(
      testOn: '!windows',
      'keeps UISceneStoryboardFile when the storyboard is compiled',
      () {
        const xml = '<key>UISceneStoryboardFile</key>\n\t<string>Main</string>';

        expect(
          testIPhoneRuntime().storyboards.stripUnsatisfiableStoryboards(
            xml,
            tmp.path,
          ),
          xml,
        );
      },
    );

    test(
      testOn: '!windows',
      'strips a missing UISceneStoryboardFile with no UILaunchScreen '
      'substitution',
      () {
        const xml =
            '<key>UISceneStoryboardFile</key>\n\t<string>Missing</string>';

        final result = testIPhoneRuntime().storyboards
            .stripUnsatisfiableStoryboards(xml, tmp.path);

        expect(result, isEmpty);
      },
    );
  });

  group('setPlistString', () {
    test('replaces every occurrence of a duplicated key', () {
      // Apple's plist parser resolves a duplicated key to the *last* entry,
      // so rewriting only the first would leave the stale value in force.
      const xml =
          '<?xml version="1.0"?>\n'
          '<plist version="1.0">\n'
          '<dict>\n'
          '\t<key>AppGroupId</key>\n'
          '\t<string>group.original</string>\n'
          '\t<key>AppGroupId</key>\n'
          '\t<string>group.original</string>\n'
          '</dict>\n'
          '</plist>\n';

      final updated = PlistMutations.setPlistString(
        xml,
        'AppGroupId',
        'group.qualified',
      );

      expect(updated, isNot(contains('group.original')));
      expect(
        RegExp('group.qualified').allMatches(updated).length,
        2,
        reason: 'both declarations must be rewritten',
      );
    });

    test('inserts the key when the template lacks it', () {
      final updated = PlistMutations.setPlistString(
        _minimalPlist,
        'AppGroupId',
        'group.qualified',
      );

      expect(updated, contains('<key>AppGroupId</key>'));
      expect(updated, contains('<string>group.qualified</string>'));
    });
  });

  group('applyDebugVmServiceDiscovery', () {
    test('fills an empty service array and remains idempotent', () {
      const xml =
          '<plist><dict><key>NSBonjourServices</key><array/></dict></plist>';
      final updated = InfoPlist.applyDebugVmServiceDiscovery(xml);
      expect(RegExp('_dartVmService._tcp').allMatches(updated).length, 1);
      expect(InfoPlist.applyDebugVmServiceDiscovery(updated), updated);
    });
    test('adds VM discovery without overwriting app values', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>NSBonjourServices</key><array><string>_custom._tcp</string></array>
  <key>NSLocalNetworkUsageDescription</key><string>Custom text</string>
</dict></plist>''';

      final result = InfoPlist.applyDebugVmServiceDiscovery(xml);

      expect(result, contains('<string>_custom._tcp</string>'));
      expect(result, contains('<string>_dartVmService._tcp</string>'));
      expect(result, contains('<string>Custom text</string>'));
    });

    test('adds both keys when the template lacks them', () {
      final result = InfoPlist.applyDebugVmServiceDiscovery(_minimalPlist);

      expect(result, contains('<key>NSBonjourServices</key>'));
      expect(result, contains('<string>_dartVmService._tcp</string>'));
      expect(result, contains('<key>NSLocalNetworkUsageDescription</key>'));
    });
  });

  group('debug discovery plist structure', () {
    test('keeps a following array separate from an empty service array', () {
      const source = '''
<plist version="1.0"><dict>
<key>NSBonjourServices</key><array />
<key>UISupportedInterfaceOrientations</key><array><string>Portrait</string></array>
<key>Nested</key><dict><key>NSBonjourServices</key><array/></dict>
</dict></plist>''';
      final result = InfoPlist.applyDebugVmServiceDiscovery(source);
      final dict = XmlDocument.parse(result).rootElement.getElement('dict')!;
      final entries = dict.childElements.toList();
      expect(entries[1].name.local, 'array');
      expect(entries[1].childElements.single.innerText, '_dartVmService._tcp');
      expect(entries[3].childElements.single.innerText, 'Portrait');
      expect(entries[5].getElement('array')!.childElements, isEmpty);
      for (var i = 0; i < entries.length; i += 2) {
        expect(entries[i].name.local, 'key');
      }
      expect(InfoPlist.applyDebugVmServiceDiscovery(result), result);
    });

    test('rejects an invalid service value instead of duplicating its key', () {
      expect(
        () => InfoPlist.applyDebugVmServiceDiscovery(
          '<plist><dict><key>NSBonjourServices</key><string>invalid</string></dict></plist>',
        ),
        throwsFormatException,
      );
    });
  });

  group('rewriteUrlSchemes', () {
    const xml =
        '<?xml version="1.0"?>\n'
        '<plist version="1.0">\n'
        '<dict>\n'
        '\t<key>CFBundleIdentifier</key>\n'
        '\t<string>com.example.App</string>\n'
        '\t<key>CFBundleURLTypes</key>\n'
        '\t<array>\n'
        '\t\t<dict>\n'
        '\t\t\t<key>CFBundleURLSchemes</key>\n'
        '\t\t\t<array>\n'
        '\t\t\t\t<string>ShareMedia-com.example.App</string>\n'
        '\t\t\t\t<string>myapp</string>\n'
        '\t\t\t</array>\n'
        '\t\t</dict>\n'
        '\t</array>\n'
        '</dict>\n'
        '</plist>\n';

    test('qualifies a scheme derived from the bundle id', () {
      // The extension opens ShareMedia-<qualified id> at runtime, so the app
      // has to declare that exact scheme or nothing handles the redirect.
      final updated = PlistMutations.rewriteUrlSchemes(
        xml,
        from: 'com.example.App',
        to: 'XCR-ABC.com.example.App',
      );

      expect(
        updated,
        contains('<string>ShareMedia-XCR-ABC.com.example.App</string>'),
      );
    });

    test('leaves unrelated schemes alone', () {
      final updated = PlistMutations.rewriteUrlSchemes(
        xml,
        from: 'com.example.App',
        to: 'XCR-ABC.com.example.App',
      );

      expect(updated, contains('<string>myapp</string>'));
    });

    test('never touches values outside the scheme arrays', () {
      // CFBundleIdentifier is rewritten by its own dedicated step; a blanket
      // replace would corrupt any key that mentions the original id.
      final updated = PlistMutations.rewriteUrlSchemes(
        xml,
        from: 'com.example.App',
        to: 'XCR-ABC.com.example.App',
      );

      expect(
        updated,
        contains(
          '<key>CFBundleIdentifier</key>\n\t<string>com.example.App</string>',
        ),
      );
    });

    test('is a no-op when the id is unchanged', () {
      expect(
        PlistMutations.rewriteUrlSchemes(
          xml,
          from: 'com.example.App',
          to: 'com.example.App',
        ),
        xml,
      );
    });
  });

  group('fallback', () {
    test('is a well-formed plist that includes UILaunchScreen', () {
      expect(InfoPlist.fallback, contains('UILaunchScreen'));
      expect(InfoPlist.fallback, contains('<plist'));
      expect(InfoPlist.fallback, contains('</plist>'));
    });
  });
}

@internal
String applyIPhoneRequiredKeys(
  String xml, {
  required String bundleId,
  required IosDeploymentTarget deploymentTarget,
}) => testIPhoneRuntime().policy.transformPlist(
  InfoPlist.applyIosRequiredKeys(
    xml,
    bundleId: bundleId,
    deploymentTarget: deploymentTarget,
  ),
);
