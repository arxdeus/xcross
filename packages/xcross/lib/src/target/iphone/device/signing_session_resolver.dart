// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/developer_services_client.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/anisette_provider.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/omnisette_provider.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_session_store.dart';
import 'package:apple_developer_kit/shared/secure/local_cipher.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/auth/signing_availability.dart';
import 'package:xcross/src/shared/auth/signing_session.dart';
import 'package:xcross/src/shared/device/signing_http_client_factory.dart';
import 'package:xcross/src/shared/errors/errors.dart';

@internal
abstract interface class SigningSessionProvider {
  /// An authenticated session, ready to provision.
  ///
  /// Throws [SigningServiceUnavailable] when Apple cannot be used right now
  /// but the saved credentials name an account whose cached signing material
  /// may still sign the app: no network, an expired Apple ID session, or
  /// [SigningSessionResolver.offlineEnvVar] set.
  Future<SigningSession> resolve();
}

@internal
final class SigningSessionResolver implements SigningSessionProvider {
  const SigningSessionResolver({
    required this.hostServices,
    required this.httpClients,
  });
  final AppleHostServices hostServices;
  final SigningHttpClientFactory httpClients;

  /// Set to any value to skip Apple entirely and sign with the certificate
  /// and profiles an earlier online run cached.
  static const offlineEnvVar = 'XCROSS_OFFLINE';

  /// How long the saved Apple ID session's access check may take before
  /// Apple is treated as unreachable. A captive or dead network can otherwise
  /// hang a run for minutes before the socket gives up.
  static const accessCheckTimeout = Duration(seconds: 20);

  /// Prefer a saved Apple ID session, falling back to App Store Connect
  /// credentials only when no Apple ID session failed — a stored ASC key may
  /// belong to a different team, so a broken Apple session must never silently
  /// switch providers. Throws [XcrossError] listing both failures if neither
  /// works.
  @override
  Future<SigningSession> resolve() async {
    final configPath = AscCredentials.defaultConfigPath(
      hostServices: hostServices,
    );
    final configDirectory = hostServices.host.paths.context.dirname(configPath);

    Object? appleSessionFailure;
    Object? ascFailure;
    Object? unreadableSession;

    GrandSlamSession? session;
    try {
      session = await GrandSlamSessionStore(hostServices: hostServices).load();
    } on LocalCipherError catch (error) {
      // A session sealed on another machine, or one whose key file is gone,
      // carries no team identity at all. Unlike a session that loaded and
      // then failed, it cannot silently point at the wrong team, so falling
      // through to App Store Connect credentials is safe here.
      unreadableSession = error;
    } on Object catch (error) {
      appleSessionFailure = error;
    }

    final offline = hostServices.host.environment.values.containsKey(
      offlineEnvVar,
    );
    if (session != null) {
      final identity = _appleIdentity(session, configDirectory);
      if (offline) throw _offline(identity);
      if (session.isExpired) {
        // Signing itself never needed the session: the certificate and
        // profiles it minted are still on disk and may still be valid.
        const message =
            'Developer Services session has expired. Run xcross auth again.';
        throw SigningServiceUnavailable(
          reason: 'the saved Apple ID session has expired',
          message: message,
          identity: identity,
        );
      }
      try {
        return await _appleIdSession(session, configDirectory);
      } on Object catch (error) {
        if (SigningServiceUnavailable.isConnectivityFailure(error)) {
          throw SigningServiceUnavailable.unreachable(
            error,
            identity: identity,
          );
        }
        appleSessionFailure = error;
      }
    }

    if (appleSessionFailure == null &&
        hostServices.host.fileSystem.file(configPath).existsSync()) {
      try {
        if (offline) {
          final credentials = await AscCredentialsLoader(
            hostServices: hostServices,
          ).load(path: configPath);
          throw _offline(_ascIdentity(credentials, configDirectory));
        }
        return await _ascSession(configPath, configDirectory);
      } on SigningServiceUnavailable {
        rethrow;
      } on Object catch (error) {
        ascFailure = error;
      }
    }

    final unreadable =
        'Apple ID: the saved session cannot be read on this machine, '
        'sign in again to replace it ($unreadableSession)';
    final details = [
      if (appleSessionFailure != null) 'Apple ID: $appleSessionFailure',
      if (unreadableSession != null) unreadable,
      if (ascFailure != null) 'App Store Connect: $ascFailure',
    ];
    throw XcrossError(
      'No usable Apple ID session or App Store Connect credentials found. '
      'Run either:\n'
      '    xcross auth --apple-id <email>\n'
      'or:\n'
      '    xcross auth --issuer-id <id> --key-id <id> '
      '--private-key <path-to-AuthKey_XXXX.p8>'
      '${details.isEmpty ? '' : '\n${details.join('\n')}'}',
    );
  }

  SigningServiceUnavailable _offline(SigningIdentity identity) =>
      SigningServiceUnavailable(
        reason: '$offlineEnvVar is set',
        message: '$offlineEnvVar is set, so xcross will not contact Apple.',
        identity: identity,
      );

  SigningIdentity _appleIdentity(
    GrandSlamSession session,
    String configDirectory,
  ) => SigningIdentity(
    identityId: session.teamId,
    identityDir: SigningSession.identityDirFor(
      configDirectory,
      'developer-services-${session.teamId}',
    ),
  );

  SigningIdentity _ascIdentity(
    AscCredentials credentials,
    String configDirectory,
  ) => SigningIdentity(
    // `identity` is the Issuer ID for team keys (unchanged) and
    // `individual-<keyId>` for individual keys, which have none.
    identityId: credentials.identity,
    identityDir: SigningSession.identityDirFor(
      configDirectory,
      'appstoreconnect-${credentials.identity}',
    ),
  );

