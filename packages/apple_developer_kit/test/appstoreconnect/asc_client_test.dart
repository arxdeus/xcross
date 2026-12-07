// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import '../support/host_services.dart';

void main() {
  late Directory tmp;
  late AscCredentials credentials;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('xcross_asc_client-');
    // A throwaway EC keypair stands in for a real Apple .p8 key: these tests
    // never reach Apple, they only check what the client sends and accepts.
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
  });

  tearDown(() => tmp.delete(recursive: true));

  Map<String, dynamic> bundle(String id, String identifier) => {
    'id': id,
    'attributes': {'identifier': identifier, 'name': identifier},
  };

  test(
    'development recovery excludes distribution and unknown certificate types across pages',
    () async {
      var calls = 0;
      final client = AscClient(
        credentials,
        httpClient: MockClient((request) async {
          calls++;
          if (calls == 1) {
            expect(
              request.url.queryParameters['filter[certificateType]'],
              'DEVELOPMENT,IOS_DEVELOPMENT',
            );
          }
          return http.Response(
            jsonEncode({
              'data': [
                for (final type
                    in calls == 1
                        ? [
                            'DISTRIBUTION',
                            'DEVELOPMENT',
                            'IOS_DISTRIBUTION',
                            'UNKNOWN',
                          ]
                        : ['IOS_DEVELOPMENT', 'MAC_APP_DISTRIBUTION'])
                  {
                    'id': type,
                    'attributes': {'certificateType': type},
                  },
                {'id': 'missing-type', 'attributes': <String, Object?>{}},
              ],
              'links': {
                'next': calls == 1
                    ? 'https://api.appstoreconnect.apple.com/v1/certificates?cursor=2'
                    : null,
              },
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);
      expect(await client.listCertificateIds(), [
        'DEVELOPMENT',
        'IOS_DEVELOPMENT',
      ]);
      expect(calls, 2);
    },
  );

  test('listDevices follows every page', () async {
    var calls = 0;
    final client = AscClient(
      credentials,
      httpClient: MockClient((request) async {
        calls++;
        return http.Response(
          jsonEncode({
            'data': [
              {
                'id': 'd$calls',
                'attributes': {
                  'udid': 'u$calls',
                  'name': 'phone',
                  'status': 'ENABLED',
                  'deviceClass': 'IPHONE',
                },
              },
            ],
            'links': {
              'next': calls < 3
                  ? 'https://api.appstoreconnect.apple.com/v1/devices?cursor=${calls + 1}'
                  : null,
            },
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    expect((await client.listDevices()).map((d) => d.id), ['d1', 'd2', 'd3']);
    expect(calls, 3);
  });

  test('pagination refuses to send credentials off origin', () async {
    var calls = 0;
    final client = AscClient(
      credentials,
      httpClient: MockClient((request) async {
        calls++;
        return http.Response(
          jsonEncode({
            'data': <Object?>[],
            'links': {'next': 'https://example.com/v1/devices'},
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    await expectLater(client.listDevices(), throwsA(isA<AppleError>()));
    expect(calls, 1);
  });

  group('findBundleId', () {
    test('picks the exact match out of a prefix-matched page', () async {
      // Apple treats filter[identifier] as a prefix match, so an app's query
      // also returns its extensions. Taking the first row would sign the app
      // with an extension's App ID.
      final client = AscClient(
        credentials,
        httpClient: MockClient((request) async {
          expect(request.url.path, '/v1/bundleIds');
          return http.Response(
            jsonEncode({
              'data': [
                bundle('EXT1', 'com.example.App.ActionExtension'),
                bundle('APP', 'com.example.App'),
                bundle('EXT2', 'com.example.App.Share-Extension'),
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);

      final found = await client.findBundleId('com.example.App');

      expect(found?.id, 'APP');
      expect(found?.identifier, 'com.example.App');
    });

    test('resolves an extension id that shares the app prefix', () async {
      final client = AscClient(
        credentials,
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': [
                bundle('EXT1', 'com.example.App.ActionExtension'),
                bundle('EXT2', 'com.example.App.Share-Extension'),
              ],
            }),
            200,
          ),
        ),
      );
      addTearDown(client.close);

      final found = await client.findBundleId(
        'com.example.App.Share-Extension',
      );

      expect(found?.id, 'EXT2');
    });

    test('returns null when only prefix neighbours come back', () async {
      final client = AscClient(
        credentials,
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': [bundle('EXT1', 'com.example.App.ActionExtension')],
            }),
            200,
          ),
        ),
      );
      addTearDown(client.close);

      // Registering must not be skipped just because a longer id exists.
      expect(await client.findBundleId('com.example.App'), isNull);
    });
  });

  group('App Groups', () {
    // App Groups are unreachable with an API key, and this is a property of
    // Apple's APIs rather than a transient failure. Each route was checked
    // against a live key: api.appstoreconnect.apple.com 404s /appGroups, the
    // APP_GROUPS capability cannot name a group, the resulting profile grants
    // an empty application-groups array, and developerservices2 (which does
    // expose App Groups) refuses API keys outright. So the client must report
    // the limitation without spending a request on it.
    test('reports App Groups as unsupported without any request', () async {
      var called = false;
      final client = AscClient(
        credentials,
        httpClient: MockClient((_) async {
          called = true;
          return http.Response('{}', 200);
        }),
      );
      addTearDown(client.close);

      await expectLater(
        client.findAppGroup('group.com.example.Shared'),
        throwsA(isA<AppGroupsUnsupported>()),
      );
      await expectLater(
        client.registerAppGroup(
          identifier: 'group.com.example.Shared',
          name: 'Shared',
        ),
        throwsA(isA<AppGroupsUnsupported>()),
      );
      await expectLater(
        client.assignAppGroups(
          bundleIdResourceId: 'APP',
          appGroupResourceIds: const ['GROUP'],
        ),
        throwsA(isA<AppGroupsUnsupported>()),
      );
      expect(called, isFalse, reason: 'no API can satisfy this');
    });

    test('names the Apple ID sign-in that does work', () async {
      final client = AscClient(
        credentials,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(client.close);

      await expectLater(
        client.findAppGroup('group.com.example.Shared'),
        throwsA(
          isA<AppGroupsUnsupported>().having(
            (error) => error.toString(),
            'message',
            contains('xcross auth --apple-id'),
          ),
        ),
      );
    });
  });

  group('enableCapability', () {
    AscClient capabilityClient({
      required int createStatus,
      Set<String> enabledAfter = const {},
      List<Map<String, dynamic>>? creates,
    }) => AscClient(
      credentials,
      httpClient: MockClient((request) async {
        if (request.method == 'GET') {
          expect(request.url.path, '/v1/bundleIds/APP/bundleIdCapabilities');
          return http.Response(
            jsonEncode({
              'data': [
                for (final type in enabledAfter)
                  {
                    'id': 'APP_$type',
                    'attributes': {'capabilityType': type},
                  },
              ],
            }),
            200,
          );
        }
        expect(request.url.path, '/v1/bundleIdCapabilities');
        creates?.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode({
            'errors': [
              if (createStatus == 409) {'detail': 'conflict'},
            ],
          }),
          createStatus,
        );
      }),
    );

    test('sends only the public bundleId relationship', () async {
      final creates = <Map<String, dynamic>>[];
      final client = capabilityClient(createStatus: 201, creates: creates);
      addTearDown(client.close);

      await client.enableCapability(
        bundleIdResourceId: 'APP',
        capabilityType: 'HEALTHKIT',
      );

      final data = creates.single['data'] as Map<String, dynamic>;
      expect((data['relationships'] as Map).keys, ['bundleId']);
    });

    test('accepts a conflict for a capability that is already on', () async {
      final client = capabilityClient(
        createStatus: 409,
        enabledAfter: {'HEALTHKIT'},
      );
      addTearDown(client.close);

      await client.enableCapability(
        bundleIdResourceId: 'APP',
        capabilityType: 'HEALTHKIT',
      );
    });

    test('reports a conflict that left the capability off', () async {
      final client = capabilityClient(createStatus: 409);
      addTearDown(client.close);

      await expectLater(
        client.enableCapability(
          bundleIdResourceId: 'APP',
          capabilityType: 'HEALTHKIT',
        ),
        throwsA(
          isA<CapabilityRefused>().having(
            (e) => e.capabilityType,
            'capabilityType',
            'HEALTHKIT',
          ),
        ),
      );
    });
  });

  group('distribution', () {
    test('creates an Apple Distribution certificate', () async {
      late Map<String, dynamic> body;
      final client = AscClient(
        credentials,
        httpClient: MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'data': {
                'id': 'C1',
                'attributes': {
                  'certificateContent': 'AQID',
                  'serialNumber': 'ABC',
                },
              },
            }),
            201,
          );
        }),
      );
      addTearDown(client.close);

      final certificate = await client.createDistributionCertificate(
        csrPem: 'CSR',
      );

      expect(certificate.id, 'C1');
      expect((body['data'] as Map)['attributes'], {
        'certificateType': 'DISTRIBUTION',
        'csrContent': 'CSR',
      });
    });

    test('lists distribution certificates of both types', () async {
      final client = AscClient(
        credentials,
        httpClient: MockClient((request) async {
          expect(
            request.url.queryParameters['filter[certificateType]'],
            'DISTRIBUTION,IOS_DISTRIBUTION',
          );
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'id': 'C1',
                  'attributes': {
                    'name': 'Apple Distribution: Example (TEAM)',
                    'certificateType': 'DISTRIBUTION',
                    'serialNumber': 'ABC',
                    'expirationDate': '2027-01-01T00:00:00.000+00:00',
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);

      final [certificate] = await client.listDistributionCertificates();
      expect(certificate.name, 'Apple Distribution: Example (TEAM)');
      expect(certificate.serialNumber, 'ABC');
      expect(certificate.expirationDate, startsWith('2027'));
    });

    Future<Map<String, dynamic>> profileBody(
      String profileType,
      List<String> devices,
    ) async {
      late Map<String, dynamic> body;
      final client = AscClient(
        credentials,
        httpClient: MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'data': {
                'id': 'P1',
                'attributes': {'profileContent': 'AQID'},
              },
            }),
            201,
          );
        }),
      );
      addTearDown(client.close);
      await client.createProfileOfType(
        name: 'xcross App Store 1',
        profileType: profileType,
        bundleIdResourceId: 'B1',
        certificateResourceIds: const ['C1'],
        deviceResourceIds: devices,
      );
      return (body['data'] as Map).cast<String, dynamic>();
    }

    test('sends an App Store profile without devices', () async {
      final data = await profileBody('IOS_APP_STORE', const []);
      expect(data['attributes'], {
        'name': 'xcross App Store 1',
        'profileType': 'IOS_APP_STORE',
      });
      final relationships = data['relationships'] as Map;
      expect(relationships.containsKey('devices'), isFalse);
      expect(relationships['certificates'], {
        'data': [
          {'type': 'certificates', 'id': 'C1'},
        ],
      });
    });

    test('sends an Ad Hoc profile with its devices', () async {
      final data = await profileBody('IOS_APP_ADHOC', const ['D1']);
      expect((data['attributes'] as Map)['profileType'], 'IOS_APP_ADHOC');
      expect((data['relationships'] as Map)['devices'], {
        'data': [
          {'type': 'devices', 'id': 'D1'},
        ],
      });
    });
  });
}
