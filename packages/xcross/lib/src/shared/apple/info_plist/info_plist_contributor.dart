// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';

/// Front-end hooks of [InfoPlistContext]-driven Info.plist builds. Every
/// hook defaults to a no-op.
@internal
abstract class InfoPlistContributor {
  const InfoPlistContributor();

  /// Keys under the source plist: the source wins.
  InfoPlistDict defaults(InfoPlistContext context) => const {};

  /// Runs on the source before `$(VAR)` expansion, so values dropped here
  /// never warn about unknown variables.
  InfoPlistDict sanitizeSource(
    InfoPlistDict source,
    InfoPlistContext context,
  ) => source;

  /// Keys laid over the expanded plist.
  InfoPlistDict extras(InfoPlistContext context) => const {};

  /// Merges into the plist after [extras] when an overlay is not enough
  /// (appending to an array, adding only missing keys). Mutates [plist].
  void merge(InfoPlistDict plist, InfoPlistContext context) {}
}
