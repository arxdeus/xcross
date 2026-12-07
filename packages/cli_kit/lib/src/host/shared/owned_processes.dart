// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';
import 'package:meta/meta.dart';

@internal
final class OwnedProcesses {
  final Set<Process> _processes = {};
  Future<Process> track(Future<Process> pending, ProcessStartMode mode) async {
    final process = await pending;
    if (mode == ProcessStartMode.normal ||
        mode == ProcessStartMode.inheritStdio) {
      _processes.add(process);
      unawaited(
        process.exitCode.then<void>(
          (_) {
            _processes.remove(process);
          },
          onError: (Object error) {
            _processes.remove(process);
          },
        ),
      );
    }
    return process;
  }

  bool contains(Process process) => _processes.contains(process);
}
