// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_models.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/src/shared/appstoreconnect/asc_jwt.dart';
import 'package:apple_developer_kit/src/shared/appstoreconnect/asc_payloads.dart';
import 'package:http/http.dart' as http;

/// An Apple provisioning API error, carrying the HTTP status so callers can
/// branch on codes like 409 without caring which backend produced it.
final class AppleApiError extends AppleError {
  const AppleApiError(this.statusCode, String message) : super(message);

  final int statusCode;
}

/// The provisioning operations xcross needs, shared by the two backends that
/// can supply them: the modern App Store Connect API (`AscClient`, API key)
/// and Apple's legacy developerservices2 endpoints
/// (`DeveloperServicesClient`, Apple ID session).
abstract interface class DevelopmentProvisioningClient {
  Future<AscCertificate> createDevelopmentCertificate({required String csrPem});

  /// Resource ids of development certificates eligible for quota recovery.
  /// ASC restricts this to DEVELOPMENT / IOS_DEVELOPMENT. The legacy
  /// DeveloperServices endpoint already returns its development collection.
  Future<List<String>> listCertificateIds();

  /// Resource ids of certificates whose `serialNumber` attribute equals
  /// [serialNumber]. Used to resolve the team-side id before attaching a
  /// cert to a profile (xtool never uses the create-response id alone).
  Future<List<String>> findCertificateIdsBySerial(String serialNumber);

  Future<void> revokeCertificate(String certificateId);

  Future<List<AscDevice>> listDevices();

  Future<AscDevice> registerDevice({
    required String udid,
    required String name,
  });

  Future<AscDevice?> findDeviceByUdid(String udid);

  Future<AscBundleId?> findBundleId(String identifier);

  Future<AscBundleId> registerBundleId({
    required String identifier,
    required String name,
  });

  /// App Groups on the team whose `identifier` equals [identifier].
  Future<AscAppGroup?> findAppGroup(String identifier);

  /// Registers a new App Group.
  Future<AscAppGroup> registerAppGroup({
    required String identifier,
    required String name,
  });

  /// Enables the App Groups capability on [bundleIdResourceId] and links
  /// [appGroupResourceIds] to it.
  Future<void> assignAppGroups({
    required String bundleIdResourceId,
    required List<String> appGroupResourceIds,
  });

  /// Profiles currently linked to [bundleIdResourceId], with the name each was
  /// created under.
  ///
  /// xcross deletes only the profiles it created itself, so it has to be able to
  /// tell its own (`xcross Development <micros>`) from a release profile a
  /// pipeline made for the same App ID.
  Future<List<AscProfileRef>> listProfilesForBundle(String bundleIdResourceId);

  /// Capability types currently switched on for [bundleIdResourceId].
  ///
  /// A profile only grants what the App ID has enabled, and the signer takes its
  /// entitlements from the profile, so a declared entitlement is inert until the
  /// matching capability is on. Sign in with Apple and Associated Domains are the
  /// ones that bite: without them `ASAuthorizationController` refuses to present,
  /// and `ASWebAuthenticationSession.Callback.https` fails instantly with "Login
  /// was cancelled".
  Future<Set<String>> listEnabledCapabilities(String bundleIdResourceId);

  /// Switches one capability type on for [bundleIdResourceId].
  ///
  /// Throws [CapabilityRefused] when Apple answers with a conflict and the
  /// capability is still off afterwards.
  Future<void> enableCapability({
    required String bundleIdResourceId,
    required String capabilityType,
  });

  Future<void> deleteProfile(String profileId);

  Future<AscProfile> createProfile({
    required String name,
    required String bundleIdResourceId,
    required List<String> certificateResourceIds,
    required List<String> deviceResourceIds,
  });

  void close();
}

/// Distribution provisioning: Apple Distribution certificates and App Store /
/// Ad Hoc profiles.
///
/// Only [AscClient] implements it. Distribution needs an App Store Connect
/// API key: the Apple ID session backend (developerservices2) is kept to
/// development signing, which is all a personal session should be trusted
/// with.
abstract interface class DistributionProvisioningClient
    implements DevelopmentProvisioningClient {
  /// Issues an Apple Distribution (`DISTRIBUTION`) certificate for [csrPem].
  Future<AscCertificate> createDistributionCertificate({
    required String csrPem,
  });

  /// The team's distribution certificates (`DISTRIBUTION` and the older
  /// `IOS_DISTRIBUTION`), so a quota error can name what holds the slots.
  Future<List<AscCertificateInfo>> listDistributionCertificates();

  /// Creates a profile of an explicit [profileType] (`IOS_APP_STORE`,
  /// `IOS_APP_ADHOC`, ...). An App Store profile takes no devices.
  Future<AscProfile> createProfileOfType({
    required String name,
    required String profileType,
    required String bundleIdResourceId,
    required List<String> certificateResourceIds,
    List<String> deviceResourceIds = const [],
  });
}

