// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:apple_developer_kit/composition/apple_host.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/distribution_method.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/auth/signing_session.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/iphone/device/distribution_signer.dart';
import 'package:xcross/src/target/iphone/device/signing_http_client_factory.dart';
import 'package:xcross/src/target/iphone/device/signing_session_resolver.dart';

import 'test_log_output.dart';

@internal
final class FixedDistributionSessions implements DistributionSessionProvider {
  FixedDistributionSessions(this.session);
  final DistributionSession session;
  int calls = 0;

  @override
  Future<DistributionSession> resolve() async {
    calls++;
    return session;
  }
}

void main() {
  group('distribution profile binding', () {
    Map<String, Object?> profile({
      String appId = 'PREFIX.com.example.app',
      bool debug = false,
      bool enterprise = false,
      Object? devices,
    }) => {
      'ApplicationIdentifierPrefix': ['PREFIX'],
      'Entitlements': {
        'application-identifier': appId,
        'get-task-allow': debug,
      },
      if (enterprise) 'ProvisionsAllDevices': true,
      'ProvisionedDevices': ?devices,
    };

    void validate(Map<String, Object?> value, DistributionMethod method) =>
        validateDistributionProfile(
          profile: value,
          bundleId: 'com.example.app',
          method: method,
        );

    test('accepts exact App Store and Ad Hoc profiles', () {
      validate(profile(), DistributionMethod.appStore);
      validate(profile(devices: ['DEVICE']), DistributionMethod.adHoc);
    });

    for (final appId in [
      'PREFIX.com.example.other',
      'PREFIX.com.example.*',
      'OTHER.com.example.app',
    ]) {
      test('rejects mismatched application identifier $appId', () {
        expect(
          () => validate(profile(appId: appId), DistributionMethod.appStore),
          throwsA(isA<AppleError>()),
        );
      });
    }

    for (final method in DistributionMethod.values) {
      test('rejects development and enterprise for ${method.name}', () {
        expect(
          () => validate(profile(debug: true, devices: ['DEVICE']), method),
          throwsA(isA<AppleError>()),
        );
        expect(
          () => validate(profile(enterprise: true), method),
          throwsA(isA<AppleError>()),
        );
      });
    }

    test('App Store rejects device lists even if empty', () {
      for (final devices in [
        <Object?>[],
        ['DEVICE'],
      ]) {
        expect(
          () =>
              validate(profile(devices: devices), DistributionMethod.appStore),
          throwsA(isA<AppleError>()),
        );
      }
    });

    test('Ad Hoc requires a nonempty valid device list', () {
      for (final devices in [
        null,
        <Object?>[],
        [''],
        [123],
        'DEVICE',
      ]) {
        expect(
          () => validate(profile(devices: devices), DistributionMethod.adHoc),
          throwsA(isA<AppleError>()),
        );
      }
    });
  });

  group('distribution paths', () {
    const identity = SigningIdentity(
      identityId: 'ISSUER',
      identityDir: '/cfg/signing/appstoreconnect-ISSUER/identity',
    );

    test('live beside the development identity, per method', () {
      const account = '/cfg/signing/appstoreconnect-ISSUER';
      expect(identity.accountDir, account);
      expect(
        identity.distributionIdentityDir,
        p.join(account, 'distribution', 'identity'),
      );
      expect(
        identity.distributionProfilesDir(DistributionMethod.appStore),
        p.join(account, 'distribution', 'profiles', 'app-store'),
      );
      expect(
        identity.distributionProfilesDir(DistributionMethod.adHoc),
        p.join(account, 'distribution', 'profiles', 'ad-hoc'),
      );
      expect(identity.profilesDir, p.join(account, 'profiles'));
    });
  });

  group('distribution signing', testOn: '!windows', () {
    late Directory fixture;
    late MacOSHost host;
    late String app;
    late DistributionSigner Function(DistributionSessionProvider) signerFor;

    SigningIdentity identity() => SigningIdentity(
      identityId: 'ISSUER',
      identityDir: p.join(
        fixture.path,
        'signing',
        'appstoreconnect-ISSUER',
        'identity',
      ),
    );

    void writePlist(String bundle, String id) {
      Directory(bundle).createSync(recursive: true);
      File(p.join(bundle, 'Info.plist')).writeAsStringSync(
        '<plist><dict><key>CFBundleIdentifier</key>'
        '<string>$id</string></dict></plist>',
      );
    }

    setUp(() {
      fixture = Directory.systemTemp.createTempSync('distribution-sign-');
      host = MacOSHost(
        environment: {'HOME': fixture.path},
        currentDirectory: fixture.path,
        temporaryDirectory: fixture.path,
      );
      app = p.join(fixture.path, 'Runner.app');
      writePlist(app, 'com.example.app');
      // A saved development choice must not leak into distribution.
      File(
        p.join(fixture.path, 'xcross_project.yaml'),
      ).writeAsStringSync('bundle_id: prefixed\n');
      final runner = ProcessRunner(
        stdinStream: const Stream.empty(),
        stdoutSink: testSink(),
        stderrSink: testSink(),
        host,
        log: testLog(),
      );
      signerFor = (sessions) => DistributionSigner(
        host: host,
        hostServices: createMacOSAppleHostServices(
          host,
          runner: runner,
          localeName: 'en_US',
        ),
        log: runner.log,
        sessions: sessions,
      );
    });
    tearDown(() => fixture.deleteSync(recursive: true));

    test('offline without cached material names the real-id profile', () async {
      final sessions = FixedDistributionSessions(
        DistributionSession(identity: identity(), client: null),
      );
      final expected = p.join(
        identity().distributionProfilesDir(DistributionMethod.appStore),
        'com.example.app',
      );
      await expectLater(
        signerFor(sessions).sign(
          app,
          bundleId: 'com.example.app',
          method: DistributionMethod.appStore,
        ),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('XCROSS_OFFLINE is set'),
              contains('App Store'),
              contains('"com.example.app"'),
              isNot(contains('XCR-')),
            ),
          ),
        ),
      );
      expect(sessions.calls, 1);
      // Profiles are looked up under the method's tree, cert/key first.
      expect(expected, contains(p.join('profiles', 'app-store')));
    });

    test('keeps the real bundle id when an earlier run qualified it', () async {
      writePlist(app, 'XCR-ISSUER.com.example.app');
      final sessions = FixedDistributionSessions(
        DistributionSession(identity: identity(), client: null),
      );
      await expectLater(
        signerFor(sessions).sign(
          app,
          bundleId: 'com.example.app',
          method: DistributionMethod.adHoc,
        ),
        throwsA(isA<XcrossError>()),
      );
      expect(
        File(p.join(app, 'Info.plist')).readAsStringSync(),
        contains('<string>com.example.app</string>'),
      );
    });

    for (final folder in ['PlugIns', 'Extensions']) {
      test(
        'rejects an extension in $folder not nested under the app id',
        () async {
          writePlist(p.join(app, folder, 'Share.appex'), 'com.other.share');
          final sessions = FixedDistributionSessions(
            DistributionSession(identity: identity(), client: null),
          );
          await expectLater(
            signerFor(sessions).sign(
              app,
              bundleId: 'com.example.app',
              method: DistributionMethod.appStore,
            ),
            throwsA(
              isA<XcrossError>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains('Share.appex'),
                  contains('"com.other.share"'),
                  contains('"com.example.app.<suffix>"'),
                ),
              ),
            ),
          );
          expect(sessions.calls, 0, reason: 'fails before contacting Apple');
        },
      );
    }

    test('an Apple ID only account gets the API key instructions', () async {
      final runner = ProcessRunner(
        stdinStream: const Stream.empty(),
        stdoutSink: testSink(),
        stderrSink: testSink(),
        host,
        log: testLog(),
      );
      final resolver = DistributionSessionResolver(
        hostServices: createMacOSAppleHostServices(
          host,
          runner: runner,
          localeName: 'en_US',
        ),
        httpClients: const HttpSigningClientFactory(
          createClient: http.Client.new,
        ),
      );
      await expectLater(
        resolver.resolve(),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('needs an App Store Connect API key'),
              contains('xcross auth --issuer-id <id> --key-id <id>'),
            ),
          ),
        ),
      );
    });
  });
}
