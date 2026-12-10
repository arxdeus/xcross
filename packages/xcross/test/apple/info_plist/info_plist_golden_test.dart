// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_contributor.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/info_plist/vm_service_discovery.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';

import '../support/native_test_file_system.dart';

/// The stock Xcode iOS app template Info.plist, plus a `$(UNKNOWN)` value
/// and a CarPlay role.
const _template = r'''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>$(DEVELOPMENT_LANGUAGE)</string>
	<key>CFBundleExecutable</key>
	<string>$(EXECUTABLE_NAME)</string>
	<key>CFBundleIdentifier</key>
	<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$(PRODUCT_NAME)</string>
	<key>CFBundlePackageType</key>
	<string>$(PRODUCT_BUNDLE_PACKAGE_TYPE)</string>
	<key>CFBundleShortVersionString</key>
	<string>$(MARKETING_VERSION)</string>
	<key>CFBundleVersion</key>
	<string>$(CURRENT_PROJECT_VERSION)</string>
	<key>LSRequiresIPhoneOS</key>
	<true/>
	<key>ApiBaseUrl</key>
	<string>https://$(API_HOST)/v1$(UNKNOWN)</string>
	<key>CFBundleURLTypes</key>
	<array>
		<dict>
			<key>CFBundleURLSchemes</key>
			<array>
				<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
			</array>
		</dict>
	</array>
	<key>UIApplicationSceneManifest</key>
	<dict>
		<key>UIApplicationSupportsMultipleScenes</key>
		<false/>
		<key>UISceneConfigurations</key>
		<dict>
			<key>UIWindowSceneSessionRoleApplication</key>
			<array>
				<dict>
					<key>UISceneConfigurationName</key>
					<string>Default Configuration</string>
					<key>UISceneDelegateClassName</key>
					<string>$(PRODUCT_MODULE_NAME).SceneDelegate</string>
					<key>UISceneStoryboardFile</key>
					<string>Main</string>
				</dict>
			</array>
			<key>CPTemplateApplicationSceneSessionRoleApplication</key>
			<array>
				<dict>
					<key>UISceneDelegateClassName</key>
					<string>$(PRODUCT_MODULE_NAME).CarPlaySceneDelegate</string>
				</dict>
			</array>
		</dict>
	</dict>
	<key>UILaunchStoryboardName</key>
	<string>LaunchScreen</string>
	<key>UIMainStoryboardFile</key>
	<string>Main</string>
	<key>UIRequiredDeviceCapabilities</key>
	<array>
		<string>armv7</string>
	</array>
	<key>UISupportedInterfaceOrientations</key>
	<array>
		<string>UIInterfaceOrientationPortrait</string>
		<string>UIInterfaceOrientationLandscapeLeft</string>
	</array>
</dict>
</plist>
''';

const _settings = {
  'DEVELOPMENT_LANGUAGE': 'en',
  'EXECUTABLE_NAME': 'Runner',
  'PRODUCT_BUNDLE_IDENTIFIER': 'com.example.golden',
  'PRODUCT_NAME': 'Golden',
  'PRODUCT_MODULE_NAME': 'Runner',
  'PRODUCT_BUNDLE_PACKAGE_TYPE': 'APPL',
  'MARKETING_VERSION': '3.1',
  'CURRENT_PROJECT_VERSION': '42',
  'API_HOST': 'api.example.com',
};

InfoPlistContext _context(ScenePolicy scene, List<String> unknown) =>
    InfoPlistContext(
      bundleId: 'com.example.golden',
      productName: 'Golden',
      minimumOsVersion: '15.0',
      marketingVersion: '3.1',
      bundleVersion: '42',
      deviceFamilies: const [1, 2],
      platformKeys: const {
        'CFBundleSupportedPlatforms': ['iPhoneOS'],
        'DTPlatformName': 'iphoneos',
        'DTSDKName': 'iphoneos26.0',
        'DTPlatformVersion': '26.0',
      },
      scene: scene,
      expand: (value) => value.replaceAllMapped(
        RegExp(r'\$\(([A-Za-z0-9_]+)\)|\$\{([A-Za-z0-9_]+)\}'),
        (m) {
          final name = m.group(1) ?? m.group(2)!;
          final expanded = _settings[name];
          if (expanded == null) unknown.add(name);
          return expanded ?? '';
        },
      ),
    );

