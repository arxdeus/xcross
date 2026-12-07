// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/appstoreconnect/appstoreconnect.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_models.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/distribution_method.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/host_services.dart';

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('xcross_dist'));
  tearDown(() => temp.deleteSync(recursive: true));

  Future<SigningIdentityPaths> provision(
    FakeDistributionClient client, {
    DistributionMethod method = DistributionMethod.appStore,
    String bundleId = 'com.example.app',
  }) => AscProvisioning(hostServices: testHostServices, client: client)
      .provisionDistributionIdentity(
        bundleId: bundleId,
        method: method,
        outputDir: p.join(temp.path, 'profiles'),
        identityDir: p.join(temp.path, 'distribution'),
      );

  group('DistributionMethod', () {
    test('maps to Apple profile types and Flutter export names', () {
      expect(DistributionMethod.appStore.profileType, 'IOS_APP_STORE');
      expect(DistributionMethod.adHoc.profileType, 'IOS_APP_ADHOC');
      expect(
        DistributionMethod.fromCliName('app-store'),
        DistributionMethod.appStore,
      );
      expect(
        DistributionMethod.fromCliName('ad-hoc'),
        DistributionMethod.adHoc,
      );
      expect(DistributionMethod.fromCliName('development'), isNull);
    });
  });

  test(
    'App Store profile carries no devices and the exact bundle id',
    () async {
      final client = FakeDistributionClient(bundleExists: false);
      final paths = await provision(client, bundleId: 'com.example.real');
      if (!Platform.isWindows) {
        expect(
          FileStat.statSync(paths.privateKeyPemPath).modeString(),
          endsWith('rw-------'),
        );
      }

      expect(client.registeredBundleIdentifier, 'com.example.real');
      expect(client.createdProfileType, 'IOS_APP_STORE');
      expect(client.createdDeviceIds, isEmpty);
      expect(client.createdProfileName, startsWith('xcross App Store '));
      expect(client.createdCertificateIds, ['dist-1']);
      expect(File(paths.profilePath).readAsBytesSync(), [7, 8, 9]);
      expect(
        p.dirname(paths.certificatePemPath),
        p.join(temp.path, 'distribution'),
      );
      final state =
          jsonDecode(
                File(
                  p.join(temp.path, 'distribution', 'state.json'),
                ).readAsStringSync(),
              )
              as Map;
      expect(state['certificateSerialNumber'], '01');
    },
  );

  test('Ad Hoc profile lists every iOS device on the team', () async {
    final client = FakeDistributionClient()
      ..devices.addAll(const [
        AscDevice(
          id: 'd1',
          udid: 'U1',
          name: 'phone',
          status: 'ENABLED',
          deviceClass: 'IPHONE',
        ),
        AscDevice(
          id: 'd2',
          udid: 'U2',
          name: 'mac',
          status: 'ENABLED',
          deviceClass: 'MAC',
        ),
        AscDevice(
          id: 'disabled',
          udid: 'disabled',
          name: 'disabled phone',
          status: 'DISABLED',
          deviceClass: 'IPHONE',
        ),
        AscDevice(
          id: 'unknown',
          udid: 'unknown',
          name: 'unknown',
          status: 'ENABLED',
        ),
        AscDevice(
          id: 'unknown-status',
          udid: 'unknown-status',
          name: 'phone',
          status: null,
          deviceClass: 'IPHONE',
        ),
        AscDevice(
          id: 'd3',
          udid: 'U3',
          name: 'tablet',
          status: 'ENABLED',
          deviceClass: 'IPAD',
        ),
      ]);
    await provision(client, method: DistributionMethod.adHoc);

    expect(client.createdProfileType, 'IOS_APP_ADHOC');
    expect(client.createdDeviceIds, ['d1', 'd3']);
    expect(client.createdProfileName, startsWith('xcross Ad Hoc '));
  });

  test('Ad Hoc fails clearly when the team has no iOS devices', () async {
    final client = FakeDistributionClient();
    await expectLater(
      provision(client, method: DistributionMethod.adHoc),
      throwsA(
        isA<AppleError>().having(
          (e) => e.message,
          'message',
          contains('registered iOS device'),
        ),
      ),
    );
  });

  test('reuses a cached identity whose serial is still on the team', () async {
    final client = FakeDistributionClient();
    await provision(client);
    await provision(client);
    expect(client.certificateCreations, 1);
    expect(client.revoked, isEmpty);
  });

  test(
    'issues a new certificate for a stale serial without revoking',
    () async {
      final client = FakeDistributionClient();
      await provision(client);
      client.teamSerials.clear();
      await provision(client);
      expect(client.certificateCreations, 2);
      expect(client.revoked, isEmpty);
    },
  );

  for (final corruption in [
    'development',
    'key',
    'serial',
    'expiry',
    'malformed',
  ]) {
    test(
      'invalid cached $corruption identity is reissued without revocation',
      () async {
        final client = FakeDistributionClient();
        await provision(client);
        final dir = p.join(temp.path, 'distribution');
        final stateFile = File(p.join(dir, 'state.json'));
        final state = jsonDecode(stateFile.readAsStringSync()) as Map;
        if (corruption == 'development' || corruption == 'expiry') {
          final identity = _identity(
            corruption == 'development'
                ? 'Apple Development: Example (TEAM)'
                : 'Apple Distribution: Example (TEAM)',
            notBefore: corruption == 'expiry'
                ? DateTime.utc(2000)
                : DateTime.utc(2025),
          );
          File(
            p.join(dir, 'cert.pem'),
          ).writeAsStringSync(identity.certificatePem);
          File(p.join(dir, 'key.pem')).writeAsStringSync(identity.pkcs1KeyPem);
          state['certificateSerialNumber'] = identity.serial;
          client.teamSerials[identity.serial] = 'impostor';
        } else if (corruption == 'key') {
          File(p.join(dir, 'key.pem')).writeAsStringSync(
            _identity('Apple Distribution: Other (TEAM)').pkcs1KeyPem,
          );
        } else if (corruption == 'serial') {
          state['certificateSerialNumber'] = 'BAD';
          client.teamSerials['BAD'] = 'impostor';
        } else {
          File(p.join(dir, 'cert.pem')).writeAsStringSync('invalid PEM');
        }
        stateFile.writeAsStringSync(jsonEncode(state));
        await provision(client);
        expect(client.certificateCreations, 2);
        expect(client.revoked, isEmpty);
      },
    );
  }

  test('never revokes on a 409 and names the certificates in use', () async {
    final client = FakeDistributionClient(quotaFull: true);
    await expectLater(
      provision(client),
      throwsA(
        isA<AppleError>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('Apple Distribution: Example (TEAM)'),
            contains('cert-a'),
            contains('2027-01-01'),
            contains('developer.apple.com'),
            contains('xcross auth --import-distribution'),
          ),
        ),
      ),
    );
    expect(client.revoked, isEmpty);
    expect(client.certificateCreations, 1);
  });

  test('explains an App ID owned by another team', () async {
    final client = FakeDistributionClient(
      bundleExists: false,
      bundleOwnedElsewhere: true,
    );
    await expectLater(
      provision(client),
      throwsA(
        isA<AppleError>().having(
          (e) => e.message,
          'message',
          contains('App ID this team owns'),
        ),
      ),
    );
  });

  test('deletes only same-method profiles xcross created', () async {
    final client = FakeDistributionClient()
      ..profiles.addAll(const [
        AscProfileRef(
          id: 'old-store',
          name: 'xcross App Store 1',
          profileType: 'IOS_APP_STORE',
        ),
        AscProfileRef(
          id: 'old-adhoc',
          name: 'xcross Ad Hoc 1',
          profileType: 'IOS_APP_ADHOC',
        ),
        AscProfileRef(
          id: 'pipeline',
          name: 'match AppStore com.example.app',
          profileType: 'IOS_APP_STORE',
        ),
        AscProfileRef(
          id: 'dev',
          name: 'xcross Development 1',
          profileType: 'IOS_APP_DEVELOPMENT',
        ),
      ]);
    await provision(client);
    expect(client.deletedProfiles, ['old-store']);
  });

  test('keeps the old profile when creating its replacement fails', () async {
    final client = FakeDistributionClient(profileCreationFails: true)
      ..profiles.add(
        const AscProfileRef(
          id: 'old-store',
          name: 'xcross App Store 1',
          profileType: 'IOS_APP_STORE',
        ),
      );
    await expectLater(provision(client), throwsA(isA<AppleApiError>()));
    expect(client.deletedProfiles, isEmpty);
  });

  test('refuses a client that cannot provision distribution', () async {
    final provisioning = AscProvisioning(
      hostServices: testHostServices,
      client: DevelopmentOnlyClient(),
    );
    await expectLater(
      provisioning.provisionDistributionIdentity(
        bundleId: 'com.example.app',
        method: DistributionMethod.appStore,
        outputDir: temp.path,
        identityDir: temp.path,
      ),
      throwsA(isA<AppleError>()),
    );
  });

  group('importDistributionIdentity', () {
    final now = DateTime.utc(2030, 6);
    late AscProvisioning provisioning;
    setUp(
      () => provisioning = AscProvisioning(
        hostServices: testHostServices,
        client: FakeDistributionClient(),
      ),
    );

    test('imports openssl -nodes output and records the team id', () async {
      final identity = _identity('Apple Distribution: Example (TEAM)');
      final ca = _identity('Apple Worldwide Developer Relations');
      final pem =
          'Bag Attributes\n    friendlyName: x\n${ca.certificatePem}\n'
          '${identity.certificatePem}\nBag Attributes\n'
          '${identity.pkcs1KeyPem}';
      final client = FakeDistributionClient()
        ..teamSerials[identity.serial] = 'cert-77';
      final dir = p.join(temp.path, 'distribution');

      final imported = await provisioning.importDistributionIdentity(
        identityDir: dir,
        pem: pem,
        lookupClient: client,
        now: now,
      );

      expect(imported.commonName, 'Apple Distribution: Example (TEAM)');
      expect(imported.certificateId, 'cert-77');
      expect(
        File(imported.certificatePemPath).readAsStringSync(),
        AscProvisioning.wrapDerAsPem(base64.encode(identity.der)),
      );
      expect(
        File(imported.privateKeyPemPath).readAsStringSync(),
        contains('BEGIN RSA PRIVATE KEY'),
      );
      if (!Platform.isWindows) {
        expect(
          FileStat.statSync(imported.privateKeyPemPath).modeString(),
          endsWith('rw-------'),
        );
      }
      final state =
          jsonDecode(File(p.join(dir, 'state.json')).readAsStringSync()) as Map;
      expect(state['certificateSerialNumber'], identity.serial);
      expect(state['certificateId'], 'cert-77');
      expect(state['certificateExpirationDate'], isNotNull);
    });

    test('accepts a DER certificate with a separate PKCS#8 key', () async {
      final identity = _identity('iPhone Distribution: Example (TEAM)');
      final imported = await provisioning.importDistributionIdentity(
        identityDir: temp.path,
        certificateDer: identity.der,
        privateKeyPem: identity.pkcs8KeyPem,
        now: now,
      );
      expect(imported.certificateId, isNull);
      expect(imported.serialNumber, identity.serial);
    });

    test('rejects a key that does not match', () async {
      final identity = _identity('Apple Distribution: Example (TEAM)');
      final other = _identity('Apple Distribution: Example (TEAM)');
      await expectLater(
        provisioning.importDistributionIdentity(
          identityDir: temp.path,
          pem: '${identity.certificatePem}\n${other.pkcs1KeyPem}',
          now: now,
        ),
        throwsA(
          isA<AppleError>().having(
            (e) => e.message,
            'message',
            contains('does not match'),
          ),
        ),
      );
    });

    test('rejects a development certificate', () async {
      final identity = _identity('Apple Development: Someone (ABC)');
      await expectLater(
        provisioning.importDistributionIdentity(
          identityDir: temp.path,
          pem: '${identity.certificatePem}\n${identity.pkcs1KeyPem}',
          now: now,
        ),
        throwsA(
          isA<AppleError>().having(
            (e) => e.message,
            'message',
            contains('not a distribution certificate'),
          ),
        ),
      );
    });

    test('rejects an expired certificate', () async {
      final identity = _identity('Apple Distribution: Example (TEAM)');
      await expectLater(
        provisioning.importDistributionIdentity(
          identityDir: temp.path,
          pem: '${identity.certificatePem}\n${identity.pkcs1KeyPem}',
          now: DateTime.utc(2100),
        ),
        throwsA(
          isA<AppleError>().having(
            (e) => e.message,
            'message',
            contains('expired'),
          ),
        ),
      );
    });

    test('rejects a certificate no longer on the team', () async {
      final identity = _identity('Apple Distribution: Example (TEAM)');
      await expectLater(
        provisioning.importDistributionIdentity(
          identityDir: temp.path,
          pem: '${identity.certificatePem}\n${identity.pkcs1KeyPem}',
          lookupClient: FakeDistributionClient(),
          now: now,
        ),
        throwsA(isA<AppleError>()),
      );
    });
  });
}

