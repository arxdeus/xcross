// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/dartnative/dartnative_pods.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

void main() {
  test(
    'DartNative prefers native bindings in the DN manifest over legacy entries',
    () async {
      final dir = await Directory.systemTemp.createTemp('xcross_dn_manifest-');
      addTearDown(() => dir.delete(recursive: true));
      final fs = LinuxHost().fileSystem;
      Future<void> check() => requireDartNativeBinding(fs, dir.path);
      final missing = throwsA(
        isA<FlutterBuildError>().having(
          (e) => e.toString(),
          'hint',
          contains('dn pub get'),
        ),
      );
      await expectLater(check(), missing);
      const binding =
          '{"plugins":{"ios":[{"name":"dartnative_ios","path":"bindings"}]}}';
      await File(
        p.join(dir.path, '.flutter-plugins-dependencies'),
      ).writeAsString(binding);
      final config = File(
        p.join(dir.path, '.dart_tool', 'package_config.json'),
      );
      await config.parent.create();
      const empty = '{"configVersion":2,"packages":[]}';
      const active =
          '{"configVersion":2,"packages":[{"name":"dartnative_ios","rootUri":"../bindings/"}]}';
      await config.writeAsString(empty);
      await expectLater(check(), missing);
      await config.writeAsString(active.replaceFirst('bindings', 'other'));
      await expectLater(check(), missing);
      await config.writeAsString(active);
      await check();
      final dn = File(p.join(dir.path, '.dn-plugins-dependencies'));
      await dn.writeAsString(
        '{"plugins":{"ios":[{"name":"dartnative_ios","path":"bindings","native_build":false}]}}',
      );
      await expectLater(check(), missing);
      await dn.writeAsString(binding);
      await check();
      await config.writeAsString(empty);
      await expectLater(check(), missing);
      await dn.writeAsString('{');
      await expectLater(
        check(),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.toString(),
            'manifest',
            contains(dn.path),
          ),
        ),
      );
    },
  );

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