  Future<SigningSession> _ascSession(
    String configPath,
    String configDirectory,
  ) async {
    final credentials = await AscCredentialsLoader(
      hostServices: hostServices,
    ).load(path: configPath);
    final identity = _ascIdentity(credentials, configDirectory);
    return SigningSession(
      client: AscClient(credentials, httpClient: httpClients.create()),
      anisette: null,
      identityId: identity.identityId,
      identityDir: identity.identityDir,
    );
  }

  Future<SigningSession> _appleIdSession(
    GrandSlamSession session,
    String configDirectory,
  ) async {
    final anisette = anisetteForSession(
      session,
      anisetteUrlOverride: _anisetteUrlEnvironmentOverride(),
      createOmnisetteProvider: (baseUrl) => OmnisetteAnisetteProvider(
        baseUrl: baseUrl,
        hostServices: hostServices,
        httpClient: httpClients.create(),
      ),
    );
    final client = DeveloperServicesClient.fromSession(
      session,
      anisette.fetchAnisetteHeaders,
      httpClient: httpClients.create(),
    );
    try {
      // Validate saved auth before any provisioning mutation.
      await client.verifyAccess().timeout(accessCheckTimeout);
    } on Object {
      client.close();
      anisette.close();
      rethrow;
    }
    final identity = _appleIdentity(session, configDirectory);
    return SigningSession(
      client: client,
      anisette: anisette,
      identityId: identity.identityId,
      identityDir: identity.identityDir,
    );
  }

  String? _anisetteUrlEnvironmentOverride() {
    final value = hostServices.host.environment.values[kAnisetteUrlEnvVar];
    if (value == null || value.trim().isEmpty) return null;
    return value.trim();
  }

  /// Rebuilds the Omnisette provider the session was signed in with, with
  /// [anisetteUrlOverride] (XCROSS_ANISETTE_URL) able to redirect it to a
  /// new server URL. Sessions saved with local Android ADI anisette are no
  /// longer supported and must sign in again.
  @visibleForTesting
  static AnisetteProvider anisetteForSession(
    GrandSlamSession session, {
    required AnisetteProvider Function(String baseUrl) createOmnisetteProvider,
    String? anisetteUrlOverride,
  }) {
    final providerId = session.anisetteProvider;
    if (providerId == kLegacyAdiProviderId) {
      throw XcrossError(
        'Saved Apple ID session uses local Android ADI anisette, which is '
        'no longer supported. Run xcross auth --apple-id <email> again.',
      );
    }
    if (providerId != null && providerId != kOmnisetteProviderId) {
      throw XcrossError(
        'Saved Apple ID session uses unknown anisette provider "$providerId". '
        'Run xcross auth --apple-id <email> again.',
      );
    }
    final override = anisetteUrlOverride?.trim();
    final url = (override == null || override.isEmpty)
        ? session.anisetteUrl ?? kDefaultOmnisetteUrl
        : override;
    return createOmnisetteProvider(url);
  }
}

/// The App Store Connect account distribution signing uses. [client] is null
/// when [SigningSessionResolver.offlineEnvVar] is set, in which case only
/// the cached distribution identity and profiles may be used.
@internal
@immutable
final class DistributionSession {
  const DistributionSession({required this.identity, required this.client});

  final SigningIdentity identity;
  final DistributionProvisioningClient? client;
}

@internal
abstract interface class DistributionSessionProvider {
  Future<DistributionSession> resolve();
}

/// Resolves the saved App Store Connect API key for distribution signing.
///
/// Unlike [SigningSessionResolver] this never considers an Apple ID session:
/// Apple only lets API keys create Apple Distribution certificates and App
/// Store profiles, so falling back to an Apple ID could never succeed.
@internal
final class DistributionSessionResolver implements DistributionSessionProvider {
  const DistributionSessionResolver({
    required this.hostServices,
    required this.httpClients,
  });
  final AppleHostServices hostServices;
  final SigningHttpClientFactory httpClients;

  /// Shown whenever distribution signing has no API key to work with.
  static const missingKeyMessage =
      'Distribution signing (--export-method app-store or ad-hoc) needs an '
      'App Store Connect API key; an Apple ID session can only sign for '
      'development. Save one with:\n'
      '    xcross auth --issuer-id <id> --key-id <id> '
      '--private-key <path-to-AuthKey_XXXX.p8>';

  @override
  Future<DistributionSession> resolve() async {
    final configPath = AscCredentials.defaultConfigPath(
      hostServices: hostServices,
    );
    if (!hostServices.host.fileSystem.file(configPath).existsSync()) {
      throw XcrossError(missingKeyMessage);
    }
    final configDirectory = hostServices.host.paths.context.dirname(configPath);
    final AscCredentials credentials;
    try {
      credentials = await AscCredentialsLoader(
        hostServices: hostServices,
      ).load(path: configPath);
    } on Object catch (error) {
      throw XcrossError(
        'The saved App Store Connect credentials cannot be read: $error\n'
        '$missingKeyMessage',
      );
    }
    final identity = SigningIdentity(
      identityId: credentials.issuerId,
      identityDir: SigningSession.identityDirFor(
        configDirectory,
        'appstoreconnect-${credentials.issuerId}',
      ),
    );
    final offline = hostServices.host.environment.values.containsKey(
      SigningSessionResolver.offlineEnvVar,
    );
    return DistributionSession(
      identity: identity,
      client: offline
          ? null
          : AscClient(credentials, httpClient: httpClients.create()),
    );
  }
}
