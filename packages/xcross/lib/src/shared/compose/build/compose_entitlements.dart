// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/compose/project/ios_app_config.dart';

/// The iOS app target's `.entitlements` file, as the Compose build sees it.
///
/// The entitlements are what tell provisioning which App ID capabilities the app
/// needs. Without them a project that signs in with Apple, uses passkeys, or
/// authenticates through an `ASWebAuthenticationSession` gets a profile that
/// grants none of it, and the failure shows up at runtime rather than at build
/// time.
///
/// Resolution is shared with Flutter ([EntitlementsResolver]): the app
/// target's `CODE_SIGN_ENTITLEMENTS` when the iOS app has an Xcode project,
/// otherwise a search next to the `@main` file and in the `iosApp` layouts.
@internal
final class ComposeEntitlements {
  const ComposeEntitlements(this.files, {this.warn});
  final HostFileSystemInterface files;
  final void Function(String message)? warn;

  /// The parsed entitlements of the app target, or null when it has none.
  ///
  /// A file that cannot be read or parsed is reported and treated as "no
  /// entitlements" rather than as a build failure. These values only ever
  /// *add* capabilities to the profile, so failing the build over a malformed
  /// one would turn a project that builds today into one that does not.
  ///
  /// [project] is the iOS app's Xcode project, when it has one; [expand]
  /// expands `$(VAR)` in its `CODE_SIGN_ENTITLEMENTS`.
  Map<String, Object?>? read(
    String root,
    String appName, {
    String? appDir,
    String? iosAppDir,
    PbxProject? project,
    String configuration = 'Debug',
    SettingExpander? expand,
  }) => _resolver
      .resolve(
        project: project,
        target: project?.applicationTarget,
        configuration: configuration,
        expand: expand,
        root: root,
        appName: appName,
        searchFirst: _searchFirst(root, appDir, iosAppDir),
      )
      ?.entitlements;

  /// The path of the app target's entitlements file found by searching, or
  /// null. [appDir] is the directory of the app target's `@main` Swift file;
  /// [iosAppDir] the iOS app directory the project resolved (detected here
  /// when omitted).
  String? find(
    String root,
    String appName, {
    String? appDir,
    String? iosAppDir,
  }) => _resolver.search(
    root,
    appName,
    searchFirst: _searchFirst(root, appDir, iosAppDir),
  );

  EntitlementsResolver get _resolver => EntitlementsResolver(files, warn: warn);

  List<String> _searchFirst(String root, String? appDir, String? iosAppDir) {
    final iosApp = iosAppDir ?? IosAppConfigLoader(files).directory(root);
    return [
      ?appDir,
      if (iosApp != null) ...[p.join(iosApp, 'iosApp'), iosApp],
    ];
  }
}