/// Thin client for the subset of the App Store Connect API needed to
/// provision iOS Development signing (certificates, devices, bundle ids,
/// profiles) using only a Team-scoped API key - no interactive Apple ID
/// login.
final class AscClient implements DistributionProvisioningClient {
  AscClient(this.credentials, {required http.Client httpClient})
    : _http = httpClient;

  final AscCredentials credentials;
  final http.Client _http;

  static const _baseUrl = 'https://api.appstoreconnect.apple.com/v1';

  @override
  Future<AscCertificate> createDevelopmentCertificate({
    required String csrPem,
  }) async => AscCertificate.fromJson(
    _data(
      await _post(
        '/certificates',
        AscPayloads.certificate(
          certificateType: 'IOS_DEVELOPMENT',
          csrPem: csrPem,
        ),
      ),
    ),
  );

  @override
  Future<AscCertificate> createDistributionCertificate({
    required String csrPem,
  }) async => AscCertificate.fromJson(
    _data(
      await _post(
        '/certificates',
        AscPayloads.certificate(
          certificateType: 'DISTRIBUTION',
          csrPem: csrPem,
        ),
      ),
    ),
  );

  @override
  Future<List<AscCertificateInfo>> listDistributionCertificates() async => [
    for (final entry in await _allPages(
      '/certificates?filter[certificateType]=DISTRIBUTION,IOS_DISTRIBUTION'
      '&limit=200',
    ))
      AscCertificateInfo.fromJson(entry),
  ];

  @override
  Future<AscProfile> createProfileOfType({
    required String name,
    required String profileType,
    required String bundleIdResourceId,
    required List<String> certificateResourceIds,
    List<String> deviceResourceIds = const [],
  }) async => AscProfile.fromJson(
    _data(
      await _post(
        '/profiles',
        AscPayloads.profile(
          name: name,
          profileType: profileType,
          bundleIdResourceId: bundleIdResourceId,
          certificateResourceIds: certificateResourceIds,
          deviceResourceIds: deviceResourceIds,
        ),
      ),
    ),
  );

  @override
  Future<List<String>> listCertificateIds() async => [
    for (final entry in await _allPages(
      '/certificates?filter[certificateType]=DEVELOPMENT,IOS_DEVELOPMENT&limit=200',
    ))
      if (const {
        'DEVELOPMENT',
        'IOS_DEVELOPMENT',
      }.contains((entry['attributes'] as Map?)?['certificateType']))
        entry['id'] as String,
  ];

  @override
  Future<List<String>> findCertificateIdsBySerial(String serialNumber) async =>
      _ids(
        await _get(
          '/certificates?filter[serialNumber]='
          '${Uri.encodeQueryComponent(serialNumber)}',
        ),
      );

  @override
  Future<void> revokeCertificate(String certificateId) =>
      _delete('/certificates/$certificateId');

  // A read every API key may make (team or individual); provisioning reads
  // may still be refused.
  /// Throws when Apple rejects the credentials for a plain read.
  Future<void> checkAccess() async {
    await _get('/apps?limit=1');
  }

  @override
  Future<List<AscDevice>> listDevices() async => [
    for (final entry in await _allPages('/devices?limit=200'))
      AscDevice.fromJson(entry),
  ];

  @override
  Future<AscDevice> registerDevice({
    required String udid,
    required String name,
  }) async => AscDevice.fromJson(
    _data(await _post('/devices', AscPayloads.device(udid: udid, name: name))),
  );

  /// Apple limits device registrations per membership year - always check
  /// with this before [registerDevice] instead of blindly re-registering.
  @override
  Future<AscDevice?> findDeviceByUdid(String udid) async => _firstOrNull(
    await _get('/devices?filter[udid]=${Uri.encodeQueryComponent(udid)}'),
    AscDevice.fromJson,
  );

