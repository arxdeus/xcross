// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/sdk/swift_toolchain_host.dart';

@internal
final class MacOSSwiftToolchainHost implements SwiftToolchainHostInterface {
  const MacOSSwiftToolchainHost();

  @override
  (int, int)? get minimumSwift => null;

  @override
  String get installGuidance =>
      'Install Swift with Xcode or the toolchain installer from\n'
      'https://www.swift.org/install/macos/';

  @override
  String? failureGuidance(int exitCode) => null;
}
