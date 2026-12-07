// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:apple_developer_kit/composition/apple_host.dart';
import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_build_upload.dart';
import 'package:archive/archive.dart';
import 'package:args/command_runner.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/upload_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../log_fixture.dart';
import 'runtime_fixture.dart';

/// Host services for the machine running the test, so the real temporary
/// paths the tests write (`C:\...` on Windows) resolve as absolute paths.
AppleHostServices _nativeHostServices() {
  if (!Platform.isWindows) return testRuntime().appleHostServices;
  final host = WindowsHost();
  return createWindowsAppleHostServices(
    host,
    runner: ProcessRunner(
      host,
      log: testLog(),
      stdinStream: const Stream.empty(),
      stdoutSink: testByteSink(),
      stderrSink: testByteSink(),
    ),
    localeName: 'en_US',
  );
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('xcross-upload-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String plist(Map<String, Object> values) =>
      PropertyListSerialization.stringWithPropertyList(values);

  /// A fake CMS envelope: binary junk around the XML plist, which is all
  /// the inspection needs.
  List<int> profile({
    bool devices = false,
    bool getTaskAllow = false,
    String appId = 'TEAM.com.example.app',
  }) => [
    0x30,
    0x82,
    0x01,
    ...utf8.encode(
      plist({
        'Name': 'Example Profile',
        if (devices) 'ProvisionedDevices': ['00008030-0001'],
        'Entitlements': {
          'get-task-allow': getTaskAllow,
          'application-identifier': appId,
        },
      }),
    ),
    0x00,
    0xA0,
  ];

  String ipa({
    Map<String, Object>? info,
    List<int>? embedded,
    bool withProfile = true,
    List<String> apps = const ['Runner.app'],
  }) {
    final archive = Archive();
    for (final app in apps) {
      final infoBytes = utf8.encode(
        plist(
          info ??
              {
                'CFBundleIdentifier': 'com.example.app',
                'CFBundleShortVersionString': '1.2.3',
                'CFBundleVersion': '42',
              },
        ),
      );
      archive.add(ArchiveFile.bytes('Payload/$app/Info.plist', infoBytes));
      if (withProfile) {
        archive.add(
          ArchiveFile.bytes(
            'Payload/$app/embedded.mobileprovision',
            embedded ?? profile(),
          ),
        );
      }
    }
    final path = '${tmp.path}/App.ipa';
    File(path).writeAsBytesSync(ZipEncoder().encode(archive));
    return path;
  }

  group('inspectIpa', () {
    test('reads version metadata and notes missing export compliance', () {
      final info = UploadCommand.inspectIpa(ipa());
      expect(info.bundleId, 'com.example.app');
      expect(info.version, '1.2.3');
      expect(info.buildNumber, '42');
      expect(info.warnings, isEmpty);
      expect(info.notes.single, contains('ITSAppUsesNonExemptEncryption'));
    });

    test('no note when export compliance is declared', () {
      final info = UploadCommand.inspectIpa(
        ipa(
          info: {
            'CFBundleIdentifier': 'com.example.app',
            'CFBundleShortVersionString': '1',
            'CFBundleVersion': '1',
            'ITSAppUsesNonExemptEncryption': false,
          },
        ),
      );
      expect(info.notes, isEmpty);
    });

    test('warns about development and debuggable profiles', () {
      final info = UploadCommand.inspectIpa(
        ipa(embedded: profile(devices: true, getTaskAllow: true)),
      );
      expect(info.warnings, hasLength(2));
      expect(info.warnings.first, contains('development or ad-hoc'));
      expect(info.warnings.last, contains('get-task-allow'));
    });

    test('warns when the profile is for another bundle', () {
      final info = UploadCommand.inspectIpa(
        ipa(embedded: profile(appId: 'TEAM.com.other')),
      );
      expect(info.warnings.single, contains('com.other'));
    });

    test('accepts a wildcard profile that covers the bundle', () {
      final info = UploadCommand.inspectIpa(
        ipa(embedded: profile(appId: 'TEAM.com.example.*')),
      );
      expect(info.warnings, isEmpty);
    });

    test('rejects an unsigned app', () {
      expect(
        () => UploadCommand.inspectIpa(ipa(withProfile: false)),
        throwsA(isA<XcrossError>()),
      );
    });

    test('rejects more than one app in Payload', () {
      expect(
        () => UploadCommand.inspectIpa(ipa(apps: ['A.app', 'B.app'])),
        throwsA(
          isA<XcrossError>().having((e) => e.message, 'message', contains('2')),
        ),
      );
    });

    test('rejects a missing CFBundleVersion', () {
      expect(
        () => UploadCommand.inspectIpa(
          ipa(
            info: {
              'CFBundleIdentifier': 'com.example.app',
              'CFBundleShortVersionString': '1',
            },
          ),
        ),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('CFBundleVersion'),
          ),
        ),
      );
    });

    test('rejects a file that is not a zip', () {
      final path = '${tmp.path}/junk.ipa';
      File(path).writeAsStringSync('not a zip');
      expect(() => UploadCommand.inspectIpa(path), throwsA(isA<XcrossError>()));
    });
  });

  group('command', () {
    late String credentialsPath;

    setUp(() {
      final keyPair = CryptoUtils.generateEcKeyPair();
      final key = File('${tmp.path}/AuthKey_K.p8')
        ..writeAsStringSync(
          CryptoUtils.encodeEcPrivateKeyToPem(
            keyPair.privateKey as ECPrivateKey,
          ),
        );
      credentialsPath = '${tmp.path}/appstoreconnect.json';
      File(credentialsPath).writeAsStringSync(
        jsonEncode({
          'issuerId': 'issuer',
          'keyId': 'K',
          'privateKeyPath': key.path,
        }),
      );
    });

    ({List<http.Request> log, List<String> output, CommandRunner<void> runner})
    harness({List<Object> apps = const [], String finalState = 'COMPLETE'}) {
      final log = <http.Request>[];
      final logger = testLog();
      final client = MockClient((request) async {
        log.add(request);
        http.Response json(Object body, [int status = 200]) =>
            http.Response(jsonEncode(body), status);
        if (request.url.host == 'storage.example') {
          return http.Response('', 200);
        }
        return switch ((request.method, request.url.path)) {
          ('GET', '/v1/apps') => json({'data': apps}),
          ('POST', '/v1/buildUploads') => json({
            'data': {'id': 'UP1'},
          }, 201),
          ('POST', '/v1/buildUploadFiles') => json({
            'data': {
              'id': 'F1',
              'attributes': {
                'uploadOperations': [
                  {
                    'method': 'PUT',
                    'url': 'https://storage.example/p1',
                    'offset': 0,
                    'length': File('${tmp.path}/App.ipa').lengthSync(),
                  },
                ],
              },
            },
          }, 201),
          ('PATCH', _) => json({
            'data': {'id': 'F1'},
          }),
          ('GET', '/v1/buildUploads/UP1') => json({
            'data': {
              'id': 'UP1',
              'attributes': {
                'state': {
                  'state': finalState,
                  'errors': [
                    if (finalState == 'FAILED')
                      {'code': 'ITMS-90161', 'description': 'Invalid profile.'},
                  ],
                },
              },
            },
          }),
          _ => throw StateError('unexpected ${request.url.path}'),
        };
      });
      final command = UploadCommand(
        log: logger,
        hostServices: _nativeHostServices(),
        createHttpClient: () => client,
        credentialsPath: credentialsPath,
        createUploader: (credentials, client) => AscBuildUploader(
          credentials,
          httpClient: client,
          pollInterval: Duration.zero,
          sleep: (_) async {},
        ),
      );
      final runner = CommandRunner<void>('xcross', '')..addCommand(command);
      return (
        log: log,
        output: (logger.output as TestLogOutput).messages,
        runner: runner,
      );
    }

    const app = {
      'id': 'APP1',
      'attributes': {'bundleId': 'com.example.app'},
    };

    test('uploads, waits and points at TestFlight', () async {
      final h = harness(apps: [app]);
      await h.runner.run(['upload', ipa()]);
      expect(
        h.log.map((r) => '${r.method} ${r.url.path}'),
        containsAllInOrder([
          'GET /v1/apps',
          'POST /v1/buildUploads',
          'PUT /p1',
          'PATCH /v1/buildUploadFiles/F1',
          'GET /v1/buildUploads/UP1',
        ]),
      );
      final text = h.output.join('\n');
      expect(text, contains('UP1'));
      expect(text, contains('upload complete'));
      expect(text, contains('build processing and availability are separate'));
      expect(text, isNot(contains(') processed')));
      expect(text, contains('/apps/APP1/testflight'));
      expect(text, contains('ITSAppUsesNonExemptEncryption'));
    });

    test('--app-id skips the lookup', () async {
      final h = harness();
      await h.runner.run(['upload', ipa(), '--app-id', 'APP9']);
      expect(h.log.map((r) => r.url.path), isNot(contains('/v1/apps')));
    });

    test('--dry-run looks up the app but uploads nothing', () async {
      final h = harness(apps: [app]);
      await h.runner.run(['upload', ipa(), '--dry-run']);
      expect(h.log.map((r) => r.url.path), ['/v1/apps']);
    });

    test('explains a missing app record', () async {
      final h = harness();
      await expectLater(
        h.runner.run(['upload', ipa()]),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('cannot create app records'),
          ),
        ),
      );
    });

    test('a rejected build fails with Apple errors', () async {
      final h = harness(apps: [app], finalState: 'FAILED');
      await expectLater(
        h.runner.run(['upload', ipa()]),
        throwsA(
          isA<AscBuildUploadFailed>().having(
            (e) => e.message,
            'message',
            contains('ITMS-90161'),
          ),
        ),
      );
    });

    test('rejects a malformed --app-id before any request', () async {
      final h = harness(apps: [app]);
      await expectLater(
        h.runner.run(['upload', ipa(), '--app-id', '../apps']),
        throwsA(isA<UsageException>()),
      );
      expect(h.log, isEmpty);
    });

    test('requires exactly one ipa path', () async {
      final h = harness(apps: [app]);
      await expectLater(
        h.runner.run(['upload']),
        throwsA(isA<UsageException>()),
      );
    });

    test('fails clearly without an API key', () async {
      File(credentialsPath).deleteSync();
      final h = harness(apps: [app]);
      await expectLater(
        h.runner.run(['upload', ipa()]),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('xcross auth --issuer-id'),
          ),
        ),
      );
      expect(h.log, isEmpty);
    });
  });
}
