// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
part 'version.g.dart';

@internal
abstract final class XcrossVersion {
  static const String current = _xcrossBuildVersion;
  static const bool isReleased = _xcrossBuildReleased;
  static bool get isDev => !isReleased;

  static String describe() =>
      isReleased ? 'xcross $current' : 'xcross $current (unreleased build)';
}
