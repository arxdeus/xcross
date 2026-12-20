// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/inspect/inspect_report.dart';
import 'package:xcross/src/shared/inspect/inspect_source.dart';
import 'package:xcross/src/shared/inspect/inspector.dart';
import 'package:xcross/src/shared/inspect/report_json.dart';

import '../../support/fixture_builder.dart';
import '../../support/inspect_helpers.dart';
import '../../support/json_schema_lite.dart';
import '../../support/memory_source.dart';

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('inspector_'));
  tearDown(() => temp.deleteSync(recursive: true));

  test('unsigned v2.0.9-style IPA', () {
    final report = inspectPath(
      unsignedV209().writeIpa(temp, 'unsigned_v209.ipa'),
    );
    expect(report.input.kind, InputKind.ipa);
    expect(report.input.name, 'unsigned_v209.ipa');
    expect(report.signature.present, isFalse);
    expect(report.signature.kind, SignatureKind.none);
    expect(report.profile, isNull);
    expect(report.bundle.path, 'Payload/Runner.app');
    expect(report.bundle.bundleId, 'com.example.fixture');
    expect(report.bundle.shortVersion, '1.0.0');
    expect(report.bundle.buildNumber, '1');
    expect(report.bundle.minimumOSVersion, '13.0');
    expect(report.bundle.infoPlistFormat, 'xml');
    expect(report.frameworks.map((f) => f.path), [
      'Frameworks/App.framework',
      'Frameworks/Flutter.framework',
      'Frameworks/libpath_provider_foundation.dylib',
    ]);
    expect(report.frameworks.first.bundleId, 'io.flutter.flutter.app');
    expect(report.frameworks.last.kind, FrameworkKind.dylib);

    final main = executableAt(report, 'Runner');
    expect(main.role, ExecutableRole.main);
    expect(main.architectures, ['arm64']);
    expect(main.signature.kind, SignatureKind.none);
    final app = executableAt(report, 'Frameworks/App.framework/App');
    expect(app.signature.kind, SignatureKind.adhoc);
    expect(app.signature.linkerSigned, isTrue);
    final flutter = executableAt(
      report,
      'Frameworks/Flutter.framework/Flutter',
    );
    expect(flutter.signature.kind, SignatureKind.certificate);
    expect(flutter.signature.teamId, 'FLTTEAM001');
    expect(
      executableAt(report, 'Frameworks/libpath_provider_foundation.dylib').role,
      ExecutableRole.dylib,
    );

    expect(report.resources.launchScreen.kind, LaunchScreenKind.uiLaunchScreen);
    expect(report.resources.launchScreen.keys, isEmpty);
    expect(issueCodes(report), [
      'inspect.launch_screen_empty',
      'inspect.no_icon',
    ]);
  });

  test('ad-hoc main executable exposes aps-environment', () {
    final report = inspectPath(
      adhocPush().writeApp(temp, directoryName: 'adhoc_push.app'),
    );
    expect(report.input.kind, InputKind.app);
    expect(report.bundle.path, '.');
    expect(report.bundle.infoPlistFormat, 'binary');
    expect(report.signature.present, isTrue);
    expect(report.signature.kind, SignatureKind.adhoc);
    final main = report.mainExecutable!;
    expect(main.signature.kind, SignatureKind.adhoc);
    expect(main.entitlements!['aps-environment'], 'development');
    expect(main.entitlements!['com.apple.developer.associated-domains'], [
      'applinks:example.com',
      'webcredentials:example.com',
    ]);
    expect(main.derEntitlementsPresent, isTrue);
    expect(report.bundle.plist['UIBackgroundModes'], ['remote-notification']);
  });

  test('profile summary without UDIDs', () {
    final report = inspectPath(
      profileAppex().writeIpa(temp, 'profile_appex.ipa'),
    );
    final profile = report.profile!;
    expect(profile.kind, ProfileKind.development);
    expect(profile.teamId, 'TEAMID1234');
    expect(profile.expirationDate, '2027-01-01T00:00:00Z');
    expect(profile.deviceCount, plantedUdids.length);
    expect(profile.certificateCount, 1);
    expect(profile.entitlements['aps-environment'], 'development');

    final main = report.mainExecutable!;
    expect(main.architectures, ['arm64', 'armv7']);
    expect(main.signature.kind, SignatureKind.certificate);
    expect(report.signature.teamId, 'TEAMID1234');

    final extension = report.extensions.single;
    expect(extension.path, 'PlugIns/Share.appex');
    expect(extension.bundleId, 'com.example.profile.Share');
    expect(extension.extensionPoint, 'com.apple.share-services');
    expect(extension.executable, 'PlugIns/Share.appex/Share');
    expect(extension.profile!.kind, ProfileKind.adHoc);
    final share = executableAt(report, 'PlugIns/Share.appex/Share');
    expect(share.role, ExecutableRole.extension);
    expect(share.entitlements!['com.apple.security.application-groups'], [
      'group.com.example.profile',
    ]);

    final json = encodeReportJson(report.toJson());
    for (final udid in plantedUdids) {
      expect(json, isNot(contains(udid)));
    }
    expect(json, isNot(contains(base64.encode(plantedCertificate))));
    expect(json, isNot(contains(plantedApiKey)));
    expect(report.bundle.infoPlistKeys, contains('GMSApiKey'));
  });

  test('an ExtensionKit extension in Extensions/', () {
    final fixture = profileAppex();
    final report = inspectPath(
      FixtureBundle(fixture.appName, {
        for (final MapEntry(:key, :value) in fixture.files.entries)
          key.startsWith('PlugIns/')
                  ? 'Extensions/${key.substring('PlugIns/'.length)}'
                  : key:
              value,
      }).writeIpa(temp, 'extensionkit.ipa'),
    );
    final extension = report.extensions.single;
    expect(extension.path, 'Extensions/Share.appex');
    expect(extension.bundleId, 'com.example.profile.Share');
    expect(extension.executable, 'Extensions/Share.appex/Share');
    expect(
      executableAt(report, 'Extensions/Share.appex/Share').role,
      ExecutableRole.extension,
    );
  });

  test('icons, Assets.car, launch screen', () {
    final push = inspectPath(
      adhocPush().writeApp(temp, directoryName: 'adhoc_push.app'),
    );
    final pushIcon = push.resources.icons.declared.single;
    expect(pushIcon.set, 'CFBundleIcons');
    expect(pushIcon.name, 'AppIcon60x60');
    expect(pushIcon.files, ['AppIcon60x60@2x.png', 'AppIcon60x60@3x.png']);
    expect(pushIcon.resolved, isTrue);
    expect(push.resources.icons.iconName, 'AppIcon');
    expect(push.resources.assetsCar.present, isFalse);
    expect(push.resources.launchScreen.keys, ['UIColorName', 'UIImageName']);
    expect(
      push.resources.launchScreen.image!.source,
      LaunchImageSource.looseFile,
    );
    expect(issueCodes(push), ['inspect.launch_image_not_in_catalog']);

    final profile = inspectPath(
      profileAppex().writeIpa(temp, 'profile_appex.ipa'),
    );
    final icons = profile.resources.icons.declared;
    expect(icons.map((i) => '${i.name}:${i.files}:${i.resolved}'), [
      'AppIcon60x60:[AppIcon60x60@2x.png, AppIcon60x60~ipad.png]:true',
      'AppIconMissing:[]:false',
    ]);
    expect(profile.resources.assetsCar.present, isTrue);
    expect(profile.resources.assetsCar.sizeBytes, 64);
    expect(
      profile.resources.launchScreen.image!.source,
      LaunchImageSource.assetCatalog,
    );
    expect(profile.resources.launchScreen.storyboard!.name, 'LaunchScreen');
    expect(profile.resources.launchScreen.storyboard!.compiledPresent, isFalse);
    expect(issueCodes(profile), [
      'inspect.icon_file_missing',
      'inspect.launch_storyboard_missing',
      'inspect.xcross_private_keys_in_signed_bundle',
    ]);
    expect(profile.bundle.xcrossPrivateKeys['XCrossEntitlements'], isTrue);
  });

  group('per-file problems become issues, not failures', () {
    test('truncated main executable', () {
      final report = inspectPath(
        unsignedV209(
          runner: machO().sublist(0, 20),
        ).writeIpa(temp, 'truncated.ipa'),
      );
      expect(issueCodes(report), contains('inspect.macho_invalid'));
      expect(report.mainExecutable!.architectures, isEmpty);
    });

    test('missing executable and unreadable Info.plist', () {
      final files = Map.of(unsignedV209().files)
        ..remove('Runner')
        ..['Info.plist'] = Uint8List.fromList(utf8.encode('garbage'));
      final report = inspectPath(
        FixtureBundle('Runner.app', files).writeIpa(temp, 'broken.ipa'),
      );
      expect(issueCodes(report), contains('inspect.info_plist_unreadable'));
      expect(issueCodes(report), contains('inspect.executable_missing'));
      expect(report.bundle.bundleId, isNull);
      expect(report.bundle.infoPlistFormat, isNull);
      expect(report.issues.first.severity, IssueSeverity.error);
    });

    test('no launch screen at all', () {
      final files = Map.of(unsignedV209().files)
        ..['Info.plist'] = xmlPlist(baseInfoPlist(bundleId: 'a.b'));
      final report = inspectPath(
        FixtureBundle('Runner.app', files).writeIpa(temp, 'plain.ipa'),
      );
      expect(report.resources.launchScreen.kind, LaunchScreenKind.none);
      expect(issueCodes(report), contains('inspect.no_launch_screen'));
    });

    test(
      'framework Info.plist read FormatException records plist_unreadable',
      () {
        final source = FailingReadSource(
          MemorySource(unsignedV209().files),
          failPath: 'Frameworks/App.framework/Info.plist',
        );
        final report = inspectBundle(source);
        expect(
          report.issues.any(
            (i) =>
                i.code == 'inspect.plist_unreadable' &&
                i.path == 'Frameworks/App.framework/Info.plist',
          ),
          isTrue,
        );
      },
    );

    test(
      'omits allow-listed Info.plist keys with wrong JSON types from bundle.plist',
      () {
        final files = Map.of(unsignedV209().files)
          ..['Info.plist'] = xmlPlist({
            ...baseInfoPlist(bundleId: 'a.b'),
            'CFBundleIconName': 1,
            'UIBackgroundModes': 'fetch',
            'UILaunchScreen': 'not-a-dict',
            'UILaunchStoryboardName': 'LaunchScreen',
          });
        final report = inspectBundle(MemorySource(files));
        expect(report.bundle.plist.containsKey('CFBundleIconName'), isFalse);
        expect(report.bundle.plist.containsKey('UIBackgroundModes'), isFalse);
        expect(report.bundle.plist.containsKey('UILaunchScreen'), isFalse);
        expect(report.bundle.plist['UILaunchStoryboardName'], 'LaunchScreen');
        expect(
          JsonSchemaLite.inspectContract().validate(
            jsonDecode(encodeReportJson(report.toJson())),
          ),
          isEmpty,
        );
      },
    );
  });
}

@internal
final class FailingReadSource extends InspectSource {
  FailingReadSource(this._inner, {required this.failPath});

  final MemorySource _inner;
  final String failPath;

  @override
  InputKind get kind => _inner.kind;

  @override
  String get name => _inner.name;

  @override
  int? get sizeBytes => _inner.sizeBytes;

  @override
  String? get sha256Hex => _inner.sha256Hex;

  @override
  String get bundlePath => _inner.bundlePath;

  @override
  List<String> get files => _inner.files;

  @override
  List<String> get skippedSymlinks => _inner.skippedSymlinks;

  @override
  bool hasFile(String path) => _inner.hasFile(path);

  @override
  bool hasDirectory(String path) => _inner.hasDirectory(path);

  @override
  int? sizeOf(String path) => _inner.sizeOf(path);

  @override
  Uint8List? read(String path) {
    if (path == failPath) throw FormatException('cannot inflate $path');
    return _inner.read(path);
  }

  @override
  void close() => _inner.close();
}
