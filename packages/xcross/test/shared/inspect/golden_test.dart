// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';
import 'package:xcross/src/shared/inspect/report_json.dart';

import '../../support/fixture_builder.dart';
import '../../support/inspect_helpers.dart';

/// Golden reports. The reports are deterministic except for the source IPA
/// hash: the ZIP encoder emits different fixture bytes on different hosts.
/// Every other output byte must match byte for byte (LF line endings).
/// Regenerate with `UPDATE_GOLDENS=1 dart pub global run hottest <this file>`.
void main() {
  final update = Platform.environment['UPDATE_GOLDENS'] == '1';
  final packageLib = Isolate.resolvePackageUriSync(
    Uri.parse('package:xcross/'),
  )!;
  final packageRoot = Directory.fromUri(packageLib).parent;

  for (final MapEntry(key: name, value: write) in goldenFixtures.entries) {
    test('report matches committed golden ($name)', () {
      final temp = Directory.systemTemp.createTempSync('golden_');
      try {
        final json = encodeReportJson(inspectPath(write(temp)).toJson());
        final golden = File.fromUri(
          packageRoot.uri.resolve('test/goldens/$name.json'),
        );
        if (update) {
          golden
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(json.codeUnits);
        }
        expect(
          golden.existsSync(),
          isTrue,
          reason: 'missing golden; run with UPDATE_GOLDENS=1',
        );
        final goldenBytes = golden.readAsBytesSync();
        expect(
          goldenBytes,
          isNot(contains(0x0d)),
          reason: 'golden file must use LF line endings',
        );
        var expected = utf8.decode(goldenBytes);
        final actual = jsonDecode(json) as Map<String, Object?>;
        final actualInput = actual['input']! as Map<String, Object?>;
        final actualHash = actualInput['sha256'];
        if (actualHash case final String hash) {
          expect(hash, matches(RegExp(r'^[0-9a-f]{64}$')));
          expected = expected.replaceFirst(
            RegExp('"sha256": "[0-9a-f]{64}"'),
            '"sha256": "$hash"',
          );
        } else {
          expect(actualHash, isNull);
        }
        expect(json, expected);
      } finally {
        temp.deleteSync(recursive: true);
      }
    });
  }
}
