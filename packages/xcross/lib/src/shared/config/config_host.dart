// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'package:meta/meta.dart';

@internal
abstract interface class ConfigHostInterface {
  RegExp get variables;
  String expandHome(String value, String Function(String name) variable);
  bool isExecutable(String path, FileStat stat);
  Future<void> replace(File temporary, File destination);
}
