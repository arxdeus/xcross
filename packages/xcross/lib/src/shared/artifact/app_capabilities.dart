// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/shared/appstoreconnect/asc_capabilities.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/plist_mutations.dart';

/// Capability types a Compose build recorded in the app's `Info.plist`.
///
/// The assembler writes the App Store Connect capabilities the project's
/// entitlements need under [infoPlistKey], mirroring how the Flutter packer
/// records App Groups. The signing stage then recovers them without re-reading
/// the Xcode project, which may not even be present when a prebuilt `.app` is
/// signed.
///
/// A profile only grants what the App ID has switched on, so these have to be
/// enabled before it is issued: an entitlement that no profile backs is inert,
/// and the ceremony that needs it fails at runtime with nothing in the build log
/// to explain it.
@internal
final class AppCapabilities {
  const AppCapabilities({required this.fileSystem, required this.paths});
  final HostFileSystemInterface fileSystem;
  final HostPathsInterface paths;

  /// Private `Info.plist` key the Compose assembler writes the capability types
  /// to. Not a real iOS key; it exists only between assembly and signing.
  static const infoPlistKey = 'XCrossCapabilities';

  /// The capability types recorded for the `.app` at [appPath].
  ///
  /// Without [infoPlistKey] they are derived from the entitlements embedded in
  /// the main executable's signature (see [AppEntitlements.of]), which is how
  /// a Flutter build hands them over.
  List<String> of(String appPath) {
    final plist = fileSystem.file(paths.context.join(appPath, 'Info.plist'));
    if (!plist.existsSync()) return const [];

    final array = RegExp(
      '<key>\\s*$infoPlistKey\\s*</key>\\s*<array>(.*?)</array>',
      dotAll: true,
    ).firstMatch(BundlePlist.decode(plist.readAsBytesSync()).xml);
    if (array == null) {
      return AscCapabilities.forEntitlements(
        AppEntitlements(fileSystem: fileSystem, paths: paths).of(appPath),
      );
    }

    return [
      for (final match in RegExp(
        '<string>([^<]*)</string>',
      ).allMatches(array.group(1)!))
        if (match.group(1)!.trim() case final String type when type.isNotEmpty)
          type,
    ];
  }
}
