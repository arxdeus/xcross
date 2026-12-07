// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// App Store Connect API client for provisioning iOS Development signing
/// (certificates, devices, bundle ids, profiles) using only a Team-scoped
/// API key - no interactive Apple ID / GrandSlam login.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_models.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/distribution_method.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/provisioning_identifiers.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/src/shared/appstoreconnect/asc_csr.dart';
import 'package:apple_developer_kit/src/shared/signing/x509.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:meta/meta.dart';

/// Where [AscProvisioning.provisionDevelopmentIdentity] left the three files
/// a signer needs.
@immutable
final class DevelopmentIdentityPaths {
  const DevelopmentIdentityPaths({
    required this.certificatePemPath,
    required this.privateKeyPemPath,
    required this.profilePath,
  });

  final String certificatePemPath;
  final String privateKeyPemPath;
  final String profilePath;
}

/// Where a provisioning flow left the signer's three files. The same shape
/// serves development and distribution; the name just reads better at
/// distribution call sites.
typedef SigningIdentityPaths = DevelopmentIdentityPaths;

/// What [AscProvisioning.importDistributionIdentity] stored.
@immutable
final class ImportedDistributionIdentity {
  const ImportedDistributionIdentity({
    required this.certificatePemPath,
    required this.privateKeyPemPath,
    required this.commonName,
    required this.serialNumber,
    required this.expirationDate,
    this.certificateId,
  });

  final String certificatePemPath;
  final String privateKeyPemPath;

  /// e.g. `Apple Distribution: Example Ltd (TEAM123456)`.
  final String commonName;

  /// Uppercase hex, the form App Store Connect filters on.
  final String serialNumber;
  final DateTime expirationDate;

  /// The team-side resource id, when a client was given to look it up.
  final String? certificateId;
}

/// Progress notes for actions the user should know about, such as revoking a
/// certificate whose private key is gone.
typedef ProvisioningProgress = void Function(String message);

/// Development identity provisioning against App Store Connect.
final class AscProvisioning {
  AscProvisioning({required this.hostServices, required this.client});

  final AppleHostServices hostServices;
  final DevelopmentProvisioningClient client;

  /// Wraps [derBase64] (base64-encoded DER, as returned raw by the
  /// certificates API's `certificateContent`) into a line-wrapped PEM block.
  ///
  /// The API does NOT return PEM directly - dumping `certificateContent` to a
  /// `.pem` file as-is produces an invalid certificate.
  @useResult
  static String wrapDerAsPem(String derBase64, {String label = 'CERTIFICATE'}) {
    // Re-encoding normalises whatever line breaks Apple sent.
    final body = base64.encode(base64.decode(derBase64));
    final pem = StringBuffer('-----BEGIN $label-----\n');
    for (var i = 0; i < body.length; i += 64) {
      pem.writeln(body.substring(i, min(i + 64, body.length)));
    }
    pem.write('-----END $label-----\n');
    return pem.toString();
  }

