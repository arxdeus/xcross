// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:test/test.dart';
import 'package:xcross/src/shared/inspect/report_json.dart';

import '../../support/fixture_builder.dart';
import '../../support/inspect_helpers.dart';

void main() {
  final strictPerf = Platform.environment['XCROSS_PERF_STRICT'] == '1';

  test('inspects a 20 MB compressed IPA cleanly', () {
    final temp = Directory.systemTemp.createTempSync('inspect_perf_');
    try {
      final bundle = unsignedV209();
      bundle.files['Frameworks/App.framework/App'] = machO(
        signature: codeSignature(identifier: 'io.flutter.flutter.app'),
        bodySize: 20 * 1024 * 1024,
        seed: 42,
      );
      final path = bundle.writeIpa(temp, 'big.ipa', compress: true);
      expect(File(path).lengthSync(), greaterThan(19 * 1024 * 1024));

      final stopwatch = Stopwatch()..start();
      final report = inspectPath(path);
      final json = encodeReportJson(report.toJson());
      stopwatch.stop();

      expect(json, contains('"Frameworks/App.framework/App"'));
      expect(
        executableAt(
          report,
          'Frameworks/App.framework/App',
        ).signature.identifier,
        'io.flutter.flutter.app',
      );
      if (strictPerf) {
        expect(
          stopwatch.elapsed,
          lessThan(const Duration(seconds: 3)),
          reason: 'took ${stopwatch.elapsedMilliseconds} ms',
        );
      }
    } finally {
      temp.deleteSync(recursive: true);
    }
  });
}
