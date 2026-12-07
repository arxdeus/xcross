// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

@internal
String octalPermissionMode(int mode) =>
    (mode & 0xfff).toRadixString(8).padLeft(4, '0');
