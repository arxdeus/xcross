// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/doctor_host.dart';

@internal
final class DefaultDoctorHost implements DoctorHost {
  const DefaultDoctorHost();

  @override
  String get llvmPathHint =>
      'Run `xcross setup` or put the LLVM bin directory before '
      'version-manager shims on PATH.';

  @override
  bool get showOptionalCocoaPodsTools => true;
}
