// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';

/// DN also ships bin/flutter. Its binaries are not interchangeable with
/// stock Flutter, even when both SDKs pin the same upstream revision.
@internal
bool isDartNativeSdk(PlatformHostInterface host, String root) =>
    ['dn', 'dn.bat'].any(
      (name) => host.fileSystem
          .file(host.paths.context.join(root, 'bin', name))
          .existsSync(),
    );