  @override
  Future<AscBundleId?> findBundleId(String identifier) async {
    // `filter[identifier]` is a prefix match, not an exact one: querying
    // `com.example.App` also returns `com.example.App.Share-Extension`, and
    // the app's own id is not necessarily first. Taking the first row would
    // sign the app with an extension's App ID, so the exact match is picked
    // out here (mirroring the developerservices2 client).
    final page = await _get(
      '/bundleIds?filter[identifier]=${Uri.encodeQueryComponent(identifier)}'
      '&limit=200',
    );
    for (final entry in page['data'] as List) {
      final bundleId = AscBundleId.fromJson(
        (entry as Map).cast<String, dynamic>(),
      );
      if (bundleId.identifier == identifier) return bundleId;
    }
    return null;
  }

  @override
  Future<AscBundleId> registerBundleId({
    required String identifier,
    required String name,
  }) async => AscBundleId.fromJson(
    _data(
      await _post(
        '/bundleIds',
        AscPayloads.bundleId(identifier: identifier, name: name),
      ),
    ),
  );

  /// App Groups cannot be provisioned with an App Store Connect API key.
  ///
  /// Every route was tried against a live key and each is a dead end:
  ///
  /// * `api.appstoreconnect.apple.com` has no App Groups resource. Apple's
  ///   own OpenAPI specification declares 966 paths and not one mentions App
  ///   Groups; `/v1/appGroups` and `/v1/applicationGroups` both 404.
  /// * The `APP_GROUPS` capability *can* be switched on through
  ///   `/v1/bundleIdCapabilities` (it answers 201), but it cannot be pointed
  ///   at a group: `CapabilitySetting.key` accepts only `ICLOUD_VERSION`,
  ///   `DATA_PROTECTION_PERMISSION_LEVEL` and `APPLE_ID_AUTH_APP_CONSENT`,
  ///   and Apple rejects `APP_GROUP_IDENTIFIERS` with a 409 naming those
  ///   three.
  /// * With the capability on but no group linked, an issued profile grants
  ///   `com.apple.security.application-groups: []`, an empty array. Signing
  ///   an app with a real group against such a profile is refused by installd
  ///   with `0xe8008015 (A valid provisioning profile for this executable was
  ///   not found)`, so the empty array cannot be worked around locally.
  /// * developerservices2, which does expose App Groups, refuses API keys.
  ///   Its 403 quotes the same "properly configured and signed" wording
  ///   api.appstoreconnect.apple.com uses, but a key that works there is
  ///   rejected here under every JWT audience tried, so the shared wording is
  ///   coincidental rather than a shared validator.
  ///
  /// Reporting this as a distinct error lets the provisioning layer print one
  /// clear message instead of a confusing HTTP failure. Signing in with
  /// `xcross auth --apple-id` is the only path that provisions App Groups.
  @override
  Future<AscAppGroup?> findAppGroup(String identifier) =>
      Future.error(const AppGroupsUnsupported());

  @override
  Future<AscAppGroup> registerAppGroup({
    required String identifier,
    required String name,
  }) => Future.error(const AppGroupsUnsupported());

  @override
  Future<void> assignAppGroups({
    required String bundleIdResourceId,
    required List<String> appGroupResourceIds,
  }) => Future.error(const AppGroupsUnsupported());

  @override
  Future<List<AscProfileRef>> listProfilesForBundle(
    String bundleIdResourceId,
  ) async => [
    for (final entry in _collection(
      await _get('/bundleIds/$bundleIdResourceId/profiles'),
    ))
      AscProfileRef.fromJson(entry),
  ];

  @override
  Future<Set<String>> listEnabledCapabilities(String bundleIdResourceId) async {
    final json = await _get(
      '/bundleIds/$bundleIdResourceId/bundleIdCapabilities',
    );
    return {
      for (final entry in _collection(json))
        if (entry case {'attributes': {'capabilityType': final String type}})
          type,
    };
  }

  @override
  Future<void> enableCapability({
    required String bundleIdResourceId,
    required String capabilityType,
  }) async {
    try {
      await _post(
        '/bundleIdCapabilities',
        AscPayloads.capability(
          bundleIdResourceId: bundleIdResourceId,
          capabilityType: capabilityType,
        ),
      );
    } on AppleApiError catch (error) {
      if (error.statusCode != 409) rethrow;
      // 409 means either "already on" or "refused"; only the listing can tell.
      final enabled = await listEnabledCapabilities(bundleIdResourceId);
      if (!enabled.contains(capabilityType)) {
        throw CapabilityRefused(capabilityType, error.message);
      }
    }
  }