/// Flutter's contribution: Runner shim scene role, Debug VM service keys.
@internal
final class FlutterStyle extends InfoPlistContributor {
  const FlutterStyle();
  static const scene = ScenePolicy.insertRole(
    delegateClass: 'SceneDelegate',
    configurationName: 'flutter',
  );
  @override
  void merge(InfoPlistDict plist, InfoPlistContext context) =>
      VmServiceDiscovery.merge(plist);
}

/// Compose's contribution: frame-rate default, display name, host-only keys
/// and user scene roles dropped.
@internal
final class ComposeStyle extends InfoPlistContributor {
  const ComposeStyle();
  static const scene = ScenePolicy.replaceConfigurations(
    delegateClass: 'XcrossSceneDelegate',
    configurationName: 'Default Configuration',
  );
  @override
  InfoPlistDict defaults(InfoPlistContext context) => {
    'CADisableMinimumFrameDurationOnPhone': true,
    'CFBundleName': context.productName,
    'CFBundleDisplayName': context.productName,
  };
  @override
  InfoPlistDict sanitizeSource(
    InfoPlistDict source,
    InfoPlistContext context,
  ) => {
    for (final MapEntry(:key, :value) in source.entries)
      if (!key.startsWith('UIMainStoryboardFile') &&
          !key.startsWith('NSMainNibFile'))
        key: key == 'UIApplicationSceneManifest' && value is Map
            ? {
                for (final MapEntry(:key, :value) in value.entries)
                  if (key != 'UISceneConfigurations') key: value,
              }
            : value,
  };
}

const _genericKeys = [
  'CFBundleIdentifier',
  'CFBundleExecutable',
  'CFBundlePackageType',
  'CFBundleShortVersionString',
  'CFBundleVersion',
  'CFBundleInfoDictionaryVersion',
  'CFBundleDevelopmentRegion',
  'CFBundleName',
  'MinimumOSVersion',
  'CFBundleSupportedPlatforms',
  'DTPlatformName',
  'DTSDKName',
  'DTPlatformVersion',
  'UIDeviceFamily',
  'LSRequiresIPhoneOS',
  'UIRequiredDeviceCapabilities',
  'UILaunchScreen',
  'UILaunchStoryboardName',
  'ApiBaseUrl',
  'CFBundleURLTypes',
  'UISupportedInterfaceOrientations',
];