({
  String certificatePem,
  Uint8List der,
  String pkcs1KeyPem,
  String pkcs8KeyPem,
  String serial,
})
_identity(String commonName, {DateTime? notBefore}) {
  final pair = CryptoUtils.generateRSAKeyPair(keySize: 1024);
  final privateKey = pair.privateKey as RSAPrivateKey;
  final csr = X509Utils.generateRsaCsrPem(
    {'CN': commonName},
    privateKey,
    pair.publicKey as RSAPublicKey,
  );
  final pem = X509Utils.generateSelfSignedCertificate(
    privateKey,
    csr,
    3650,
    notBefore: notBefore ?? DateTime.utc(2025),
  );
  final der = CryptoUtils.getBytesFromPEMString(pem);
  final serial = X509Utils.x509CertificateFromPem(
    pem,
  ).tbsCertificate!.serialNumber.toRadixString(16).toUpperCase();
  return (
    certificatePem: pem,
    der: der,
    pkcs1KeyPem: CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(privateKey),
    pkcs8KeyPem: CryptoUtils.encodeRSAPrivateKeyToPem(privateKey),
    serial: serial.length.isOdd ? '0$serial' : serial,
  );
}

@internal
final class DevelopmentOnlyClient implements DevelopmentProvisioningClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// In-memory App Store Connect team for distribution provisioning.
@internal
final class FakeDistributionClient implements DistributionProvisioningClient {
  FakeDistributionClient({
    this.bundleExists = true,
    this.bundleOwnedElsewhere = false,
    this.quotaFull = false,
    this.profileCreationFails = false,
  });

