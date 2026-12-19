// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/build_error.dart';

/// A user-facing error from resolving or building Swift packages.
@internal
final class SwiftPmError extends XcrossBuildError {
  SwiftPmError(super.message, {super.isSecurityFailure});
}

/// The static product is missing its required link information.
@internal
final class MissingSwiftBuildLinkPlan extends SwiftPmError {
  MissingSwiftBuildLinkPlan(this.product, String directory)
    : super('Missing Swift Build link plan for $product in $directory');

  final String product;
}
