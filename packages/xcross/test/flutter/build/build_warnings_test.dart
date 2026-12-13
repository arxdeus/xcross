// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/build_warnings.dart';

import '../flutter_test_log.dart';

void main() {
  test('deduplicates each code and subject and summarizes one build', () {
    final output = RecordingFlutterLogOutput();
    final warnings = BuildWarnings(Log(output: output));

    void warn(String subject) => warnings.warn(
      'build.resource_missing',
      subject: subject,
      message: 'Missing resource $subject',
      hint: 'Restore it.',
    );

    warn('A.plist');
    warn('A.plist');
    warn('B.plist');

    expect(output.errors, hasLength(2));
    expect(output.errors.first, contains('[build.resource_missing]'));
    expect(
      warnings.takeSummary(),
      'Build finished with 2 warnings: build.resource_missing ×2',
    );
    expect(warnings.takeSummary(), isNull);
  });

  test('counts distinct warning codes once per subject', () {
    final warnings = BuildWarnings(Log(output: RecordingFlutterLogOutput()));

    warnings.warn(
      'build.resource_missing',
      subject: 'Settings.plist',
      message: 'Missing resource Settings.plist',
      hint: 'Restore it.',
    );
    warnings.warn(
      'build.storyboard_skipped',
      subject: 'UIMainStoryboardFile:Main',
      message: 'Removed missing storyboard reference.',
      hint: 'Restore it.',
    );

    expect(
      warnings.takeSummary(),
      'Build finished with 2 warnings: '
      'build.resource_missing ×1, build.storyboard_skipped ×1',
    );
  });
}
