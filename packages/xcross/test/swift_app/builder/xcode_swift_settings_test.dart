// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_build_settings.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_swift_settings.dart';

List<String> flagsFor(Map<String, String> values) => XcodeSwiftSettings.flags(
  ResolvedTargetSettings(
    configurationName: 'Debug',
    values: values,
    listValues: const {},
  ),
);

void main() {
  group('XcodeSwiftSettings', () {
    test('passes nothing for a target with no Swift settings', () {
      expect(flagsFor({'SWIFT_VERSION': '5.0'}), isEmpty);
      expect(flagsFor({}), isEmpty);
    });

    test('SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor', () {
      expect(
        flagsFor({
          'SWIFT_VERSION': '6.0',
          'SWIFT_DEFAULT_ACTOR_ISOLATION': 'MainActor',
        }),
        ['-default-isolation=MainActor'],
      );
      expect(
        flagsFor({'SWIFT_DEFAULT_ACTOR_ISOLATION': 'nonisolated'}),
        isEmpty,
      );
    });

    test('SWIFT_STRICT_CONCURRENCY applies only before Swift 6', () {
      expect(
        flagsFor({
          'SWIFT_VERSION': '5.0',
          'SWIFT_STRICT_CONCURRENCY': 'complete',
        }),
        ['-enable-upcoming-feature', 'StrictConcurrency'],
      );
      expect(
        flagsFor({
          'SWIFT_VERSION': '5.0',
          'SWIFT_STRICT_CONCURRENCY': 'targeted',
        }),
        ['-strict-concurrency=targeted'],
      );
      expect(
        flagsFor({
          'SWIFT_VERSION': '5.0',
          'SWIFT_STRICT_CONCURRENCY': 'minimal',
        }),
        isEmpty,
      );
      expect(
        flagsFor({
          'SWIFT_VERSION': '6.0',
          'SWIFT_STRICT_CONCURRENCY': 'complete',
        }),
        isEmpty,
      );
    });

    test('SWIFT_APPROACHABLE_CONCURRENCY in the Swift 5 and 6 modes', () {
      expect(
        flagsFor({
          'SWIFT_VERSION': '5.0',
          'SWIFT_APPROACHABLE_CONCURRENCY': 'YES',
        }),
        [
          '-enable-upcoming-feature',
          'DisableOutwardActorInference',
          '-enable-upcoming-feature',
          'GlobalActorIsolatedTypesUsability',
          '-enable-upcoming-feature',
          'InferSendableFromCaptures',
          '-enable-upcoming-feature',
          'InferIsolatedConformances',
          '-enable-upcoming-feature',
          'NonisolatedNonsendingByDefault',
        ],
      );
      expect(
        flagsFor({
          'SWIFT_VERSION': '6.0',
          'SWIFT_APPROACHABLE_CONCURRENCY': 'YES',
        }),
        [
          '-enable-upcoming-feature',
          'InferIsolatedConformances',
          '-enable-upcoming-feature',
          'NonisolatedNonsendingByDefault',
        ],
      );
    });

    test('a feature setting overrides SWIFT_APPROACHABLE_CONCURRENCY', () {
      expect(
        flagsFor({
          'SWIFT_VERSION': '6.0',
          'SWIFT_APPROACHABLE_CONCURRENCY': 'YES',
          'SWIFT_UPCOMING_FEATURE_INFER_ISOLATED_CONFORMANCES': 'NO',
          'SWIFT_UPCOMING_FEATURE_NONISOLATED_NONSENDING_BY_DEFAULT': 'MIGRATE',
        }),
        ['-enable-upcoming-feature', 'NonisolatedNonsendingByDefault:migrate'],
      );
      expect(
        flagsFor({
          'SWIFT_VERSION': '6.0',
          'SWIFT_UPCOMING_FEATURE_INFER_ISOLATED_CONFORMANCES': 'YES',
        }),
        ['-enable-upcoming-feature', 'InferIsolatedConformances'],
      );
    });

    test('SWIFT_OBJC_INTEROP_MODE = objcxx enables C++ interoperability', () {
      expect(
        flagsFor({
          'SWIFT_OBJC_INTEROP_MODE': 'objcxx',
          'CLANG_CXX_LANGUAGE_STANDARD': 'gnu++20',
        }),
        ['-cxx-interoperability-mode=default', '-Xcc', '-std=gnu++20'],
      );
      // C++14 is the importer's default, so Xcode passes no standard for it.
      expect(
        flagsFor({
          'SWIFT_OBJC_INTEROP_MODE': 'objcxx',
          'CLANG_CXX_LANGUAGE_STANDARD': 'gnu++14',
        }),
        ['-cxx-interoperability-mode=default'],
      );
      expect(
        flagsFor({
          'SWIFT_OBJC_INTEROP_MODE': 'objc',
          'CLANG_CXX_LANGUAGE_STANDARD': 'gnu++20',
        }),
        isEmpty,
      );
    });
  });
}
