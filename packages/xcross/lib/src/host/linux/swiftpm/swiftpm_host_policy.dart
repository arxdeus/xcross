// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_swiftpm_host_policy.dart';
import 'package:xcross/src/shared/swiftpm/ios_linker_compatibility.dart';

@internal
final class LinuxSwiftPmHostPolicy extends PosixSwiftPmHostPolicy {
  const LinuxSwiftPmHostPolicy();
  @override
  bool get usesSwiftBuild => true;
  @override
  List<String> get fingerprintArguments =>
      objectiveCSmallStubSwiftDriverArguments;
}
