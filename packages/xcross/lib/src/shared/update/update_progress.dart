// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:meta/meta.dart';

@internal
abstract final class UpdatePhases {
  static const release = [
    'Download release archive',
    'Download checksum manifest',
    'Verify archive',
    'Extract release bundle',
    'Install release',
    'Verify installed release',
  ];

  static const source = [
    'Clone repository',
    'Fetch commit',
    'Check out commit',
    'Resolve dependencies',
    'Build xcross',
    'Install source build',
    'Verify installed source build',
  ];
}

@internal
final class UpdateProgress {
  UpdateProgress(this.group, this.total, {required this.log});

  final String group;
  final int total;
  final Log log;

  int _completed = 0;

  String nextLabel(String action) {
    if (_completed >= total) {
      throw StateError('$group progress already completed');
    }
    _completed++;
    return '$group [$_completed/$total] $action';
  }

  Future<T> run<T>(String action, Future<T> Function() body) =>
      log.logStep(nextLabel(action), body);
}
