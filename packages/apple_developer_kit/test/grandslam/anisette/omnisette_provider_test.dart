// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Tests for [OmnisetteAnisetteProvider]: the v3 Omnisette wire protocol
// (client_info, provisioning WebSocket dialog, get_headers), persisted-state
// gating, and provider-switch invalidation. HTTP is faked with
// `package:http/testing.dart`; the WebSocket is faked with a scripted
// [OmnisetteSocket].
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/anisette_state.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/omnisette_provider.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';

import '../../support/host_services.dart';

const _baseUrl = 'https://omnisette.test';
const _lookupUrl = 'https://gsa.apple.com/grandslam/GsService2/lookup';
const _midStartUrl = 'https://gsa.apple.com/gsa/midStartProvisioning';
const _midFinishUrl = 'https://gsa.apple.com/gsa/midFinishProvisioning';
const _uuid = '00112233-4455-4677-8899-aabbccddeeff';

Uint8List _bytes(String s) => Uint8List.fromList(utf8.encode(s));

String _b64(String s) => base64Encode(_bytes(s));

String _lookupResponsePlist() =>
    PropertyListSerialization.stringWithPropertyList({
      'urls': {
        'gsService': 'https://gsa.apple.com/gsa/gsService',
        'secondaryAuth': 'https://gsa.apple.com/gsa/secondaryAuth',
        'trustedDeviceSecondaryAuth':
            'https://gsa.apple.com/gsa/trustedDeviceSecondaryAuth',
        'validateCode': 'https://gsa.apple.com/gsa/validateCode',
        'midStartProvisioning': _midStartUrl,
        'midFinishProvisioning': _midFinishUrl,
      },
    });

String _gsaResponsePlist(Map<String, Object?> response) =>
    PropertyListSerialization.stringWithPropertyList({
      'Status': {'ec': 0, 'em': 'Success'},
      'Response': response,
    });

const _macClientInfo =
    '<MacBookPro18,3> <macOS; 15.4; 24E248> <com.apple.AuthKit/1 '
    '(com.apple.akd/1.0)>';
const _macUserAgent = 'akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0';
// What Apple accepts, in place of what the server hands out.
const _sentClientInfo =
    '<MacBookPro18,3> <Mac OS X; 15.4; 24E248> <com.apple.AuthKit/1 '
    '(com.apple.akd/1.0)>';
const _sentUserAgent = 'akd/1.0 CFNetwork/978.0.7 Darwin/18.7.0';
const _clientInfoJson =
    '{"client_info": "$_macClientInfo", "user_agent": "$_macUserAgent"}';

@internal
final class RecordingLogOutput implements LogOutput {
  final List<String> lines = <String>[];

  @override
  bool get supportsAnsi => false;

  @override
  int get terminalColumns => 80;

  @override
  void stdout(String message) => lines.add(message);

  @override
  void stderr(String message) => lines.add(message);

  @override
  void write(String message) => lines.add(message);
}

@internal
final class FakeOmnisetteSocket implements OmnisetteSocket {
  FakeOmnisetteSocket(this.incoming);

  final List<String> incoming;
  final List<String> sent = <String>[];
  bool closed = false;

  @override
  Future<void> send(String message) async {
    sent.add(message);
  }

  @override
  Future<String> receive() async => incoming.removeAt(0);

  @override
  void close() {
    closed = true;
  }
}