void main() {
  late Directory bundle;
  final unknown = <String>[];
  late InfoPlistDict flutter;
  late InfoPlistDict compose;

  setUp(() {
    bundle = Directory.systemTemp.createTempSync('xcross_golden_');
    unknown.clear();
    final pipeline = InfoPlistPipeline(
      fileSystem: const NativeTestFileSystem(),
      paths: p.context,
    );
    final source = InfoPlistPipeline.parse(_template.trimLeft());
    flutter = pipeline.build(
      source: source,
      context: _context(FlutterStyle.scene, unknown),
      contributor: const FlutterStyle(),
      bundleDir: bundle.path,
    );
    compose = pipeline.build(
      source: source,
      context: _context(ComposeStyle.scene, unknown),
      contributor: const ComposeStyle(),
      bundleDir: bundle.path,
    );
  });
  tearDown(() => bundle.deleteSync(recursive: true));

  test('front ends agree on every generic key', () {
    for (final key in _genericKeys) {
      expect(compose[key], flutter[key], reason: key);
    }
    expect(flutter['CFBundleIdentifier'], 'com.example.golden');
    expect(flutter['CFBundleShortVersionString'], '3.1');
    expect(flutter['CFBundleVersion'], '42');
    expect(flutter['UIDeviceFamily'], [1, 2]);
    expect(flutter['UIRequiredDeviceCapabilities'], ['armv7']);
    expect(flutter['ApiBaseUrl'], 'https://api.example.com/v1');
    // The uncompiled launch storyboard became the system launch screen.
    expect(flutter['UILaunchScreen'], isEmpty);
    expect(flutter.containsKey('UILaunchStoryboardName'), isFalse);
    expect(unknown, contains('UNKNOWN'));
  });

  test('front ends differ only in the front-end-specific keys', () {
    final differing = {
      for (final key in {...flutter.keys, ...compose.keys})
        if ('${flutter[key]}' != '${compose[key]}') key,
    };
    expect(differing, {
      'UIApplicationSceneManifest',
      'NSBonjourServices',
      'NSLocalNetworkUsageDescription',
      'CADisableMinimumFrameDurationOnPhone',
      'CFBundleDisplayName',
    });
    final flutterRoles =
        (flutter['UIApplicationSceneManifest']! as Map)['UISceneConfigurations']
            as Map;
    expect(flutterRoles.keys, {
      'UIWindowSceneSessionRoleApplication',
      'CPTemplateApplicationSceneSessionRoleApplication',
    });
    expect(
      '${flutterRoles['CPTemplateApplicationSceneSessionRoleApplication']}',
      contains('UISceneDelegateClassName: CarPlaySceneDelegate'),
    );
    final composeRoles =
        (compose['UIApplicationSceneManifest']! as Map)['UISceneConfigurations']
            as Map;
    expect(composeRoles.keys, {'UIWindowSceneSessionRoleApplication'});
    expect(flutter.containsKey('UIMainStoryboardFile'), isFalse);
  });

  test('serialized XML matches the goldens', () {
    for (final (name, plist) in [('flutter', flutter), ('compose', compose)]) {
      final file = File(
        p.join('test', 'apple', 'info_plist', 'goldens', '$name.plist'),
      );
      final xml = InfoPlistPipeline.serialize(plist);
      if (Platform.environment['UPDATE_GOLDENS'] == '1') {
        file
          ..createSync(recursive: true)
          ..writeAsStringSync(xml);
      }
      expect(xml, file.readAsStringSync().replaceAll('\r\n', '\n'));
    }
  });

  test('signing regexes work on pipeline output', () {
    var xml = InfoPlistPipeline.serialize({
      ...flutter,
      'AppGroupId': 'group.old',
      AppCapabilities.infoPlistKey: {'push': true},
      AppEntitlements.infoPlistKey: {'aps-environment': 'development'},
    });
    expect(PlistMutations.readBundleIdentifier(xml), 'com.example.golden');

    xml = PlistMutations.setBundleIdentifier(xml, 'TEAM.com.example.golden');
    xml = PlistMutations.removePlistKey(xml, AppCapabilities.infoPlistKey);
    xml = PlistMutations.removePlistKey(xml, AppEntitlements.infoPlistKey);
    xml = PlistMutations.rewriteUrlSchemes(
      xml,
      from: 'com.example.golden',
      to: 'TEAM.com.example.golden',
    );
    xml = PlistMutations.setPlistString(xml, 'AppGroupId', 'group.new');

    final parsed = InfoPlistPipeline.parse(xml);
    expect(PlistMutations.readBundleIdentifier(xml), 'TEAM.com.example.golden');
    expect(parsed['CFBundleIdentifier'], 'TEAM.com.example.golden');
    expect(parsed.containsKey(AppCapabilities.infoPlistKey), isFalse);
    expect(parsed.containsKey(AppEntitlements.infoPlistKey), isFalse);
    expect(parsed['AppGroupId'], 'group.new');
    expect(parsed['CFBundleURLTypes'], [
      {
        'CFBundleURLSchemes': ['TEAM.com.example.golden'],
      },
    ]);
    // Everything else survives the regex edits.
    expect(parsed['ApiBaseUrl'], flutter['ApiBaseUrl']);
    expect(parsed['UIApplicationSceneManifest'], isNotNull);
  });
}
