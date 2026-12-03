// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/update/install_layout.dart';

@internal
abstract interface class UpdateHostPolicy {
  String releaseAsset();
  Future<FileSwapOperations> prepare(InstallLayout layout);
}

@internal
abstract interface class FileSwapOperations {
  Future<bool> exists(String path);
  Future<void> copy(String source, String target);
  Future<void> move(String source, String target);
  Future<void> delete(String path);
}

// studio: 050 — whole folders, for the simulator payload `libexec/sim`
// (P7-S-1). Only hosts whose releases ship that payload (Windows) implement
// it; [FileSwap.replaceTree] refuses on the others.
@internal
abstract interface class TreeSwapOperations {
  Future<bool> treeExists(String path);

  /// Copies the folder [source] to [target] (which must not exist yet).
  Future<void> copyTree(String source, String target);

  /// Renames a folder. Windows refuses it while a file inside is open without
  /// delete sharing (a running program's own files do not stop it).
  Future<void> moveTree(String source, String target);
  Future<void> deleteTree(String path);
}