void main() {
  late Directory tempDir;
  late String statePath;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('xcross_omnisette');
    statePath = '${tempDir.path}${Platform.pathSeparator}anisette-state.json';
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  AnisetteStateStore stateStore() =>
      AnisetteStateStore(hostServices: testHostServices, path: statePath);

  OmnisetteAnisetteProvider provider(
    http.Client client, {
    OmnisetteSocketConnector? connector,
    AnisetteStateStore? store,
    Log? log,
  }) => OmnisetteAnisetteProvider(
    log: log ?? Log(output: SilentLogOutput()),
    hostServices: testHostServices,
    httpClient: client,
    stateStore: store ?? stateStore(),
    baseUrl: _baseUrl,
    connector: connector,
  );

  MockClient otpClient({Map<String, Object>? getHeadersResponse}) {
    return MockClient((request) async {
      switch (request.url.toString()) {
        case _lookupUrl:
          return http.Response(_lookupResponsePlist(), 200);
        case _midStartUrl:
          return http.Response(
            _gsaResponsePlist({'spim': _b64('server-spim')}),
            200,
          );
        case _midFinishUrl:
          return http.Response(
            _gsaResponsePlist({
              'ptm': _b64('ptm-bytes'),
              'tk': _b64('tk-bytes'),
              'X-Apple-I-MD-RINFO': '1717976940',
            }),
            200,
          );
        case '$_baseUrl/v3/client_info':
          return http.Response(_clientInfoJson, 200);
        case '$_baseUrl/v3/get_headers':
          return http.Response(
            jsonEncode(
              getHeadersResponse ??
                  {
                    'X-Apple-I-MD-M': _b64('machine-id'),
                    'X-Apple-I-MD': _b64('otp'),
                    'X-Apple-I-MD-RINFO': '1717976940',
                  },
            ),
            200,
          );
        default:
          return http.Response('unexpected: ${request.url}', 500);
      }
    });
  }

  Future<AnisetteState> provisionedState() async {
    final state = AnisetteState(
      localUserUid: _uuid,
      provisioned: true,
      routingInfo: 1717976940,
      adiPb: _b64('adi.pb-bytes'),
      providerId: kOmnisetteProviderId,
      anisetteServer: _baseUrl,
    );
    await stateStore().save(state);
    return state;
  }

  test('fetchAnisetteHeaders posts adi.pb and builds Mac headers', () async {
    await provisionedState();
    http.Request? otpRequest;
    final client = MockClient((request) async {
      if (request.url.toString() == '$_baseUrl/v3/get_headers') {
        otpRequest = request;
        return http.Response(
          jsonEncode({
            'X-Apple-I-MD-M': _b64('machine-id'),
            'X-Apple-I-MD': _b64('otp'),
            'X-Apple-I-MD-RINFO': '1717976940',
          }),
          200,
        );
      }
      if (request.url.toString() == '$_baseUrl/v3/client_info') {
        return http.Response(_clientInfoJson, 200);
      }
      return http.Response('unexpected: ${request.url}', 500);
    });

    final headers = await provider(client).fetchAnisetteHeaders();

    final body = jsonDecode(otpRequest!.body) as Map<String, Object?>;
    expect(body['adi_pb'], _b64('adi.pb-bytes'));
    expect(
      base64Decode(body['identifier']! as String),
      Uint8List.fromList([
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x46, 0x77, //
        0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
      ]),
    );
    expect(headers['X-Apple-I-MD'], _b64('otp'));
    expect(headers['X-Apple-I-MD-M'], _b64('machine-id'));
    expect(headers['X-Apple-I-MD-RINFO'], '1717976940');
    expect(headers['X-MMe-Client-Info'], _sentClientInfo);
    expect(headers['User-Agent'], _sentUserAgent);
    expect(headers['X-Mme-Device-Id'], _uuid);
    expect(
      headers['X-Apple-I-MD-LU'],
      crypto.sha256.convert(utf8.encode(_uuid)).toString().toUpperCase(),
    );
  });

  test('full provisioning handshake drives the socket dialog', () async {
    await stateStore().save(
      const AnisetteState(
        localUserUid: _uuid,
        providerId: kOmnisetteProviderId,
        anisetteServer: _baseUrl,
      ),
    );
    final client = MockClient((request) async {
      switch (request.url.toString()) {
        case _lookupUrl:
          return http.Response(_lookupResponsePlist(), 200);
        case _midStartUrl:
          return http.Response(
            _gsaResponsePlist({'spim': _b64('server-spim')}),
            200,
          );
        case _midFinishUrl:
          return http.Response(
            _gsaResponsePlist({
              'ptm': _b64('ptm-bytes'),
              'tk': _b64('tk-bytes'),
              'X-Apple-I-MD-RINFO': '1717976940',
            }),
            200,
          );
        case '$_baseUrl/v3/client_info':
          return http.Response(_clientInfoJson, 200);
        case '$_baseUrl/v3/get_headers':
          return http.Response(
            jsonEncode({
              'X-Apple-I-MD-M': _b64('machine-id'),
              'X-Apple-I-MD': _b64('otp'),
              'X-Apple-I-MD-RINFO': '1717976940',
            }),
            200,
          );
        default:
          return http.Response('unexpected: ${request.url}', 500);
      }
    });

    FakeOmnisetteSocket? socket;
    Uri? socketUri;
    final p = provider(
      client,
      connector: (uri) async {
        socketUri = uri;
        return socket = FakeOmnisetteSocket([
          jsonEncode({'result': 'GiveIdentifier'}),
          jsonEncode({'result': 'GiveStartProvisioningData'}),
          jsonEncode({
            'result': 'GiveEndProvisioningData',
            'cpim': _b64('cpim-bytes'),
          }),
          jsonEncode({
            'result': 'ProvisioningSuccess',
            'adi_pb': _b64('adi.pb-bytes'),
          }),
        ]);
      },
    );

    final headers = await p.fetchAnisetteHeaders();

    expect(
      socketUri.toString(),
      'wss://omnisette.test/v3/provisioning_session',
    );
    expect(socket!.closed, isTrue);
    expect(socket!.sent.map(jsonDecode).toList(), [
      {'identifier': 'ABEiM0RVRneImaq7zN3u/w=='},
      // 00112233-4455-4677-8899-aabbccddeeff as raw bytes.
      {'spim': _b64('server-spim')},
      {'ptm': _b64('ptm-bytes'), 'tk': _b64('tk-bytes')},
    ]);
    expect(headers['X-Apple-I-MD'], _b64('otp'));

    final saved = await stateStore().load();
    expect(saved.provisioned, isTrue);
    expect(saved.routingInfo, 1717976940);
    expect(saved.adiPb, _b64('adi.pb-bytes'));
    expect(saved.providerId, kOmnisetteProviderId);
    expect(saved.anisetteServer, _baseUrl);
  });

  test(
    'stored state from another provider is reset and reprovisioned',
    () async {
      await stateStore().save(
        const AnisetteState(
          localUserUid: _uuid,
          provisioned: true,
          routingInfo: 1,
          providerId: 'android-adi',
        ),
      );
      var sockets = 0;
      final p = provider(
        otpClient(),
        connector: (uri) async {
          sockets++;
          return FakeOmnisetteSocket([
            jsonEncode({'result': 'GiveIdentifier'}),
            jsonEncode({'result': 'GiveStartProvisioningData'}),
            jsonEncode({
              'result': 'GiveEndProvisioningData',
              'cpim': _b64('cpim-bytes'),
            }),
            jsonEncode({
              'result': 'ProvisioningSuccess',
              'adi_pb': _b64('adi.pb-bytes'),
            }),
          ]);
        },
      );

      final headers = await p.fetchAnisetteHeaders();

      expect(sockets, 1);
      expect(headers['X-Apple-I-MD'], isNotNull);
      final saved = await stateStore().load();
      expect(saved.providerId, kOmnisetteProviderId);
      expect(saved.routingInfo, 1717976940);
    },
  );

  test(
    'stored state from another omnisette server is reset and reprovisioned',
    () async {
      await stateStore().save(
        AnisetteState(
          localUserUid: _uuid,
          provisioned: true,
          routingInfo: 1,
          adiPb: _b64('adi.pb-from-elsewhere'),
          providerId: kOmnisetteProviderId,
          anisetteServer: 'https://other-omnisette.test',
        ),
      );
      var sockets = 0;
      final p = provider(
        otpClient(),
        connector: (uri) async {
          sockets++;
          return FakeOmnisetteSocket([
            jsonEncode({'result': 'GiveIdentifier'}),
            jsonEncode({'result': 'GiveStartProvisioningData'}),
            jsonEncode({
              'result': 'GiveEndProvisioningData',
              'cpim': _b64('cpim-bytes'),
            }),
            jsonEncode({
              'result': 'ProvisioningSuccess',
              'adi_pb': _b64('adi.pb-bytes'),
            }),
          ]);
        },
      );

      final headers = await p.fetchAnisetteHeaders();

      expect(sockets, 1);
      expect(headers['X-Apple-I-MD'], isNotNull);
      final saved = await stateStore().load();
      expect(saved.providerId, kOmnisetteProviderId);
      expect(saved.anisetteServer, _baseUrl);
      expect(saved.adiPb, _b64('adi.pb-bytes'));
    },
  );

  /// Answers `get_headers` with [rejection] for the first [rejections] calls.
  MockClient rejectingClient(String rejection, {required int rejections}) {
    final ok = otpClient();
    var calls = 0;
    return MockClient((request) async {
      if (request.url.toString() == '$_baseUrl/v3/get_headers' &&
          calls++ < rejections) {
        return http.Response(
          jsonEncode({'result': 'GetHeadersError', 'message': rejection}),
          200,
        );
      }
      return await http.Response.fromStream(
        await ok.send(http.Request(request.method, request.url)),
      );
    });
  }

  FakeOmnisetteSocket handshakeSocket() => FakeOmnisetteSocket([
    jsonEncode({'result': 'GiveIdentifier'}),
    jsonEncode({'result': 'GiveStartProvisioningData'}),
    jsonEncode({
      'result': 'GiveEndProvisioningData',
      'cpim': _b64('cpim-bytes'),
    }),
    jsonEncode({
      'result': 'ProvisioningSuccess',
      'adi_pb': _b64('fresh-adi.pb'),
    }),
  ]);

  const staleMessage =
      'not provisioned for this server (-45061); reprovision required';

  test(
    'a rejected adi.pb is reprovisioned once, keeping the identity',
    () async {
      await provisionedState();
      var sockets = 0;
      final output = RecordingLogOutput();
      final p = provider(
        rejectingClient(staleMessage, rejections: 1),
        log: Log(output: output)..setVerbose(),
        connector: (uri) async {
          sockets++;
          return handshakeSocket();
        },
      );

      final headers = await p.fetchAnisetteHeaders();

      expect(sockets, 1);
      expect(output.lines.join(), contains('provisioning this machine again'));
      expect(output.lines.join(), isNot(contains(_uuid)));
      expect(headers['X-Apple-I-MD-M'], _b64('machine-id'));
      final saved = await stateStore().load();
      expect(saved.localUserUid, _uuid);
      expect(saved.adiPb, _b64('fresh-adi.pb'));
    },
  );

  test(
    'a replaced identity is provisioned anew and saved only on request',
    () async {
      await provisionedState();
      final sockets = <FakeOmnisetteSocket>[];
      final p = provider(
        otpClient(),
        connector: (uri) async {
          final socket = handshakeSocket();
          sockets.add(socket);
          return socket;
        },
      );
      final before = await p.fetchAnisetteHeaders();
      expect(before['X-Mme-Device-Id'], _uuid);

      p.replaceIdentity();
      final after = await p.fetchAnisetteHeaders();
      final again = await p.fetchAnisetteHeaders();

      expect(sockets, hasLength(1));
      expect(
        sockets.single.sent.first,
        isNot(contains('ABEiM0RVRneImaq7zN3u/w==')),
      );
      final newId = after['X-Mme-Device-Id'];
      expect(newId, isNot(_uuid));
      expect(again['X-Mme-Device-Id'], newId);
      final untouched = await stateStore().load();
      expect(untouched.localUserUid, _uuid);
      expect(untouched.adiPb, _b64('adi.pb-bytes'));

      await p.saveReplacedIdentity();

      final saved = await stateStore().load();
      expect(saved.localUserUid, newId);
      expect(saved.adiPb, _b64('fresh-adi.pb'));
      expect(saved.provisioned, isTrue);
      expect(saved.anisetteServer, _baseUrl);
    },
  );

  test('a second rejection is reported instead of looping', () async {
    await provisionedState();
    var sockets = 0;
    final p = provider(
      rejectingClient(staleMessage, rejections: 2),
      connector: (uri) async {
        sockets++;
        return handshakeSocket();
      },
    );

    await expectLater(
      p.fetchAnisetteHeaders(),
      throwsA(
        isA<AppleError>().having(
          (e) => e.message,
          'message',
          contains('-45061'),
        ),
      ),
    );
    expect(sockets, 1);
  });

  test(
    'other get_headers errors keep the state and show the message',
    () async {
      await provisionedState();
      final p = provider(rejectingClient('server is busy', rejections: 1));

      await expectLater(
        p.fetchAnisetteHeaders(),
        throwsA(
          isA<AppleError>().having(
            (e) => e.message,
            'message',
            contains('server is busy'),
          ),
        ),
      );
      final saved = await stateStore().load();
      expect(saved.adiPb, _b64('adi.pb-bytes'));
    },
  );

  test('every Apple request of a provisioning names the app and a serial '
      'number, and the Omnisette server gets neither', () async {
    final inner = otpClient();
    final apple = <String>[];
    final client = MockClient((request) async {
      final names = request.headers.keys.map((name) => name.toLowerCase());
      if (request.url.host == 'gsa.apple.com') {
        apple.add('${request.url}');
        // Without the serial number Apple refuses the identity (-29004).
        expect(request.headers['X-Apple-I-SRL-NO'], 'C02LKHBBFD57');
        expect(request.headers['X-Apple-Client-App-Name'], 'Xcode');
      } else {
        expect(names, isNot(contains('x-apple-i-srl-no')));
        expect(names, isNot(contains('x-apple-client-app-name')));
      }
      return await http.Response.fromStream(
        await inner.send(http.Request(request.method, request.url)),
      );
    });

    await provider(
      client,
      connector: (uri) async => handshakeSocket(),
    ).fetchAnisetteHeaders();

    expect(apple, [_lookupUrl, _midStartUrl, _midFinishUrl]);
  });

  test('client_info is fetched once and reused for the lookup', () async {
    await provisionedState();
    var clientInfos = 0;
    String? lookupUserAgent;
    final client = MockClient((request) async {
      switch (request.url.toString()) {
        case _lookupUrl:
          lookupUserAgent = request.headers['User-Agent'];
          return http.Response(_lookupResponsePlist(), 200);
        case '$_baseUrl/v3/client_info':
          clientInfos++;
          return http.Response(_clientInfoJson, 200);
        case '$_baseUrl/v3/get_headers':
          return http.Response(
            jsonEncode({
              'X-Apple-I-MD-M': _b64('machine-id'),
              'X-Apple-I-MD': _b64('otp'),
              'X-Apple-I-MD-RINFO': '1717976940',
            }),
            200,
          );
        default:
          return http.Response('unexpected: ${request.url}', 500);
      }
    });

    final p = provider(client);
    final endpoints = await p.resolveGrandSlamEndpoints();
    final headers = await p.fetchAnisetteHeaders();

    expect(endpoints.midStartProvisioning, _midStartUrl);
    expect(clientInfos, 1);
    expect(lookupUserAgent, _sentUserAgent);
    expect(headers['User-Agent'], _sentUserAgent);
  });

  test('unexpected socket message fails the handshake', () async {
    final socket = FakeOmnisetteSocket([
      jsonEncode({'result': 'NotGiveIdentifier'}),
    ]);
    final p = provider(otpClient(), connector: (uri) async => socket);

    await expectLater(
      p.fetchAnisetteHeaders(),
      throwsA(
        isA<AppleError>().having(
          (error) => error.message,
          'message',
          contains('Expected Omnisette message "GiveIdentifier"'),
        ),
      ),
    );
  });

  test('get_headers failure surfaces as an AppleError', () async {
    await provisionedState();
    final client = MockClient((request) async {
      if (request.url.toString() == '$_baseUrl/v3/client_info') {
        return http.Response(_clientInfoJson, 200);
      }
      if (request.url.toString() == '$_baseUrl/v3/get_headers') {
        return http.Response('server error', 500);
      }
      return http.Response('unexpected: ${request.url}', 500);
    });

    await expectLater(
      provider(client).fetchAnisetteHeaders(),
      throwsA(isA<AnisetteServerError>()),
    );
  });

  test('only a 5xx from client_info is an anisette server error', () async {
    await provisionedState();
    for (final (status, isServerError) in [(502, true), (404, false)]) {
      final client = MockClient((_) async => http.Response('', status));

      await expectLater(
        provider(client).fetchAnisetteHeaders(),
        throwsA(
          isA<AppleError>().having(
            (error) => error is AnisetteServerError,
            'server error',
            isServerError,
          ),
        ),
      );
    }
  });
}
