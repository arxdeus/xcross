// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

@internal
abstract interface class SigningHttpClientFactory {
  http.Client create();
}
