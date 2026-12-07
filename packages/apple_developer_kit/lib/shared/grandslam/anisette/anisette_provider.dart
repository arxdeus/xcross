// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/shared/grandslam/anisette/grandslam_endpoints.dart';

/// Common consumer-facing Anisette source. GrandSlam and Developer Services
/// only need fresh headers plus the endpoint URL bag; the native mechanism
/// producing OTP values is platform-specific.
abstract interface class AnisetteProvider {
  Future<Map<String, String>> fetchAnisetteHeaders();

  Future<GrandSlamEndpoints> resolveGrandSlamEndpoints();

  void close();
}
