// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_swiftpm_host_policy.dart';

@internal
final class MacOSSwiftPmHostPolicy extends PosixSwiftPmHostPolicy {
  const MacOSSwiftPmHostPolicy();
  @override
  bool get usesSwiftBuild => true;
  @override
  String get xcodeSdkTool => '/usr/bin/xcrun';
  @override
  List<String> get linkerArguments => const [];
}
