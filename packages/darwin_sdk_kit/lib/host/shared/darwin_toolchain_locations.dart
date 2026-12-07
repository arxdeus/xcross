// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

abstract interface class DarwinToolchainLocationsInterface {
  List<String> llvmToolDirectories();
  String get linkerInstallationHint;
  String get clangInstallationHint;
}
