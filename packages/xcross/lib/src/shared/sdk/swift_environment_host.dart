// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';

@internal
abstract interface class SwiftEnvironmentHostInterface {
  Future<Map<String, String>> swiftEnvironment();
  Future<List<DoctorCheck>> doctorChecks();
}
