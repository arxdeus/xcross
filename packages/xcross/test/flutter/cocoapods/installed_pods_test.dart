// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/cocoapods/installed_pods.dart';

void main() {
  test(
    'DN Podfile sees the selected SDK without losing generated settings',
    () async {
      final dir = await Directory.systemTemp.createTemp('xcross_dn_pods-');
      addTearDown(() => dir.delete(recursive: true));
      final fs = LinuxHost().fileSystem;
      final file = File(p.join(dir.path, 'DartNative', 'Generated.xcconfig'));
      await ensureDartNativeRoot(fs, dir.path, '/sdk');
      expect(await file.readAsString(), 'DN_ROOT=/sdk\n');
      await file.writeAsString('DN_ROOT=/old\r\nDN_TARGET=lib/app.dart\r\n');
      await ensureDartNativeRoot(fs, dir.path, '/new sdk');
      expect(
        await file.readAsString(),
        'DN_ROOT=/new sdk\r\nDN_TARGET=lib/app.dart\r\n',
      );
    },
  );
}