  final bool profileCreationFails;

  final bool bundleExists;
  final bool bundleOwnedElsewhere;
  final bool quotaFull;

  final teamSerials = <String, String>{};
  final revoked = <String>[];
  final devices = <AscDevice>[];
  final profiles = <AscProfileRef>[];
  final deletedProfiles = <String>[];
  int certificateCreations = 0;
  String? registeredBundleIdentifier;
  String? createdProfileName;
  String? createdProfileType;
  List<String>? createdDeviceIds;
  List<String>? createdCertificateIds;

  @override
  Future<AscCertificate> createDistributionCertificate({
    required String csrPem,
  }) async {
    certificateCreations++;
    if (quotaFull) {
      throw const AppleApiError(
        409,
        'You already have a current Distribution certificate.',
      );
    }
    final id = 'dist-$certificateCreations';
    final serial = certificateCreations
        .toRadixString(16)
        .padLeft(2, '0')
        .toUpperCase();
    final issuer = CryptoUtils.generateRSAKeyPair(keySize: 1024);
    final signingKey = issuer.privateKey as RSAPrivateKey;
    final hex = X509Utils.csrFromPem(
      csrPem,
    ).certificationRequestInfo!.publicKeyInfo!.bytes!;
    final publicKey = CryptoUtils.rsaPublicKeyFromDERBytes(
      Uint8List.fromList([
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]),
    );
    final certificateCsr = X509Utils.generateRsaCsrPem(
      {'CN': 'Apple Distribution: Example (TEAM)'},
      signingKey,
      publicKey,
    );
    final certificatePem = X509Utils.generateSelfSignedCertificate(
      signingKey,
      certificateCsr,
      365,
      serialNumber: '$certificateCreations',
    );
    teamSerials[serial] = id;
    return AscCertificate(
      id: id,
      certificateContentBase64: base64Encode(
        CryptoUtils.getBytesFromPEMString(certificatePem),
      ),
      expirationDate: DateTime.now()
          .toUtc()
          .add(const Duration(days: 300))
          .toIso8601String(),
      serialNumber: serial,
    );
  }

