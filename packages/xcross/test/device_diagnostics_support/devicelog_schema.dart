// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../support/json_schema_lite.dart';

/// Loads the device-log NDJSON schema using package URI resolution so tests
/// pass regardless of the working directory.
JsonSchemaLite loadDevicelogSchema() {
  final packageLib = Isolate.resolvePackageUriSync(
    Uri.parse('package:xcross/'),
  )!;
  final packageRoot = Directory.fromUri(packageLib).parent;
  final file = File(
    p.join(
      packageRoot.path,
      'test',
      'device_diagnostics_support',
      'devicelog.schema.json',
    ),
  );
  return JsonSchemaLite(
    jsonDecode(file.readAsStringSync()) as Map<String, Object?>,
  );
}
