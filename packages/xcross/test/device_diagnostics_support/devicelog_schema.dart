// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import '../support/json_schema_lite.dart';

/// Loads the device-log NDJSON schema using package URI resolution so tests
/// pass regardless of the working directory.
JsonSchemaLite loadDevicelogSchema() => JsonSchemaLite.fromPackagePath(
  'test/device_diagnostics_support/devicelog.schema.json',
);