  @override
  Future<void> deleteProfile(String profileId) =>
      _delete('/profiles/$profileId');

  /// Creates a new `IOS_APP_DEVELOPMENT` provisioning profile linking
  /// [bundleIdResourceId], [certificateResourceIds], and
  /// [deviceResourceIds] (all App Store Connect resource ids, not the
  /// human-readable identifiers/UDIDs).
  @override
  Future<AscProfile> createProfile({
    required String name,
    required String bundleIdResourceId,
    required List<String> certificateResourceIds,
    required List<String> deviceResourceIds,
  }) async => AscProfile.fromJson(
    _data(
      await _post(
        '/profiles',
        AscPayloads.profile(
          name: name,
          bundleIdResourceId: bundleIdResourceId,
          certificateResourceIds: certificateResourceIds,
          deviceResourceIds: deviceResourceIds,
        ),
      ),
    ),
  );

  @override
  void close() => _http.close();

  /// A fresh short-lived JWT per request; see [AscJwt].
  Future<Map<String, String>> _headers() async => {
    'Authorization': 'Bearer ${await AscJwt.generate(credentials)}',
    'Content-Type': 'application/json',
  };

  /// Follow Apple's links.next, but never send credentials to another origin.
  Future<List<Map<String, dynamic>>> _allPages(String path) async {
    final entries = <Map<String, dynamic>>[];
    final seen = <String>{};
    String? next = path;
    while (next != null) {
      final uri = Uri.parse('$_baseUrl/').resolve(
        next.startsWith('/') && !next.startsWith('/v1/') ? '/v1$next' : next,
      );
      if (uri.scheme != 'https' ||
          uri.host != 'api.appstoreconnect.apple.com' ||
          uri.port != 443 ||
          !uri.path.startsWith('/v1/')) {
        throw const AppleError('Invalid App Store Connect pagination URL.');
      }
      if (!seen.add(uri.toString())) {
        throw const AppleError('Repeated App Store Connect pagination URL.');
      }
      final page = _decode(await _http.get(uri, headers: await _headers()));
      entries.addAll(_collection(page));
      next = (page['links'] as Map?)?['next'] as String?;
    }
    return entries;
  }

  Future<Map<String, dynamic>> _get(String path) async => _decode(
    await _http.get(Uri.parse('$_baseUrl$path'), headers: await _headers()),
  );

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async => _decode(
    await _http.post(
      Uri.parse('$_baseUrl$path'),
      headers: await _headers(),
      body: jsonEncode(body),
    ),
  );

  Future<void> _delete(String path) async {
    _decode(
      await _http.delete(
        Uri.parse('$_baseUrl$path'),
        headers: await _headers(),
      ),
    );
  }

  /// Decodes a JSON:API response, throwing [AppleApiError] (surfacing the
  /// `errors[].detail` App Store Connect sends) on any non-2xx status.
  Map<String, dynamic> _decode(http.Response response) {
    final Object? decoded = response.body.isEmpty
        ? null
        : jsonDecode(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppleApiError(
        response.statusCode,
        'App Store Connect API error (HTTP ${response.statusCode}): '
        '${_firstErrorDetail(decoded) ?? response.body}',
      );
    }
    // A successful DELETE answers 204 with no body.
    if (decoded == null) return const {};
    return (decoded as Map).cast<String, dynamic>();
  }

  static String? _firstErrorDetail(Object? decoded) {
    if (decoded case {'errors': [final Map<Object?, Object?> first, ...]}) {
      return (first['detail'] ?? first['title'])?.toString();
    }
    return null;
  }

  static Map<String, dynamic> _data(Map<String, dynamic> json) =>
      (json['data'] as Map).cast<String, dynamic>();

  static List<Map<String, dynamic>> _collection(Map<String, dynamic> json) => [
    for (final entry in json['data'] as List)
      (entry as Map).cast<String, dynamic>(),
  ];

  static List<String> _ids(Map<String, dynamic> json) => [
    for (final entry in json['data'] as List) (entry as Map)['id'] as String,
  ];

  /// Apple answers a `filter[...]` lookup with a collection, so "not found"
  /// is an empty `data` array rather than a 404.
  static T? _firstOrNull<T>(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic> json) fromJson,
  ) {
    final data = json['data'] as List;
    if (data.isEmpty) return null;
    return fromJson((data.first as Map).cast<String, dynamic>());
  }
}
