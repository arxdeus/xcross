// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/doctor_host.dart';

@internal
final class MacOSDoctorHost implements DoctorHost {
  const MacOSDoctorHost();

  @override
  String get llvmPathHint =>
      'Run `xcross setup` or put Homebrew LLVM before version-manager '
      'shims on PATH: '
      r'`export PATH="$(brew --prefix llvm)/bin:$PATH"`.';

  @override
  bool get showOptionalCocoaPodsTools => false;
}
