// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// ld64 feature level clang targets when xcross links with `ld64.lld`.
///
/// Clang picks Objective-C call lowering from the linker version it assumes.
/// Without `-mlinker-version` it uses the host `ld` version baked in at build
/// time, so a Homebrew LLVM 23+ bottle built against ld64-1250 or newer emits
/// `_objc_msgSendClass$<selector>$_OBJC_CLASS_$_<class>` class-message stubs.
/// Those are only synthesized by Apple's ld64. `ld64.lld` reports every one of
/// them as an undefined symbol. Pinning a version below 1250 keeps the plain
/// `_objc_msgSend$<selector>` stubs (ld64-811.2+, which lld implements) and
/// turns the class stubs off. The flag is accepted by every clang version, so
/// it is safe with older toolchains that never emit class stubs.
@internal
const lldCompatibleLinkerVersion = '1200';

/// [lldCompatibleLinkerVersion] as a clang driver flag.
@internal
const lldCompatibleLinkerVersionFlag =
    '-mlinker-version=$lldCompatibleLinkerVersion';
