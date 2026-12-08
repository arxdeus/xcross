// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';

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
      '<plist><dict><key>DTPlatformName</key><string>iphoneos</string><key>DTSDKName</key><string>iphoneos26.5</string><key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array></dict></plist>',
    );
    expect(xml, contains('<string>iphonesimulator</string>'));
    expect(xml, contains('<string>iPhoneSimulator</string>'));
    expect(xml, isNot(contains('<string>iPhoneOS</string>')));
    expect(xml, isNot(contains('<string>iphoneos</string>')));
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
}
