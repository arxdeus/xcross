// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/sdk/swift_toolchain_host.dart';

@internal
final class LinuxSwiftToolchainHost implements SwiftToolchainHostInterface {
  const LinuxSwiftToolchainHost();

  @override
  (int, int)? get minimumSwift => (6, 4);

  @override
  String get installGuidance =>
      'Install Swift from https://www.swift.org/install/linux/ (or run\n'
      '`xcross setup`), then open a new terminal so its bin directory is on '
      'PATH.';

  @override
  String? failureGuidance(int exitCode) => null;
}
