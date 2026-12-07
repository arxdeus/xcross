// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// The part of an HTTP response the release lookup cares about: either a body
/// or the `Location` of a redirect.
@internal
@immutable
final class HttpResult {
  const HttpResult({this.body, this.location});

  final String? body;
  final String? location;
}
