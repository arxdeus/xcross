// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'package:meta/meta.dart';

/// Per-OS concerns of running setup scripts: cache layout, interpreter and
/// atomic replacement.
@internal
abstract interface class SetupScriptHost {
  /// Cache file for content [digest], keeping the script's [extension]
  /// (without dot) when it has one.
  File cachedFile(String digest, {String? extension});
  File cachePointer(String digest);

  /// The executable to start for interpreter [command].
  Future<String> locate(String command);
  void replace(File temporary, File destination);
}
