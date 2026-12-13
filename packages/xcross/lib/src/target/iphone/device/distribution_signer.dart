// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/appstoreconnect.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/distribution_method.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/bundle_signer.dart';
import 'package:apple_developer_kit/shared/signing/signing_asset.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';
import 'package:xcross/src/shared/auth/signing_session.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/iphone/device/signed_bundle_preparer.dart';
import 'package:xcross/src/target/iphone/device/signing_session_resolver.dart';

/// Human name of a [DistributionMethod] for log lines.
@internal
String distributionMethodLabel(DistributionMethod method) => switch (method) {
  DistributionMethod.appStore => 'App Store',
  DistributionMethod.adHoc => 'Ad Hoc',
};

/// Cache directories are not proof that a profile belongs to this export.
/// Validate the signed profile itself, including when provisioning is offline.
@internal
@visibleForTesting
void validateDistributionProfile({
  required Map<String, Object?> profile,
  required String bundleId,
  required DistributionMethod method,
}) {
  final entitlements = profile['Entitlements'];
  final prefixes = profile['ApplicationIdentifierPrefix'];
  final appId = entitlements is Map
      ? entitlements['application-identifier']
      : null;
  if (prefixes is! List ||
      !prefixes.any(
        (prefix) =>
            prefix is String &&
            prefix.isNotEmpty &&
            appId == '$prefix.$bundleId',
      )) {
    throw AppleError(
      'Distribution profile must authorize the exact bundle id "$bundleId"; '
      'it authorizes "$appId".',
    );
  }
  final devices = profile['ProvisionedDevices'];
  final validDevices = switch (method) {
    DistributionMethod.appStore => !profile.containsKey('ProvisionedDevices'),
    DistributionMethod.adHoc =>
      devices is List &&
          devices.isNotEmpty &&
          devices.every((device) => device is String && device.isNotEmpty),
  };
  if (!validDevices ||
      profile['ProvisionsAllDevices'] == true ||
      entitlements is! Map ||
      entitlements['get-task-allow'] != false) {
    throw AppleError(
      'Cached profile is not an ${distributionMethodLabel(method)} '
      'distribution profile. Refresh the profile for this export method.',
    );
  }
}

/// Signs a built `.app` with an Apple Distribution certificate and an App
/// Store or Ad Hoc profile (`build --export-method app-store|ad-hoc`).
///
/// Kept apart from the development pipeline in `NativeBackend` because the
/// rules differ on every point that matters: no device, the project's real
/// bundle id (App Store Connect matches the app record by it, so the
/// `XCR-<team>` qualification would upload to nowhere), an App Store Connect
/// API key only, and a certificate that is never revoked.
@internal
final class DistributionSigner {
  DistributionSigner({
    required this.host,
    required this.hostServices,
    required this.log,
    required DistributionSessionProvider sessions,
  }) : _sessions = sessions;

  final PlatformHostInterface host;
  final AppleHostServices hostServices;
  final Log log;
  final DistributionSessionProvider _sessions;

  late final AppCapabilities _capabilities = AppCapabilities(
    fileSystem: host.fileSystem,
    paths: host.paths,
  );
  late final AppEntitlements _entitlements = AppEntitlements(
    fileSystem: host.fileSystem,
    paths: host.paths,
  );
  late final SignedBundlePreparer _preparer = SignedBundlePreparer(
    fileSystem: host.fileSystem,
    paths: host.paths,
  );
  final Set<String> _warned = {};

  void _warnOnce(String message) {
    if (_warned.add(message)) log.logWarn(message);
  }