  /// Runs the full Development-signing provisioning flow against [client].
  ///
  /// Mirrors xtool's `DeveloperServicesFetchCertificateOperation` +
  /// `DeveloperServicesFetchProfileOperation`:
  /// 1. Reuse a local identity whose serial is still on the team, otherwise
  ///    revoke existing team certificates and issue a new `DEVELOPMENT` /
  ///    `IOS_DEVELOPMENT` cert.
  /// 2. Find-or-register [bundleId] and each of [deviceUdids].
  /// 3. Free a development-profile slot, but only of a profile xcross itself
  ///    created - see [_freeProfileSlot]. Capabilities the app's entitlements
  ///    need are switched on before the profile is issued, because a profile
  ///    only grants what the App ID has enabled.
  /// 4. Resolve the cert's team-side id by serial (never trust create-response
  ///    id alone), attach every iOS-capable device on the team, and create an
  ///    `IOS_APP_DEVELOPMENT` profile.
  Future<DevelopmentIdentityPaths> provisionDevelopmentIdentity({
    required String bundleId,
    required List<String> deviceUdids,
    required String outputDir,
    String? identityDir,
    List<String> appGroups = const [],
    Set<String> capabilities = const {},
    ProvisioningProgress? onProgress,
  }) async {
    final signingIdentityDir = identityDir ?? outputDir;
    await Future.wait([
      hostServices.host.fileSystem.directory(outputDir).create(recursive: true),
      hostServices.host.fileSystem
          .directory(signingIdentityDir)
          .create(recursive: true),
    ]);

    final paths = hostServices.host.paths.context;
    final certPath = paths.join(signingIdentityDir, 'cert.pem');
    final keyPath = paths.join(signingIdentityDir, 'key.pem');
    final profilePath = paths.join(outputDir, 'profile.mobileprovision');

    final serialNumber = await _loadOrIssueIdentity(
      certPath: certPath,
      keyPath: keyPath,
      statePath: paths.join(signingIdentityDir, 'state.json'),
      onProgress: onProgress,
    );

    final bundleIdResource = await _findOrRegisterBundleId(bundleId);
    await _ensureCapabilities(
      bundleId: bundleId,
      bundleIdResource: bundleIdResource,
      capabilities: capabilities,
      onProgress: onProgress,
    );
    await _assignAppGroups(
      bundleIdResource: bundleIdResource,
      appGroups: appGroups,
      onProgress: onProgress,
    );
    for (final udid in deviceUdids) {
      await _findOrRegisterDevice(udid);
    }
    await _freeProfileSlot(bundleIdResource.id, onProgress);

    final certificateIds = await _teamCertificateIds(serialNumber);
    final deviceIds = await _profileDeviceIds(deviceUdids);
    final profile = await client.createProfile(
      name: '$profileNamePrefix${DateTime.now().microsecondsSinceEpoch}',
      bundleIdResourceId: bundleIdResource.id,
      certificateResourceIds: certificateIds,
      deviceResourceIds: deviceIds,
    );
    final profileBytes = base64.decode(profile.profileContentBase64);
    await hostServices.host.fileSystem
        .file(profilePath)
        .writeAsBytes(profileBytes);

    return DevelopmentIdentityPaths(
      certificatePemPath: certPath,
      privateKeyPemPath: keyPath,
      profilePath: profilePath,
    );
  }

  /// Provisions distribution signing for [bundleId]: an Apple Distribution
  /// identity in [identityDir] and a fresh [method] profile in [outputDir].
  ///
  /// Unlike development this never revokes a certificate, under any
  /// condition. A distribution certificate belongs to the team's release
  /// pipeline, Apple caps them per team (usually three), and revoking one
  /// silently breaks every build and CI secret that holds its key. So:
  /// a cached identity whose serial is still on the team and unexpired is
  /// reused; otherwise a new certificate is issued; and when the quota is
  /// full the user is told which certificates hold it and how to proceed.
  ///
  /// [bundleId] is used verbatim: App Store builds need the App ID the team
  /// ships, not an xcross-qualified stand-in.
  Future<SigningIdentityPaths> provisionDistributionIdentity({
    required String bundleId,
    required DistributionMethod method,
    required String outputDir,
    required String identityDir,
    Set<String> capabilities = const {},
    ProvisioningProgress? onProgress,
  }) async {
    final distributionClient = switch (client) {
      final DistributionProvisioningClient distribution => distribution,
      _ => throw const AppleError(
        'Distribution signing needs an App Store Connect API key. An Apple ID '
        'session can only provision development signing.',
      ),
    };
    await Future.wait([
      hostServices.host.fileSystem.directory(outputDir).create(recursive: true),
      hostServices.host.fileSystem
          .directory(identityDir)
          .create(recursive: true),
    ]);

    final paths = hostServices.host.paths.context;
    final certPath = paths.join(identityDir, 'cert.pem');
    final keyPath = paths.join(identityDir, 'key.pem');
    final statePath = paths.join(identityDir, 'state.json');
    final profilePath = paths.join(outputDir, 'profile.mobileprovision');

    var serialNumber = await _cachedDistributionSerialNumber(
      statePath,
      certPath,
      keyPath,
    );
    if (serialNumber != null &&
        (await client.findCertificateIdsBySerial(serialNumber)).isEmpty) {
      onProgress?.call(
        'Cached distribution certificate serial $serialNumber is gone from '
        'the team; issuing a new one.',
      );
      serialNumber = null;
    }
    serialNumber ??= await _issueDistributionIdentity(
      distributionClient,
      certPath: certPath,
      keyPath: keyPath,
      statePath: statePath,
    );

    final bundleIdResource = await _findOrRegisterOwnedBundleId(bundleId);
    await _ensureCapabilities(
      bundleId: bundleId,
      bundleIdResource: bundleIdResource,
      capabilities: capabilities,
      onProgress: onProgress,
    );

    final certificateIds = await _teamCertificateIds(serialNumber);
    final deviceIds = method.usesDevices
        ? await _adHocDeviceIds()
        : const <String>[];
    final profile = await distributionClient.createProfileOfType(
      name:
          '${method.profileNamePrefix}${DateTime.now().microsecondsSinceEpoch}',
      profileType: method.profileType,
      bundleIdResourceId: bundleIdResource.id,
      certificateResourceIds: certificateIds,
      deviceResourceIds: deviceIds,
    );
    // Stale xcross profiles of this method go only after the replacement
    // exists, so a failed create never leaves the team without one.
    for (final stale in await client.listProfilesForBundle(
      bundleIdResource.id,
    )) {
      final sameMethod =
          stale.profileType == null || stale.profileType == method.profileType;
      if (stale.id == profile.id ||
          !sameMethod ||
          !stale.name.startsWith(method.profileNamePrefix)) {
        continue;
      }
      await client.deleteProfile(stale.id);
    }
    await hostServices.host.fileSystem
        .file(profilePath)
        .writeAsBytes(base64.decode(profile.profileContentBase64));

    return SigningIdentityPaths(
      certificatePemPath: certPath,
      privateKeyPemPath: keyPath,
      profilePath: profilePath,
    );
  }

