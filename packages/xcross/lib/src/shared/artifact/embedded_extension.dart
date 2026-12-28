// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';

/// An app extension already embedded in a built `.app`, as seen at
/// sign-and-install time.
///
/// The build-time [IosAppExtension] describes a *target*; this describes the
/// `PlugIns/<Name>.appex` that came out of it, after its identifier has been
/// qualified for the signing team.
@internal
@immutable
final class EmbeddedExtension {
  const EmbeddedExtension({
    required this.bundleId,
    required this.appGroups,
    this.path,
  });

  /// The `.appex` directory, when known.
  final String? path;

  /// The extension's (already qualified) `CFBundleIdentifier`.
  final String bundleId;

  /// App Groups this extension needs to share a container with its host.
  final List<String> appGroups;
}

/// Reads entitlement facts back off a built `.appex`.
@internal
final class AppExtensionEntitlements {
  const AppExtensionEntitlements({
    required this.fileSystem,
    required this.paths,
  });
  final HostFileSystemInterface fileSystem;
  final HostPathsInterface paths;

  /// `com.apple.security.application-groups` declared by the `.appex` at
  /// [appexPath].
  ///
  /// The build embeds them in the executable's ad-hoc signature, so this stage
  /// recovers them without re-reading the Xcode project, which may not even be
  /// present when a prebuilt `.app` is signed. Bundles from older releases
  /// carry them under [appGroupsInfoKey] instead.
  List<String> appGroupsOf(String appexPath) {
    final plist = fileSystem.file(paths.context.join(appexPath, 'Info.plist'));
    if (!plist.existsSync()) return const [];

    final array = RegExp(
      '<key>\\s*$appGroupsInfoKey\\s*</key>\\s*<array>(.*?)</array>',
      dotAll: true,
    ).firstMatch(BundlePlist.decode(plist.readAsBytesSync()).xml);
    if (array == null) {
      final declared = AppEntitlements(
        fileSystem: fileSystem,
        paths: paths,
      ).of(appexPath)['com.apple.security.application-groups'];
      return [
        if (declared is List)
          for (final group in declared)
            if (group is String && _usable(group)) group.trim(),
      ];
    }

    return [
      for (final match in RegExp(
        '<string>([^<]*)</string>',
      ).allMatches(array.group(1)!))
        if (_usable(match.group(1))) match.group(1)!.trim(),
    ];
  }

  static bool _usable(String? group) {
    final value = group?.trim();
    return value != null && value.isNotEmpty && !value.contains(r'$');
  }

  /// Private `Info.plist` key older releases recorded the App Groups under.
  /// Only read and stripped, never written.
  static const appGroupsInfoKey = 'XCrossAppGroups';
}