  /// Signs [appPath] in place for [method] and returns the bundle id it
  /// carries, which is always [bundleId] unchanged.
  Future<String> sign(
    String appPath, {
    required String bundleId,
    required DistributionMethod method,
  }) async {
    if (!(appPath.endsWith('.app') &&
        host.fileSystem.directory(appPath).existsSync())) {
      throw XcrossError(
        'The in-process signer currently supports xcross-generated .app '
        'directories only; "$appPath" is not an existing .app directory.',
      );
    }
    _preparer.validateContainment(appPath);
    await _checkExtensionIdentifiers(appPath, bundleId);

    final session = await _sessions.resolve();
    final client = session.client;
    try {
      final identity = session.identity;
      // Sets the real id even if an earlier development run of the same
      // build directory left an `XCR-` qualified one behind.
      await _preparer.rewriteBundleIdentifier(appPath, bundleId);
      final extensions = await _preparer.rewriteExtensionIdentifiers(
        appPath,
        hostBundleId: bundleId,
        signedHostBundleId: bundleId,
      );
      final appGroups = _appGroups(appPath, extensions);
      final label = distributionMethodLabel(method);
      log.logInfo('Profile', '$label ${log.dim('($bundleId)')}');
      final asset = await _asset(
        identity: identity,
        client: client,
        method: method,
        bundleId: bundleId,
        bundlePath: appPath,
      );
      final extensionAssets = <String, SigningAsset>{};
      for (final extension in extensions) {
        log.logInfo(
          'Extension',
          '$label ${log.dim('(${extension.bundleId})')}',
        );
        try {
          extensionAssets[extension.bundleId] = await _asset(
            identity: identity,
            client: client,
            method: method,
            bundleId: extension.bundleId,
            bundlePath: extension.path,
          );
        } on XcrossError {
          rethrow;
        } on Object catch (error) {
          throw XcrossError(
            'Could not provision the app extension "${extension.bundleId}" '
            'for $label distribution: $error',
          );
        }
      }
      final granted = asset.grantedAppGroups;
      if (granted.isNotEmpty) {
        await _preparer.rewriteAppGroupId(appPath, granted.first);
        for (final entry in extensionAssets.entries) {
          if (entry.value.grantedAppGroups.contains(granted.first)) continue;
          _warnOnce(
            '"${entry.key}" is not provisioned for ${granted.first}, so it '
            'cannot share data with the app. Add the group to that App ID '
            'at developer.apple.com, then run again.',
          );
        }
      } else if (appGroups.isNotEmpty) {
        _warnOnce(
          'No App Group is provisioned, so the app and its extensions cannot '
          'share data. Add a group to these App IDs at developer.apple.com '
          'and set XCROSS_APP_GROUP=<group.your.id>.',
        );
      }
      await _preparer.stripPrivateKeys(appPath);
      for (final extension in extensions) {
        if (extension.path case final String path) {
          await _preparer.stripPrivateKeys(path);
        }
      }
      await log.logStep(
        'Signing app',
        () => BundleSigner(
          asset,
          hostServices: hostServices,
          extensionAssets: extensionAssets,
        ).signApp(appPath),
      );
      await _verifySignedBundleId(appPath, bundleId);
      return bundleId;
    } finally {
      client?.close();
    }
  }

  /// Extensions must already sit under the app id: App Store Connect
  /// rejects an upload whose extension ids are not `<app id>.<suffix>`, and
  /// silently renaming them here would ship ids the project never declared.
  Future<void> _checkExtensionIdentifiers(
    String appPath,
    String bundleId,
  ) async {
    final plugIns = host.fileSystem.directory(
      host.paths.context.join(appPath, 'PlugIns'),
    );
    if (!plugIns.existsSync()) return;
    for (final entity in plugIns.listSync()) {
      if (!entity.path.endsWith('.appex')) continue;
      final plist = host.fileSystem.file(
        host.paths.context.join(entity.path, 'Info.plist'),
      );
      final id = plist.existsSync()
          ? PlistMutations.readBundleIdentifier(
              BundlePlist.decode(await plist.readAsBytes()).xml,
            )
          : null;
      if (id != null &&
          id.startsWith('$bundleId.') &&
          id.length > bundleId.length + 1) {
        continue;
      }
      throw XcrossError(
        'The app extension ${host.paths.context.basename(entity.path)} has '
        'bundle id "$id", which is not nested under the app id "$bundleId". '
        'Distribution signing needs every extension id to be '
        '"$bundleId.<suffix>"; fix the extension target\'s bundle id.',
      );
    }
  }