  Future<String> _issueDistributionIdentity(
    DistributionProvisioningClient distributionClient, {
    required String certPath,
    required String keyPath,
    required String statePath,
  }) async {
    final csr = AscCsr.generate(commonName: 'xcross Distribution');
    final AscCertificate certificate;
    try {
      certificate = await distributionClient.createDistributionCertificate(
        csrPem: csr.csrPem,
      );
    } on AppleApiError catch (error) {
      if (error.statusCode != 409) rethrow;
      throw AppleError(
        await _distributionQuotaMessage(distributionClient, error),
      );
    }
    final certificatePem = wrapDerAsPem(certificate.certificateContentBase64);
    await hostServices.host.fileSystem
        .file(certPath)
        .writeAsString(certificatePem);
    await AscCsr.writePrivateKeyPem(
      keyPath,
      AscCsr.privateKeyToPem(csr.privateKey),
      hostServices: hostServices,
    );
    final serialNumber =
        certificate.serialNumber ??
        _serialNumberFromCertificatePem(certificatePem);
    await _writeState(
      statePath,
      certificateId: certificate.id,
      serialNumber: serialNumber,
      expirationDate: certificate.expirationDate,
    );
    return serialNumber;
  }

  static Future<String> _distributionQuotaMessage(
    DistributionProvisioningClient distributionClient,
    AppleApiError error,
  ) async {
    final List<AscCertificateInfo> existing;
    try {
      existing = await distributionClient.listDistributionCertificates();
    } on Object {
      return _quotaAdvice(error.message, const []);
    }
    return _quotaAdvice(error.message, existing);
  }

  static String _quotaAdvice(String reason, List<AscCertificateInfo> existing) {
    final message = StringBuffer(
      'Apple refused a new Apple Distribution certificate: $reason\n'
      'xcross never revokes distribution certificates, because they belong '
      "to the team's release pipeline.\n",
    );
    if (existing.isNotEmpty) {
      message.writeln('Distribution certificates on the team:');
      for (final certificate in existing) {
        message.writeln(
          '  - ${certificate.name.isEmpty ? '(unnamed)' : certificate.name} '
          '(id ${certificate.id}, expires '
          '${certificate.expirationDate ?? 'unknown'})',
        );
      }
    }
    message.write(
      'Either revoke one at developer.apple.com, or import an existing '
      'certificate and its private key: '
      'xcross auth --import-distribution <identity.pem>',
    );
    return message.toString();
  }

