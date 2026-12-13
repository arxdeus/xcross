// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_build_upload.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import '../support/host_services.dart';

void main() {
  late Directory tmp;
  late AscCredentials credentials;
  late File ipa;
  late List<int> bytes;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('xcross_asc_upload-');
    final keyPair = CryptoUtils.generateEcKeyPair();
    final keyFile = File('${tmp.path}/AuthKey_TESTKEY123.p8');
    await keyFile.writeAsString(
      CryptoUtils.encodeEcPrivateKeyToPem(keyPair.privateKey as ECPrivateKey),
    );
    credentials = AscCredentials(
      hostServices: testHostServices,
      issuerId: 'issuer-1234',
      keyId: 'TESTKEY123',
      privateKeyPath: keyFile.path,
    );
    bytes = List<int>.generate(1000, (i) => i % 251);
    ipa = File('${tmp.path}/Runner.ipa')..writeAsBytesSync(bytes);
  });

  tearDown(() => tmp.delete(recursive: true));

  Map<String, dynamic> op(int offset, int length, int part) => {
    'method': 'PUT',
    'url': 'https://storage.example/part$part?sig=secret',
    'offset': offset,
    'length': length,
    'partNumber': part,
    'requestHeaders': [
      {'name': 'Content-Type', 'value': 'application/octet-stream'},
      {'name': 'Authorization', 'value': 'Bearer should-not-leak'},
    ],
  };

  http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  Map<String, dynamic> status(String state, {List<Object> errors = const []}) =>
      {
        'data': {
          'id': 'UP1',
          'attributes': {
            'state': {
              'state': state,
              'errors': errors,
              'warnings': [
                {'code': 'W1', 'description': 'a warning'},
              ],
            },
          },
        },
      };

  /// A fake App Store Connect plus storage backend. [states] are returned by
  /// successive status polls; [partFailures] makes the first N part PUTs fail.
  ({MockClient client, List<http.Request> log}) fake({
    List<String> states = const ['PROCESSING', 'COMPLETE'],
    int partFailures = 0,
    List<Map<String, dynamic>>? operations,
    List<Object> errors = const [],
  }) {
    final log = <http.Request>[];
    var polls = 0;
    var failures = partFailures;
    final client = MockClient((request) async {
      log.add(request);
      final path = request.url.path;
      if (request.url.host == 'storage.example') {
        if (failures > 0) {
          failures--;
          return http.Response('', 503);
        }
        return http.Response('', 200);
      }
      return switch ((request.method, path)) {
        ('POST', '/v1/buildUploads') => json({
          'data': {'id': 'UP1', 'type': 'buildUploads'},
        }, 201),
        ('POST', '/v1/buildUploadFiles') => json({
          'data': {
            'id': 'F1',
            'attributes': {
              'uploadOperations':
                  operations ?? [op(0, 600, 1), op(600, 400, 2)],
            },
          },
        }, 201),
        ('PATCH', '/v1/buildUploadFiles/F1') => json({
          'data': {'id': 'F1'},
        }),
        ('GET', '/v1/buildUploads/UP1') => json(
          status(
            states[polls < states.length ? polls++ : states.length - 1],
            errors: errors,
          ),
        ),
        _ => throw StateError('unexpected ${request.method} $path'),
      };
    });
    return (client: client, log: log);
  }

  AscBuildUploader uploader(http.Client client) => AscBuildUploader(
    credentials,
    httpClient: client,
    pollInterval: Duration.zero,
    retryDelay: Duration.zero,
    sleep: (_) async {},
  );

  test('runs the documented request sequence and commits the MD5', () async {
    final f = fake();
    final events = <AscBuildUploadEvent>[];
    final result = await uploader(f.client).upload(
      ipa: ipa,
      appId: 'APP1',
      version: '1.2.3',
      buildNumber: '42',
      onEvent: events.add,
    );

    expect(result.state, 'COMPLETE');
    expect(result.warnings, ['W1: a warning']);
    expect(
      [for (final r in f.log) '${r.method} ${r.url.path}'],
      [
        'POST /v1/buildUploads',
        'POST /v1/buildUploadFiles',
        'PUT /part1',
        'PUT /part2',
        'PATCH /v1/buildUploadFiles/F1',
        'GET /v1/buildUploads/UP1',
        'GET /v1/buildUploads/UP1',
      ],
    );

    final create = jsonDecode(f.log[0].body) as Map;
    expect(create['data'], {
      'type': 'buildUploads',
      'attributes': {
        'cfBundleShortVersionString': '1.2.3',
        'cfBundleVersion': '42',
        'platform': 'IOS',
      },
      'relationships': {
        'app': {
          'data': {'type': 'apps', 'id': 'APP1'},
        },
      },
    });
    final reserve = jsonDecode(f.log[1].body) as Map<String, dynamic>;
    final reserveData = reserve['data'] as Map<String, dynamic>;
    expect(reserveData['attributes'], {
      'assetType': 'ASSET',
      'fileName': 'Runner.ipa',
      'fileSize': 1000,
      'uti': 'com.apple.ipa',
    });
    expect(reserveData['relationships'], {
      'buildUpload': {
        'data': {'type': 'buildUploads', 'id': 'UP1'},
      },
    });

    final commit = jsonDecode(f.log[4].body) as Map<String, dynamic>;
    expect((commit['data'] as Map)['attributes'], {
      'uploaded': true,
      'sourceFileChecksums': {
        'file': {'hash': md5.convert(bytes).toString(), 'algorithm': 'MD5'},
      },
    });
    expect(events.whereType<AscBuildUploadCreated>().single.uploadId, 'UP1');
    expect(events.whereType<AscBuildUploadPartSent>().last.total, 2);
  });

  test('sends each byte range without the Authorization header', () async {
    final f = fake();
    await uploader(
      f.client,
    ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1');
    final parts = f.log.where((r) => r.url.host == 'storage.example').toList();
    expect(parts[0].bodyBytes, bytes.sublist(0, 600));
    expect(parts[1].bodyBytes, bytes.sublist(600));
    for (final part in parts) {
      expect(
        part.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('authorization')),
      );
      expect(part.headers['Content-Type'], 'application/octet-stream');
    }
    for (final api in f.log.where((r) => r.url.host != 'storage.example')) {
      expect(api.headers['Authorization'], startsWith('Bearer '));
    }
  });

  test('counts confirmed bytes once after retries in reverse order', () async {
    final f = fake(
      partFailures: 2,
      operations: [op(600, 400, 2), op(0, 600, 1)],
    );
    final events = <AscBuildUploadEvent>[];
    final result = await uploader(f.client).upload(
      ipa: ipa,
      appId: 'APP1',
      version: '1',
      buildNumber: '1',
      onEvent: events.add,
    );
    expect(result.state, 'COMPLETE');
    expect(f.log.where((r) => r.url.path == '/part2'), hasLength(3));
    expect(
      events.whereType<AscBuildUploadPartSent>().map(
        (e) => (e.completed, e.bytesSent, e.totalBytes),
      ),
      [(1, 400, 1000), (2, 1000, 1000)],
    );
  });

  test(
    'gives up on a part after the retry budget without leaking the URL',
    () async {
      final f = fake(partFailures: 100);
      final events = <AscBuildUploadEvent>[];
      await expectLater(
        uploader(f.client).upload(
          ipa: ipa,
          appId: 'APP1',
          version: '1',
          buildNumber: '1',
          onEvent: events.add,
        ),
        throwsA(
          isA<AppleError>()
              .having((e) => e.message, 'message', contains('part 1'))
              .having((e) => e.message, 'message', isNot(contains('sig='))),
        ),
      );
      expect(f.log.where((r) => r.url.path == '/part1'), hasLength(4));
      expect(events.whereType<AscBuildUploadPartSent>(), isEmpty);
      expect(f.log.where((r) => r.method == 'PATCH'), isEmpty);
    },
  );

  test('rejects an operation range outside the file', () async {
    final f = fake(operations: [op(900, 400, 1)]);
    await expectLater(
      uploader(
        f.client,
      ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1'),
      throwsA(isA<AppleError>()),
    );
  });

  for (final (label, operations) in <(String, List<Map<String, dynamic>>)>[
    ('gap', [op(0, 400, 1), op(500, 500, 2)]),
    ('overlap', [op(0, 600, 1), op(500, 500, 2)]),
    ('short plan', [op(0, 900, 1)]),
    ('empty range', [op(0, 0, 1), op(0, 1000, 2)]),
    (
      'fractional range',
      [
        {...op(0, 1000, 1), 'offset': 0.5},
      ],
    ),
    (
      'a plain http part URL',
      [
        {...op(0, 1000, 1), 'url': 'http://storage.example/part1'},
      ],
    ),
    (
      'a part URL without host',
      [
        {...op(0, 1000, 1), 'url': 'https:///part1'},
      ],
    ),
  ]) {
    test('rejects $label before sending any bytes', () async {
      final f = fake(operations: operations);
      await expectLater(
        uploader(
          f.client,
        ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1'),
        throwsA(isA<AppleError>()),
      );
      expect(f.log.where((r) => r.url.host == 'storage.example'), isEmpty);
      expect(f.log.where((r) => r.method == 'PATCH'), isEmpty);
    });
  }

  test('storage exceptions never expose signed URLs', () async {
    final f = fake();
    final client = MockClient((request) async {
      if (request.url.host == 'storage.example') {
        throw http.ClientException('failed at ${request.url}', request.url);
      }
      final response = await http.Response.fromStream(
        await f.client.send(
          http.Request(request.method, request.url)
            ..headers.addAll(request.headers)
            ..bodyBytes = request.bodyBytes,
        ),
      );
      return response;
    });
    await expectLater(
      uploader(
        client,
      ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1'),
      throwsA(
        isA<AppleError>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('network error'),
            isNot(contains('secret')),
            isNot(contains('storage.example')),
          ),
        ),
      ),
    );
  });

  test('bounds a storage response body that never finishes', () async {
    final f = fake();
    final body = StreamController<List<int>>();
    final client = MockClient.streaming((request, stream) async {
      final bodyBytes = await stream.toBytes();
      if (request.url.host == 'storage.example') {
        return http.StreamedResponse(body.stream, 200);
      }
      final response = await f.client.send(
        http.Request(request.method, request.url)
          ..headers.addAll(request.headers)
          ..bodyBytes = bodyBytes,
      );
      return response;
    });
    try {
      await expectLater(
        AscBuildUploader(
          credentials,
          httpClient: client,
          maxPartAttempts: 1,
          requestTimeout: const Duration(milliseconds: 20),
        ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1'),
        throwsA(
          isA<AppleError>().having(
            (e) => e.message,
            'message',
            contains('timed out'),
          ),
        ),
      );
    } finally {
      await body.close();
    }
  });

  test('bounds API response waits', () async {
    final client = MockClient((_) => Completer<http.Response>().future);
    await expectLater(
      AscBuildUploader(
        credentials,
        httpClient: client,
        requestTimeout: const Duration(milliseconds: 20),
      ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1'),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('a FAILED state carries Apple errors', () async {
    final f = fake(
      states: ['PROCESSING', 'FAILED'],
      errors: [
        {'code': 'ITMS-90035', 'description': 'Invalid Signature.'},
      ],
    );
    await expectLater(
      uploader(
        f.client,
      ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1'),
      throwsA(
        isA<AscBuildUploadFailed>()
            .having((e) => e.errors, 'errors', [
              'ITMS-90035: Invalid Signature.',
            ])
            .having((e) => e.message, 'message', contains('ITMS-90035')),
      ),
    );
  });

  test('times out while still processing', () async {
    final f = fake(states: ['PROCESSING']);
    var clock = DateTime(2026);
    final upload = AscBuildUploader(
      credentials,
      httpClient: f.client,
      pollInterval: const Duration(minutes: 1),
      sleep: (d) async => clock = clock.add(d),
      now: () => clock,
    );
    await expectLater(
      upload.upload(
        ipa: ipa,
        appId: 'APP1',
        version: '1',
        buildNumber: '1',
        timeout: const Duration(minutes: 3),
      ),
      throwsA(
        isA<AscBuildUploadTimedOut>().having(
          (e) => e.state,
          'state',
          'PROCESSING',
        ),
      ),
    );
    expect(f.log.where((r) => r.method == 'GET'), hasLength(4));
  });

  test('without wait returns the first status', () async {
    final f = fake(states: ['PROCESSING']);
    final result = await uploader(f.client).upload(
      ipa: ipa,
      appId: 'APP1',
      version: '1',
      buildNumber: '1',
      wait: false,
    );
    expect(result.state, 'PROCESSING');
    expect(result.uploadId, 'UP1');
  });

  test('a failed create surfaces Apple detail and is not retried', () async {
    final log = <http.Request>[];
    final client = MockClient((request) async {
      log.add(request);
      return json({
        'errors': [
          {'detail': 'The bundle version must be higher.'},
        ],
      }, 409);
    });
    await expectLater(
      uploader(
        client,
      ).upload(ipa: ipa, appId: 'APP1', version: '1', buildNumber: '1'),
      throwsA(
        isA<AppleApiError>()
            .having((e) => e.statusCode, 'status', 409)
            .having((e) => e.message, 'message', contains('must be higher')),
      ),
    );
    expect(log, hasLength(1));
  });

  group('findAppId', () {
    test('picks the exact bundle id match', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/v1/apps');
        expect(
          request.url.queryParameters['filter[bundleId]'],
          'com.example.App',
        );
        return json({
          'data': [
            {
              'id': 'X',
              'attributes': {'bundleId': 'com.example.App.Other'},
            },
            {
              'id': 'A',
              'attributes': {'bundleId': 'com.example.App'},
            },
          ],
        });
      });
      expect(await uploader(client).findAppId('com.example.App'), 'A');
    });

    test('returns null when there is no app record', () async {
      final client = MockClient((_) async => json({'data': <Object>[]}));
      expect(await uploader(client).findAppId('com.example.App'), isNull);
    });
  });
}