  List<String> _appGroups(String appPath, List<EmbeddedExtension> extensions) {
    final override = host.environment.values['XCROSS_APP_GROUP']?.trim();
    if (override != null && override.isNotEmpty) return [override];
    // Real group ids: a distribution build ships under the team's own App
    // IDs, so the per-account qualification development uses does not apply.
    return {
      ...AppExtensionEntitlements(
        fileSystem: host.fileSystem,
        paths: host.paths,
      ).appGroupsOf(appPath),
      for (final extension in extensions) ...extension.appGroups,
    }.toList()..sort();
  }

  Future<SigningAsset> _asset({
    required SigningIdentity identity,
    required DistributionProvisioningClient? client,
    required DistributionMethod method,
    required String bundleId,
    required String? bundlePath,
  }) async {
    final paths = host.paths.context;
    final outputDir = paths.join(
      identity.distributionProfilesDir(method),
      bundleId,
    );
    final identityDir = identity.distributionIdentityDir;
    final String certificatePath;
    final String keyPath;
    final String profilePath;
    if (client == null) {
      certificatePath = paths.join(identityDir, 'cert.pem');
      keyPath = paths.join(identityDir, 'key.pem');
      profilePath = paths.join(outputDir, 'profile.mobileprovision');
      final missing = [
        certificatePath,
        keyPath,
        profilePath,
      ].where((path) => !host.fileSystem.file(path).existsSync());
      if (missing.isNotEmpty) {
        throw XcrossError(
          '${SigningSessionResolver.offlineEnvVar} is set, so xcross will not '
          'contact Apple, and no cached ${distributionMethodLabel(method)} '
          'signing material exists for "$bundleId" (missing '
          '${missing.first}). Run once without '
          '${SigningSessionResolver.offlineEnvVar}.',
        );
      }
    } else {
      final provisioned =
          await AscProvisioning(
            hostServices: hostServices,
            client: client,
          ).provisionDistributionIdentity(
            bundleId: bundleId,
            method: method,
            outputDir: outputDir,
            identityDir: identityDir,
            capabilities: {
              if (bundlePath case final String path) ..._capabilities.of(path),
            },
            onProgress: _warnOnce,
          );
      certificatePath = provisioned.certificatePemPath;
      keyPath = provisioned.privateKeyPemPath;
      profilePath = provisioned.profilePath;
    }
    try {
      final asset = await SigningAssetLoader(hostServices: hostServices).load(
        privateKeyPemPath: keyPath,
        certificatePemPath: certificatePath,
        provisioningProfilePath: profilePath,
        declaredEntitlements: switch (bundlePath) {
          final String path => _entitlements.of(path),
          null => const {},
        },
        entitlementsPolicy: EntitlementsPolicy.distribution,
      );
      validateDistributionProfile(
        profile: asset.profile,
        bundleId: bundleId,
        method: method,
      );
      return asset;
    } on AppleError catch (error) {
      throw XcrossError(
        'The ${distributionMethodLabel(method)} signing material for '
        '"$bundleId" cannot be used: $error',
      );
    }
  }

  Future<void> _verifySignedBundleId(String appPath, String bundleId) async {
    final plist = host.fileSystem.file(
      host.paths.context.join(appPath, 'Info.plist'),
    );
    final signed = plist.existsSync()
        ? PlistMutations.readBundleIdentifier(
            BundlePlist.decode(await plist.readAsBytes()).xml,
          )
        : null;
    if (signed != bundleId) {
      throw XcrossError(
        'Signed app carries bundle id "$signed", expected "$bundleId".',
      );
    }
  }
}