  /// Finds or registers exactly [bundleId]. Registration failing with a
  /// conflict means another team owns the identifier, and no profile this
  /// team issues could ever sign it for the App Store.
  Future<AscBundleId> _findOrRegisterOwnedBundleId(String bundleId) async {
    final existing = await client.findBundleId(bundleId);
    if (existing != null) return existing;
    try {
      return await client.registerBundleId(
        identifier: bundleId,
        name: ProvisioningIdentifiers.appName(bundleId),
      );
    } on AppleApiError catch (error) {
      if (error.statusCode != 409) rethrow;
      throw AppleError(
        'Could not register the App ID $bundleId: ${error.message}\n'
        'App Store builds need an App ID this team owns. The identifier is '
        'probably registered by another team; use a bundle id your team owns.',
      );
    }
  }

  /// Ad Hoc profiles carry every enabled, explicitly iOS-class device on the
  /// team. Unknown classes/statuses are not safe distribution profile inputs.
  Future<List<String>> _adHocDeviceIds() async {
    final ids = [
      for (final device in await client.listDevices())
        if (const {'IPHONE', 'IPAD', 'IPOD'}.contains(device.deviceClass) &&
            device.status == 'ENABLED')
          device.id,
    ];
    if (ids.isEmpty) {
      throw const AppleError(
        'An Ad Hoc profile needs at least one enabled registered iOS device, and '
        'this team has none. Register a device first, or use the App Store '
        'method.',
      );
    }
    return ids;
  }

  Future<void> _writeState(
    String statePath, {
    required String? certificateId,
    required String serialNumber,
    required String? expirationDate,
  }) => hostServices.host.fileSystem
      .file(statePath)
      .writeAsString(
        jsonEncode({
          'certificateId': certificateId,
          'certificateSerialNumber': serialNumber,
          'certificateExpirationDate': expirationDate,
        }),
      );

