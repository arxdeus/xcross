// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/swiftpm/backend_selection.dart';

@internal
const swiftBackendOption = CliOption(
  allowed: swiftBackendNames,
  help:
      'SwiftPM build engine. Overrides swift_backend in project settings (default: swiftbuild).',
);