  @override
  Future<List<AscCertificateInfo>> listDistributionCertificates() async => [
    const AscCertificateInfo(
      id: 'cert-a',
      name: 'Apple Distribution: Example (TEAM)',
      certificateType: 'DISTRIBUTION',
      expirationDate: '2027-01-01T00:00:00.000+00:00',
    ),
  ];

  @override
  Future<AscProfile> createProfileOfType({
    required String name,
    required String profileType,
    required String bundleIdResourceId,
    required List<String> certificateResourceIds,
    List<String> deviceResourceIds = const [],
  }) async {
    if (profileCreationFails) {
      throw const AppleApiError(500, 'Profile creation failed.');
    }
    createdProfileName = name;
    createdProfileType = profileType;
    createdDeviceIds = deviceResourceIds;
    createdCertificateIds = certificateResourceIds;
    return AscProfile(
      id: 'profile',
      profileContentBase64: base64Encode([7, 8, 9]),
      uuid: null,
      profileState: 'ACTIVE',
      expirationDate: null,
    );
  }

  @override
  Future<List<String>> findCertificateIdsBySerial(String serialNumber) async =>
      [?teamSerials[serialNumber]];

  @override
  Future<void> revokeCertificate(String certificateId) async =>
      revoked.add(certificateId);

  @override
  Future<AscBundleId?> findBundleId(String identifier) async => bundleExists
      ? AscBundleId(id: 'bundle', identifier: identifier, name: identifier)
      : null;

  @override
  Future<AscBundleId> registerBundleId({
    required String identifier,
    required String name,
  }) async {
    if (bundleOwnedElsewhere) {
      throw const AppleApiError(
        409,
        'An App ID with Identifier is not available.',
      );
    }
    registeredBundleIdentifier = identifier;
    return AscBundleId(id: 'bundle', identifier: identifier, name: name);
  }

  @override
  Future<Set<String>> listEnabledCapabilities(
    String bundleIdResourceId,
  ) async => {};

  @override
  Future<void> enableCapability({
    required String bundleIdResourceId,
    required String capabilityType,
  }) async {}

  @override
  Future<List<AscProfileRef>> listProfilesForBundle(
    String bundleIdResourceId,
  ) async => [
    for (final profile in profiles)
      if (!deletedProfiles.contains(profile.id)) profile,
  ];

  @override
  Future<void> deleteProfile(String profileId) async =>
      deletedProfiles.add(profileId);

  @override
  Future<List<AscDevice>> listDevices() async => devices;

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