  /// Imports an existing Apple Distribution identity into [identityDir], so
  /// a team at its certificate quota can reuse the one its pipeline holds.
  ///
  /// [pem] is what `openssl pkcs12 -in identity.p12 -nodes` prints: a
  /// CERTIFICATE block and a `RSA PRIVATE KEY` (PKCS#1) or `PRIVATE KEY`
  /// (PKCS#8) block, possibly with `Bag Attributes` noise and CA
  /// certificates around them. Alternatively pass the certificate as DER
  /// ([certificateDer], an Apple `.cer`) and the key as [privateKeyPem].
  ///
  /// The key must match the certificate, the certificate must be an Apple
  /// Distribution or iPhone Distribution one, and it must be unexpired. With
  /// a [lookupClient] the serial must also still be on the team, and its
  /// resource id is recorded.
  Future<ImportedDistributionIdentity> importDistributionIdentity({
    required String identityDir,
    String? pem,
    Uint8List? certificateDer,
    String? privateKeyPem,
    DevelopmentProvisioningClient? lookupClient,
    DateTime? now,
  }) async {
    final blocks = [
      for (final text in [?pem, ?privateKeyPem]) ..._pemBlocks(text),
    ];
    if (blocks.any((block) => block.label == 'ENCRYPTED PRIVATE KEY')) {
      throw const AppleError(
        'The private key is encrypted. Export it without a passphrase, e.g. '
        'openssl pkcs12 -in identity.p12 -nodes -out identity.pem',
      );
    }
    final keyBlocks = [
      for (final block in blocks)
        if (block.label == 'PRIVATE KEY' || block.label == 'RSA PRIVATE KEY')
          block,
    ];
    if (keyBlocks.length != 1) {
      throw AppleError(
        keyBlocks.isEmpty
            ? 'No private key found. Expected a "PRIVATE KEY" or '
                  '"RSA PRIVATE KEY" PEM block.'
            : 'Found ${keyBlocks.length} private keys; import one identity '
                  'at a time.',
      );
    }
    final keyPem = keyBlocks.single.text;
    final privateKey = parsePrivateKey(keyPem, 'imported private key');

    final certificateDers = [
      ?certificateDer,
      for (final block in blocks)
        if (block.label == 'CERTIFICATE') base64.decode(block.body),
    ];
    if (certificateDers.isEmpty) {
      throw const AppleError('No certificate found to import.');
    }
    // openssl may print the CA chain too; the leaf is the one the key fits.
    ParsedCertificate? certificate;
    String? certificatePem;
    for (final der in certificateDers) {
      final candidatePem = wrapDerAsPem(base64.encode(der));
      final ParsedCertificate candidate;
      try {
        candidate = parseCertificatePem(candidatePem, 'imported certificate');
      } on AppleError {
        continue;
      }
      if (candidate.publicKey?.modulus == privateKey.modulus &&
          candidate.publicKey?.publicExponent == privateKey.publicExponent) {
        certificate = candidate;
        certificatePem = candidatePem;
        break;
      }
    }
    if (certificate == null || certificatePem == null) {
      throw const AppleError(
        'The private key does not match the certificate being imported.',
      );
    }

    final commonName = certificate.commonName;
    if (!isDistributionCommonName(commonName)) {
      throw AppleError(
        '"$commonName" is not a distribution certificate. Import an Apple '
        'Distribution (or iPhone Distribution) certificate.',
      );
    }
    final effectiveNow = (now ?? DateTime.now()).toUtc();
    final notAfter = certificate.notAfter;
    if (notAfter == null) {
      throw AppleError('Certificate "$commonName" has no expiry date.');
    }
    final expiry = notAfter.toUtc();
    if (!expiry.isAfter(effectiveNow)) {
      throw AppleError(
        'Certificate "$commonName" expired at ${expiry.toIso8601String()}.',
      );
    }

    final serialNumber = _serialNumberFromCertificatePem(certificatePem);
    String? certificateId;
    if (lookupClient != null) {
      final ids = await lookupClient.findCertificateIdsBySerial(serialNumber);
      if (ids.isEmpty) {
        throw AppleError(
          'Certificate "$commonName" (serial $serialNumber) is not on this '
          'team; it may have been revoked or belong to another team.',
        );
      }
      certificateId = ids.first;
    }

    final fileSystem = hostServices.host.fileSystem;
    await fileSystem.directory(identityDir).create(recursive: true);
    final paths = hostServices.host.paths.context;
    final certPath = paths.join(identityDir, 'cert.pem');
    final keyPath = paths.join(identityDir, 'key.pem');
    await fileSystem.file(certPath).writeAsString(certificatePem);
    await AscCsr.writePrivateKeyPem(
      keyPath,
      keyPem,
      hostServices: hostServices,
    );
    await _writeState(
      paths.join(identityDir, 'state.json'),
      certificateId: certificateId,
      serialNumber: serialNumber,
      expirationDate: expiry.toIso8601String(),
    );
    return ImportedDistributionIdentity(
      certificatePemPath: certPath,
      privateKeyPemPath: keyPath,
      commonName: commonName,
      serialNumber: serialNumber,
      expirationDate: expiry,
      certificateId: certificateId,
    );
  }

  /// Whether [commonName] names a distribution signing certificate:
  /// `Apple Distribution: ...` (current) or `iPhone Distribution: ...`
  /// (pre-2019). Development ones read `Apple Development` / `iPhone
  /// Developer`.
  static bool isDistributionCommonName(String commonName) =>
      commonName.startsWith('Apple Distribution:') ||
      commonName.startsWith('iPhone Distribution:');

  static Iterable<({String label, String body, String text})> _pemBlocks(
    String text,
  ) sync* {
    final pattern = RegExp(
      r'-----BEGIN ([A-Z0-9 ]+)-----([\s\S]*?)-----END \1-----',
    );
    for (final match in pattern.allMatches(text)) {
      final body = match.group(2)!.replaceAll(RegExp(r'\s'), '');
      final label = match.group(1)!;
      final lines = [
        for (var i = 0; i < body.length; i += 64)
          body.substring(i, min(i + 64, body.length)),
      ];
      yield (
        label: label,
        body: body,
        text:
            '-----BEGIN $label-----\n${lines.join('\n')}\n'
            '-----END $label-----\n',
      );
    }
  }

  Future<void> _findOrRegisterDevice(String udid) async {
    await client.findDeviceByUdid(udid) ??
        await client.registerDevice(udid: udid, name: udid);
  }

  Future<AscBundleId> _findOrRegisterBundleId(String bundleId) async =>
      await client.findBundleId(bundleId) ??
      await client.registerBundleId(
        identifier: bundleId,
        name: ProvisioningIdentifiers.appName(bundleId),
      );

