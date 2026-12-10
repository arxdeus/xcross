// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:meta/meta.dart';

/// Deduplicates coded warnings during one bundle build and summarizes them.
@internal
final class BuildWarnings {
  BuildWarnings(this.log);

  final Log log;
  final Set<(String, String)> _seen = {};
  final Map<String, int> _counts = {};

  void warn(
    String code, {
    required String subject,
    required String message,
    required String hint,
  }) {
    if (!_seen.add((code, subject))) return;
    _counts.update(code, (count) => count + 1, ifAbsent: () => 1);
    log.logWarn('[$code] $message\n  hint: $hint');
  }

  String? takeSummary() {
    if (_counts.isEmpty) return null;
    final codes = _counts.keys.toList()..sort();
    final total = _counts.values.fold(0, (sum, count) => sum + count);
    final summary =
        'Build finished with $total warning${total == 1 ? '' : 's'}: '
        '${[for (final code in codes) '$code ×${_counts[code]}'].join(', ')}';
    _seen.clear();
    _counts.clear();
    return summary;
  }
}
