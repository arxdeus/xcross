// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// How a distribution-signed build is meant to reach devices.
///
/// The [cliName]s match Flutter's `--export-method`, so a user moving from
/// `flutter build ipa` types the same word.
enum DistributionMethod {
  /// TestFlight and the App Store. The profile names no devices.
  appStore(
    profileType: 'IOS_APP_STORE',
    cliName: 'app-store',
    profileNamePrefix: 'xcross App Store ',
  ),

  /// Direct install on the team's registered devices.
  adHoc(
    profileType: 'IOS_APP_ADHOC',
    cliName: 'ad-hoc',
    profileNamePrefix: 'xcross Ad Hoc ',
  );

  const DistributionMethod({
    required this.profileType,
    required this.cliName,
    required this.profileNamePrefix,
  });

  /// App Store Connect `profileType` attribute.
  final String profileType;

  /// The command-line spelling.
  final String cliName;

  /// Prefix of every profile xcross mints for this method. Only profiles
  /// carrying it are ever deleted, so a release pipeline's own profiles for
  /// the same App ID are never touched.
  final String profileNamePrefix;

  /// Whether the profile lists devices.
  bool get usesDevices => this == adHoc;

  /// The method whose [cliName] is [name], or null.
  static DistributionMethod? fromCliName(String name) {
    for (final method in values) {
      if (method.cliName == name) return method;
    }
    return null;
  }
}