  /// Registers any missing App Groups and enables the App Groups capability
  /// on the bundle id, so the issued profile's entitlements actually carry
  /// `com.apple.security.application-groups`.
  ///
  /// Without this an app and its share extension are each sandboxed into
  /// their own container and cannot exchange the shared files/data an
  /// extension exists to hand over.
  Future<void> _assignAppGroups({
    required AscBundleId bundleIdResource,
    required List<String> appGroups,
    ProvisioningProgress? onProgress,
  }) async {
    if (appGroups.isEmpty) return;

    try {
      final resourceIds = <String>[];
      for (final identifier in appGroups) {
        final existing = await client.findAppGroup(identifier);
        if (existing != null) {
          resourceIds.add(existing.id);
          continue;
        }
        final created = await client.registerAppGroup(
          identifier: identifier,
          name: ProvisioningIdentifiers.appName(identifier),
        );
        resourceIds.add(created.id);
      }

      await client.assignAppGroups(
        bundleIdResourceId: bundleIdResource.id,
        appGroupResourceIds: resourceIds,
      );
    } on AppGroupsUnsupported {
      // Not a failure to retry: this credential type simply cannot attach a
      // group. Stay quiet here — the caller inspects the issued profile and
      // reports what was actually granted, which is the fact that matters and
      // covers the case where a group was attached by other means.
    } on Object catch (error) {
      // Never fatal: the app, its extensions and their profiles are all valid
      // without a shared container. Only the data hand-off between an
      // extension and its host app is missing, so an App Groups problem must
      // not cost the user their build.
      final unauthorized =
          error is AppleApiError &&
          (error.statusCode == 401 || error.statusCode == 403);
      onProgress?.call(
        unauthorized
            ? 'App Groups (${appGroups.join(', ')}) could not be enabled: '
                  'Apple rejected these credentials for the legacy '
                  'provisioning endpoint ($error). The app and its extensions '
                  'still install, but they cannot share data until this is '
                  'fixed.'
            : 'Could not enable App Groups (${appGroups.join(', ')}) on '
                  '${bundleIdResource.identifier}: $error',
      );
    }
  }

  /// Prefix every profile xcross creates is named with, which is how its own
  /// are told apart from a release profile another tool made for the same App
  /// ID. Minted as `xcross Development <microseconds>`.
  static const profileNamePrefix = 'xcross Development ';

  /// Frees a development-profile slot, but only of a profile xcross made.
  ///
  /// The rule used to be xtool's "delete the bundle's profile if it has exactly
  /// one" (free teams are limited to one), which also matched a profile somebody
  /// else's tooling created: against an App ID that ships - and this branch now
  /// keeps the real bundle id when the team owns it - that one profile is the
  /// App Store one, and deleting it takes the team's release pipeline down with
  /// it.
  Future<void> _freeProfileSlot(
    String bundleIdResourceId,
    ProvisioningProgress? onProgress,
  ) async {
    final existing = await client.listProfilesForBundle(bundleIdResourceId);
    if (existing.length != 1) return;
    final only = existing.single;
    if (only.name.startsWith(profileNamePrefix)) {
      await client.deleteProfile(only.id);
      return;
    }
    if (only.isDevelopment) {
      onProgress?.call(
        'Replacing the development profile "${only.name}" - it occupies the '
        'only profile slot for this App ID.',
      );
      await client.deleteProfile(only.id);
      return;
    }
    onProgress?.call(
      'Leaving the existing profile "${only.name}" alone - xcross did not '
      'create it and it is not a development profile.',
    );
  }

