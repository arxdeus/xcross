// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:isolate';

import 'package:apple_developer_kit/composition/apple_host.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/anisette_provider.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/grandslam_endpoints.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/omnisette_provider.dart';
import 'package:apple_developer_kit/shared/grandslam/app_token_exchange.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_session_store.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/shared/posix_privileges.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/host/macos/macos_device_host.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';
import 'package:xcross/src/target/iphone/device/signing_http_client_factory.dart';
import 'package:xcross/src/target/iphone/device/signing_session_resolver.dart';

import 'test_log_output.dart';

void main() {
  final runner = ProcessRunner(
    stdinStream: const Stream.empty(),
    stdoutSink: testSink(),
    stderrSink: testSink(),
    MacOSHost(),
    log: testLog(),
  );

  group('saved Apple ID session provider', () {
    AnisetteProvider resolve(
      GrandSlamSession session, {
      String? anisetteUrlOverride,
    }) => SigningSessionResolver.anisetteForSession(
      session,
      anisetteUrlOverride: anisetteUrlOverride,
      createOmnisetteProvider: RecordingAnisetteProvider.new,
    );

    test('uses the recorded Omnisette URL for remote sessions', () {
      final provider = resolve(
        _session(
          anisetteProvider: kOmnisetteProviderId,
          url: 'https://om.example.test',
        ),
      );
      expect(
        (provider as RecordingAnisetteProvider).argument,
        'https://om.example.test',
      );
    });

    test('sessions without a provider use the default Omnisette server', () {
      final provider = resolve(_session());
      expect(
        (provider as RecordingAnisetteProvider).argument,
        kDefaultOmnisetteUrl,
      );
    });

    test('XCROSS_ANISETTE_URL redirects a remote session', () {
      final provider = resolve(
        _session(
          anisetteProvider: kOmnisetteProviderId,
          url: 'https://om.example.test',
        ),
        anisetteUrlOverride: 'https://self.example.test',
      );
      expect(
        (provider as RecordingAnisetteProvider).argument,
        'https://self.example.test',
      );
    });

    test('legacy local ADI sessions must sign in again', () {
      expect(
        () => resolve(_session(anisetteProvider: kLegacyAdiProviderId)),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('local Android ADI anisette'),
              contains('no longer supported'),
              contains('xcross auth --apple-id <email>'),
            ),
          ),
        ),
      );
    });

    test('sessions saved with an ADI directory must sign in again', () {
      final session = GrandSlamSession.fromJson({
        'username': 'legacy@example.com',
        'adsid': '1',
        'token': 'token',
        'expiryMs': DateTime.now()
            .toUtc()
            .add(const Duration(days: 1))
            .millisecondsSinceEpoch,
        'teamId': 'TEAM123',
        'adiLibraryDirectory': '/legacy/adi',
      });
      expect(
        () => resolve(session),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            contains('no longer supported'),
          ),
        ),
      );
    });

    test('unknown recorded providers are refused', () {
      expect(
        () => resolve(_session(anisetteProvider: 'future-thing')),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            contains('unknown anisette provider "future-thing"'),
          ),
        ),
      );
    });
  });

  test('always resolves the native backend', () async {
    expect(
      await DeviceBackend.resolve(
        Pymd(
          console: TestDeviceConsole(),
          localHttp: testLocalHttp(),
          runner,
          privileges: PosixPrivileges(runner),
          hostPolicy: MacOSDeviceHost(runner),
        ),
        hostServices: createMacOSAppleHostServices(
          runner.host as MacOSHostInterface,
          runner: runner,
          localeName: 'en_US',
        ),
        httpClients: const HttpSigningClientFactory(
          createClient: http.Client.new,
        ),
      ),
      isA<NativeBackend>(),
    );
  });

  test('rejects non-app inputs before provisioning mutates Apple state', () {
    final uri = Isolate.resolvePackageUriSync(
      Uri.parse('package:xcross/src/target/iphone/device/device_backend.dart'),
    )!;
    final source = File.fromUri(uri).readAsStringSync();
    final guard = source.indexOf(
      'in-process signer currently supports xcross-generated .app',
    );
    final provision = source.indexOf('await AscProvisioning(');

    expect(guard, greaterThanOrEqualTo(0));
    expect(provision, greaterThan(guard));
    expect(source, isNot(contains('ZsignCli')));
  });
}

GrandSlamSession _session({String? anisetteProvider, String? url}) =>
    GrandSlamSession(
      username: 'fixture@example.invalid',
      token: DeveloperServicesLoginToken(
        adsid: 'fixture',
        token: 'not-a-real-token',
        expiry: DateTime.utc(2099),
      ),
      teamId: 'FIXTURE',
      anisetteProvider: anisetteProvider,
      anisetteUrl: url,
    );

@internal
final class RecordingAnisetteProvider implements AnisetteProvider {
  RecordingAnisetteProvider(this.argument);

  final String argument;

  @override
  Future<Map<String, String>> fetchAnisetteHeaders() =>
      throw StateError('Provider construction must not fetch headers');

  @override
  Future<GrandSlamEndpoints> resolveGrandSlamEndpoints() =>
      throw StateError('Provider construction must not resolve endpoints');

  @override
  void close() {}
}
