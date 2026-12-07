// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:args/command_runner.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/auth/signing_session.dart';
import 'package:xcross/src/shared/cli/basic/auth_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../log_fixture.dart';
import 'auth_fixture.dart';
import 'runtime_fixture.dart';

void main() {
  late AuthNamespaceFixture fixture;
  late AuthCommand command;
  late CommandRunner<void> runner;
  late TestLogOutput output;
  late List<http.Request> requests;

  setUp(() {
    fixture = AuthNamespaceFixture(style: p.Style.posix);
    output = TestLogOutput();
    requests = [];
    command = AuthCommand(
      hostServices: fixture.services,
      commandPrompt: TestCommandPrompt(),
      log: Log(output: output),
      createHttpClient: () => MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode({
            'data': [
              {'type': 'certificates', 'id': 'cert-77'},
            ],
          }),
          200,
        );
      }),
    );
    runner = CommandRunner<void>('xcross', 'test')..addCommand(command);
  });
  tearDown(() => fixture.dispose());

  Future<void> saveKey() async {
    final pair = CryptoUtils.generateEcKeyPair();
    final keyPath = fixture.path('AuthKey_API.p8');
    fixture.fileSystem
        .file(keyPath)
        .writeAsStringSync(
          CryptoUtils.encodeEcPrivateKeyToPem(pair.privateKey as ECPrivateKey),
        );
    await AscCredentials(
      hostServices: fixture.services,
      issuerId: 'ISSUER',
      keyId: 'API',
      privateKeyPath: keyPath,
    ).save();
  }

  test('needs saved ASC credentials, never prompts for Apple ID', () async {
    await expectLater(
      runner.run(['auth', '--import-distribution', 'identity.pem']),
      throwsA(
        isA<XcrossError>().having(
          (e) => e.message,
          'message',
          contains('Save it first with:\n    xcross auth --issuer-id'),
        ),
      ),
    );
    expect(requests, isEmpty);
  });

  for (final flags in [
    ['--distribution-key', 'key.pem'],
    ['--import-distribution', 'id.pem', '--apple-id', 'user@example.com'],
    ['clean', '--import-distribution', 'id.pem'],
  ]) {
    test('rejects incompatible flags $flags', () async {
      await expectLater(
        runner.run(['auth', ...flags]),
        throwsA(isA<XcrossError>()),
      );
      expect(requests, isEmpty);
    });
  }

  for (final separate in [false, true]) {
    test(
      'imports ${separate ? 'DER and separate key' : 'combined PEM'}',
      () async {
        await saveKey();
        final pair = CryptoUtils.generateRSAKeyPair(keySize: 1024);
        final key = pair.privateKey as RSAPrivateKey;
        final csr = X509Utils.generateRsaCsrPem(
          {'CN': 'Apple Distribution: Example (TEAM)'},
          key,
          pair.publicKey as RSAPublicKey,
        );
        final cert = X509Utils.generateSelfSignedCertificate(
          key,
          csr,
          3650,
          notBefore: DateTime.utc(2025),
        );
        final keyPem = CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(key);
        final source = separate ? 'dist.cer' : 'identity.pem';
        final file = fixture.fileSystem.file(fixture.path(source));
        if (separate) {
          file.writeAsBytesSync(CryptoUtils.getBytesFromPEMString(cert));
          fixture.fileSystem
              .file(fixture.path('key.pem'))
              .writeAsStringSync(keyPem);
        } else {
          file.writeAsStringSync('Bag Attributes\n$cert\n$keyPem');
        }
        await runner.run([
          'auth',
          '--import-distribution',
          source,
          if (separate) ...['--distribution-key', 'key.pem'],
        ]);
        expect(requests, hasLength(1));
        expect(requests.single.url.path, '/v1/certificates');
        expect(
          requests.single.url.queryParameters,
          contains('filter[serialNumber]'),
        );
        expect(
          requests.single.method,
          'GET',
          reason: 'import never mints or revokes',
        );
        final identity = SigningIdentity(
          identityId: 'ISSUER',
          identityDir: SigningSession.identityDirFor(
            fixture.services.configDirectory,
            'appstoreconnect-ISSUER',
          ),
        );
        final directory = identity.distributionIdentityDir;
        final paths = fixture.paths.context;
        expect(
          fixture.fileSystem
              .file(paths.join(directory, 'key.pem'))
              .readAsStringSync(),
          '$keyPem\n',
        );
        expect(
          fixture.fileSystem
              .file(paths.join(directory, 'cert.pem'))
              .existsSync(),
          isTrue,
        );
        final state =
            jsonDecode(
                  fixture.fileSystem
                      .file(paths.join(directory, 'state.json'))
                      .readAsStringSync(),
                )
                as Map;
        expect(state['certificateId'], 'cert-77');
        expect(
          command.hasDistributionIdentity(fixture.services.configDirectory),
          isTrue,
        );
        expect(output.messages.join(), isNot(contains('PRIVATE KEY')));
        expect(output.messages.join(), contains('Apple Distribution: Example'));
        await runner.run(['auth', 'clean']);
        expect(
          output.messages.join(),
          contains('also deletes the private key'),
        );
        expect(output.messages.join(), contains('stays valid on Apple'));
        expect(
          command.hasDistributionIdentity(fixture.services.configDirectory),
          isFalse,
        );
      },
    );
  }
}