  /// Switches on the capabilities an app's entitlements need, so the profile
  /// Apple issues actually grants them.
  ///
  /// Additive and idempotent: an App ID that already has them - a shipping one
  /// usually does - costs a single lookup.
  Future<void> _ensureCapabilities({
    required String bundleId,
    required AscBundleId bundleIdResource,
    required Set<String> capabilities,
    ProvisioningProgress? onProgress,
  }) async {
    if (capabilities.isEmpty) return;
    void warnUnsupported() => onProgress?.call(
      'This backend cannot switch App ID capabilities on, so any the app '
      'declares (Sign in with Apple, Associated Domains, push) will be '
      'missing from its profile. Use an App Store Connect API key for those.',
    );
    final Set<String> enabled;
    try {
      enabled = await client.listEnabledCapabilities(bundleIdResource.id);
    } on CapabilitiesUnsupported {
      return warnUnsupported();
    }
    for (final type in capabilities.difference(enabled).toList()..sort()) {
      try {
        await client.enableCapability(
          bundleIdResourceId: bundleIdResource.id,
          capabilityType: type,
        );
        onProgress?.call('Enabled the $type capability on $bundleId');
      } on CapabilitiesUnsupported {
        return warnUnsupported();
      } on CapabilityRefused catch (refused) {
        onProgress?.call('$refused\n  $bundleId is provisioned without it.');
      } on AppleApiError catch (error) {
        // A capability the team cannot have must not cost it the build: the
        // app still installs and runs without the one entitlement.
        onProgress?.call(
          'Could not enable the $type capability: ${error.message}\n'
          '  $bundleId is provisioned without it.',
        );
      }
    }
  }

  Future<List<String>> _teamCertificateIds(String serialNumber) async {
    final ids = await client.findCertificateIdsBySerial(serialNumber);
    if (ids.isEmpty) {
      throw AppleError(
        'Signing certificate serial $serialNumber is not on '
        'the team after issuance. Run xcross auth again, or revoke stale '
        'certificates at developer.apple.com.',
      );
    }
    return ids;
  }

  /// xtool attaches every iPhone/iPad/iPod on the team, not just the current
  /// UDID — Apple's profile create is picky about device membership.
  Future<List<String>> _profileDeviceIds(List<String> deviceUdids) async {
    final ids = {
      for (final device in await client.listDevices())
        if (device.supportsIosApps || deviceUdids.contains(device.udid))
          device.id,
    }.toList();
    if (ids.isEmpty) {
      throw const AppleError(
        'No iOS devices are registered on this team. Plug in a device and '
        'retry.',
      );
    }
    return ids;
  }

  /// xtool `DeveloperServicesFetchCertificateOperation.perform`: reuse the
  /// local identity when its serial is still on the team and unexpired;
  /// otherwise revoke development certificates and create a new one. Returns
  /// the certificate's serial number.
  Future<String> _loadOrIssueIdentity({
    required String certPath,
    required String keyPath,
    required String statePath,
    ProvisioningProgress? onProgress,
  }) async {
    final cached = await _cachedSerialNumber(statePath, certPath, keyPath);
    if (cached != null) {
      final teamIds = await client.findCertificateIdsBySerial(cached);
      if (teamIds.isNotEmpty) return cached;
      onProgress?.call(
        'Cached Development certificate serial $cached is '
        'gone from the team; revoking leftovers and re-issuing.',
      );
      await _revokeAllDevelopmentCertificates(onProgress: onProgress);
    }
    final serialNumber = await _issueAndPersistIdentity(
      certPath: certPath,
      keyPath: keyPath,
      statePath: statePath,
      onProgress: onProgress,
    );
    return serialNumber;
  }

  Future<String> _issueAndPersistIdentity({
    required String certPath,
    required String keyPath,
    required String statePath,
    ProvisioningProgress? onProgress,
  }) async {
    final csr = AscCsr.generate();
    final certificate = await _issueDevelopmentCertificate(
      csr.csrPem,
      onProgress: onProgress,
    );
    await hostServices.host.fileSystem
        .file(certPath)
        .writeAsString(wrapDerAsPem(certificate.certificateContentBase64));
    await AscCsr.writePrivateKeyPem(
      keyPath,
      AscCsr.privateKeyToPem(csr.privateKey),
      hostServices: hostServices,
    );
    final serialNumber =
        certificate.serialNumber ??
        _serialNumberFromCertificatePem(
          await hostServices.host.fileSystem.file(certPath).readAsString(),
        );
    await hostServices.host.fileSystem
        .file(statePath)
        .writeAsString(
          jsonEncode({
            'certificateId': certificate.id,
            'certificateSerialNumber': serialNumber,
            'certificateExpirationDate': certificate.expirationDate,
          }),
        );
    return serialNumber;
  }

