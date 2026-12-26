// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_framework_slice.dart';

import '../../support/mach_o_fixture.dart';

void main() {
  test('reads a thin device image', () {
    final binary = machO(platform: 2);
    final slice = PodFrameworkSlice.read(binary);
    expect(slice.bytes, binary);
    expect(slice.variant, PodFrameworkVariant.device);
    expect(slice.libraryIdentifier, 'ios-arm64');
    final plist = slice.xcframeworkInfoPlist('Test');
    expect(plist, contains('<string>Test.framework/Test</string>'));
    expect(plist, isNot(contains('SupportedPlatformVariant')));
  });

  test('marks an arm64 simulator image', () {
    final slice = PodFrameworkSlice.read(machO(platform: 7));
    expect(slice.variant, PodFrameworkVariant.simulator);
    expect(slice.libraryIdentifier, 'ios-arm64-simulator');
    expect(
      slice.xcframeworkInfoPlist('Test'),
      contains('<string>simulator</string>'),
    );
  });

  test('treats an image without a build version as a device image', () {
    expect(PodFrameworkSlice.read(machO()).variant, PodFrameworkVariant.device);
  });

  test('extracts only the arm64 slice of a universal binary', () {
    final arm64 = machO(platform: 2);
    final slice = PodFrameworkSlice.read(
      universal([
        (x86CpuType, machO(cpuType: x86CpuType)),
        (armCpuType, arm64),
      ]),
    );
    expect(slice.bytes, arm64);
  });

  test('reads static archives with short and BSD long member names', () {
    for (final longNames in [false, true]) {
      final binary = archive([
        Uint8List.fromList([1, 2, 3]),
        machO(platform: 7),
      ], longNames: longNames);
      final slice = PodFrameworkSlice.read(binary);
      expect(slice.bytes, binary);
      expect(slice.variant, PodFrameworkVariant.simulator);
    }
  });

  test('rejects binaries without arm64 iOS code', () {
    final truncated = archive([machO(platform: 2)]);
    for (final (binary, message) in [
      (Uint8List(0), 'no arm64 slice'),
      (machO(cpuType: x86CpuType), 'no arm64 slice'),
      (universal([(x86CpuType, machO(cpuType: x86CpuType))]), 'no arm64 slice'),
      (machO(platform: 1), 'platform 1, not iOS'),
      (
        Uint8List.sublistView(truncated, 0, truncated.length - 8),
        'invalid static archive',
      ),
    ]) {
      expect(
        () => PodFrameworkSlice.read(binary),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains(message),
          ),
        ),
      );
    }
  });
}
