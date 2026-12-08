import 'dart:convert';
import 'dart:io';

import 'package:xcross/src/shared/inspect/report_json.dart';
import 'package:test/test.dart';

import '../../support/fixture_builder.dart';
import '../../support/inspect_helpers.dart';

/// Golden reports (AC-001-5, SC-003). The reports are deterministic except
/// for the source IPA hash: the ZIP encoder emits different fixture bytes on
/// different hosts. Every other output field must match byte for byte.
/// Regenerate with `UPDATE_GOLDENS=1 dart test <this file>`.
void main() {
  final update = Platform.environment['UPDATE_GOLDENS'] == '1';

  for (final MapEntry(key: name, value: write) in goldenFixtures.entries) {
    test('AC-001-5 report matches committed golden ($name)', () {
      final temp = Directory.systemTemp.createTempSync('golden_');
      try {
        final json = encodeReportJson(inspectPath(write(temp)).toJson());
        final golden = File('test/goldens/$name.json');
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
        final actual = jsonDecode(json) as Map<String, Object?>;
        final expected =
            jsonDecode(golden.readAsStringSync()) as Map<String, Object?>;
        final actualInput = actual['input']! as Map<String, Object?>;
        final expectedInput = expected['input']! as Map<String, Object?>;
        final actualHash = actualInput['sha256'];
        if (actualHash case final String hash) {
          expect(hash, matches(RegExp(r'^[0-9a-f]{64}$')));
        } else {
          expect(actualHash, isNull);
        }
        expectedInput['sha256'] = actualHash;
        expect(encodeReportJson(expected), json);
      } finally {
        temp.deleteSync(recursive: true);
      }
    });
  }
}