  /// Issues a Development certificate. On HTTP 409 (quota), revoke development
  /// certificates on the team first, as in xtool's free-team
  /// `replaceCertificates`.
  Future<AscCertificate> _issueDevelopmentCertificate(
    String csrPem, {
    ProvisioningProgress? onProgress,
  }) async {
    try {
      return await client.createDevelopmentCertificate(csrPem: csrPem);
    } on AppleApiError catch (error) {
      if (error.statusCode != 409) rethrow;
      // A 409 with nothing to revoke means a *pending* request, which
      // revoking cannot clear; surface it rather than retrying pointlessly.
      final existing = await client.listCertificateIds();
      if (existing.isEmpty) rethrow;
      await _revokeAllDevelopmentCertificates(
        knownIds: existing,
        onProgress: onProgress,
      );
      final certificate = await client.createDevelopmentCertificate(
        csrPem: csrPem,
      );
      return certificate;
    }
  }

  Future<void> _revokeAllDevelopmentCertificates({
    List<String>? knownIds,
    ProvisioningProgress? onProgress,
  }) async {
    for (final id in knownIds ?? await client.listCertificateIds()) {
      onProgress?.call(
        'Revoking certificate $id: its private key is not on this machine. '
        'Apps still signed with it must be re-signed.',
      );
      await client.revokeCertificate(id);
    }
  }

  /// Validate the actual cached distribution identity, not only its sidecar.
  /// Invalid material is reissued through the non-revoking distribution path.
  Future<String?> _cachedDistributionSerialNumber(
    String statePath,
    String certPath,
    String keyPath,
  ) async {
    final serial = await _cachedSerialNumber(statePath, certPath, keyPath);
    if (serial == null) return null;
    try {
      final fs = hostServices.host.fileSystem;
      final pem = await fs.file(certPath).readAsString();
      final certificate = parseCertificatePem(pem, certPath);
      final key = parsePrivateKey(
        await fs.file(keyPath).readAsString(),
        keyPath,
      );
      final now = DateTime.now().toUtc();
      if (!isDistributionCommonName(certificate.commonName) ||
          certificate.publicKey?.modulus != key.modulus ||
          certificate.publicKey?.publicExponent != key.publicExponent ||
          certificate.notBefore == null ||
          certificate.notAfter == null ||
          now.isBefore(certificate.notBefore!) ||
          !certificate.notAfter!.isAfter(now) ||
          _serialNumberFromCertificatePem(pem) != serial) {
        return null;
      }
      return serial;
    } on Object {
      return null;
    }
  }

  Future<String?> _cachedSerialNumber(
    String statePath,
    String certPath,
    String keyPath,
  ) async {
    bool exists(String path) =>
        hostServices.host.fileSystem.file(path).existsSync();
    final hasCachedFiles =
        exists(statePath) && exists(certPath) && exists(keyPath);
    if (!hasCachedFiles) return null;
    try {
      final stateText = await hostServices.host.fileSystem
          .file(statePath)
          .readAsString();
      final state = jsonDecode(stateText);
      if (state is! Map) return null;
      final expiry = DateTime.tryParse(
        state['certificateExpirationDate'] as String? ?? '',
      );
      if (expiry == null) return null;
      final isUnexpired = expiry.toUtc().isAfter(DateTime.now().toUtc());
      if (!isUnexpired) return null;
      final serial =
          state['certificateSerialNumber'] as String? ??
          _serialNumberFromCertificatePem(
            await hostServices.host.fileSystem.file(certPath).readAsString(),
          );
      return serial.isEmpty ? null : serial;
    } on Object {
      // A corrupt or unreadable cache is never fatal: re-issue instead.
      return null;
    }
  }

  /// Apple's `filter[serialNumber]` wants the uppercase hex form of the
  /// certificate serial (no `0x`, no colons), matching what the certificates
  /// API returns in `attributes.serialNumber`.
  static String _serialNumberFromCertificatePem(String pem) {
    final tbs = X509Utils.x509CertificateFromPem(pem).tbsCertificate;
    if (tbs == null) {
      throw const AppleError('Certificate PEM is missing a TBS certificate');
    }
    final hex = tbs.serialNumber.toRadixString(16).toUpperCase();
    return hex.length.isOdd ? '0$hex' : hex;
  }
}
