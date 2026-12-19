// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_build_settings.dart';

/// The `swiftc` arguments Xcode derives from a target's Swift build settings
/// (Swift Build's `Swift.xcspec`), for the settings that change what compiles:
/// concurrency checking and isolation, and C++ interoperability.
///
/// Xcode puts these before `OTHER_SWIFT_FLAGS`, so a project's own flags still
/// come last.
@internal
abstract final class XcodeSwiftSettings {
  /// Swift 6 features `SWIFT_APPROACHABLE_CONCURRENCY` turns on in the Swift 5
  /// language mode, keyed by the setting that overrides each one.
  static const _approachableSwift6Features = {
    'SWIFT_UPCOMING_FEATURE_DISABLE_OUTWARD_ACTOR_ISOLATION':
        'DisableOutwardActorInference',
    'SWIFT_UPCOMING_FEATURE_GLOBAL_ACTOR_ISOLATED_TYPES_USABILITY':
        'GlobalActorIsolatedTypesUsability',
    'SWIFT_UPCOMING_FEATURE_INFER_SENDABLE_FROM_CAPTURES':
        'InferSendableFromCaptures',
  };

  /// Upcoming features `SWIFT_APPROACHABLE_CONCURRENCY` turns on in every
  /// language mode. Their settings also take `MIGRATE`.
  static const _approachableUpcomingFeatures = {
    'SWIFT_UPCOMING_FEATURE_INFER_ISOLATED_CONFORMANCES':
        'InferIsolatedConformances',
    'SWIFT_UPCOMING_FEATURE_NONISOLATED_NONSENDING_BY_DEFAULT':
        'NonisolatedNonsendingByDefault',
  };

  /// C++ standards Xcode passes to the Clang importer; C++14 is its default.
  static const _importerCxxStandards = {
    'c++17',
    'gnu++17',
    'c++20',
    'gnu++20',
    'c++23',
    'gnu++23',
  };

  static List<String> flags(ResolvedTargetSettings settings) {
    final swiftVersion = SwiftBuildHelpers.normalizeSwiftVersion(
      settings.string('SWIFT_VERSION'),
    );
    // The Swift 6 language mode always checks concurrency completely and has
    // the Swift 6 features on; their settings only apply to 4, 4.2 and 5.
    final major = int.tryParse(swiftVersion?.split('.').first ?? '');
    final swift6OrLater = major != null && major >= 6;
    final approachable = settings.flag('SWIFT_APPROACHABLE_CONCURRENCY');
    final args = <String>[];

    if (!swift6OrLater) {
      switch (settings.string('SWIFT_STRICT_CONCURRENCY')) {
        case 'targeted':
          args.add('-strict-concurrency=targeted');
        case 'complete':
          args.addAll(['-enable-upcoming-feature', 'StrictConcurrency']);
      }
      for (final MapEntry(key: setting, value: feature)
          in _approachableSwift6Features.entries) {
        if (settings.flag(setting, defaultValue: approachable)) {
          args.addAll(['-enable-upcoming-feature', feature]);
        }
      }
    }
    for (final MapEntry(key: setting, value: feature)
        in _approachableUpcomingFeatures.entries) {
      if (settings.string(setting)?.toUpperCase() == 'MIGRATE') {
        args.addAll(['-enable-upcoming-feature', '$feature:migrate']);
      } else if (settings.flag(setting, defaultValue: approachable)) {
        args.addAll(['-enable-upcoming-feature', feature]);
      }
    }

    if (settings.string('SWIFT_DEFAULT_ACTOR_ISOLATION') == 'MainActor') {
      args.add('-default-isolation=MainActor');
    }

    if (settings.string('SWIFT_OBJC_INTEROP_MODE') == 'objcxx') {
      args.add('-cxx-interoperability-mode=default');
      final standard = settings.string('CLANG_CXX_LANGUAGE_STANDARD');
      if (standard != null && _importerCxxStandards.contains(standard)) {
        args.addAll(['-Xcc', '-std=$standard']);
      }
    }
    return args;
  }
}
