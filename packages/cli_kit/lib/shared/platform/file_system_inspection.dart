// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';

extension HostFileSystemInspection on HostFileSystemInterface {
  FileSystemEntityType typeSync(String path, {bool followLinks = true}) {
    if (!followLinks && link(path).existsSync()) {
      return FileSystemEntityType.link;
    }
    return file(path).statSync().type;
  }
}
