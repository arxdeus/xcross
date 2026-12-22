// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/dartnative/dartnative_doctor.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';

import 'runtime_fixture.dart';

void main() {
  late String root;
  late String sdk;
  setUp(() {
    final temp = Directory.systemTemp.createTempSync('dn doctor ');
    addTearDown(() => temp.deleteSync(recursive: true));
    root = temp.path;
    sdk = p.join(root, 'sdk');
  });

  File write(String relative, [String content = 'fixture']) =>
      File(p.normalize(p.join(sdk, relative)))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);

  void precache({bool lowercase = false}) {
    write('bin/dn');
    write('bin/podhelper.rb');
    write('bin/internal/engine.version');
    write('bin/cache/ios-sdk.stamp');
    write('bin/cache/flutter_sdk.stamp');
    write(
      'bin/cache/pkg/dartnative_ios/ios/dartnative_ios.xcframework/Info.plist',
    );
    write('bin/cache/dart-sdk/bin/dart');
    write('bin/cache/dart-sdk/bin/snapshots/frontend_server.dart.snapshot');
    const engine = 'bin/cache/artifacts/engine';
    write('$engine/linux-arm64/vm_isolate_snapshot.bin');
    write('$engine/linux-arm64/isolate_snapshot.bin');
    for (final mode in FlutterBuildMode.values) {
      write('$engine/common/${mode.patchedSdk}/platform_strong.dill');
      final slice =
          '$engine/${mode.engineArtifact}/Flutter.xcframework/ios-arm64/Flutter.framework';
      for (final path in ['$slice/Flutter', '$slice/Info.plist']) {
        write(lowercase ? path.toLowerCase() : path);
      }
    }
  }

  test('does not fall back to Flutter outside a project', () async {
    precache();
    final runtime = dnRuntime(
      root,
      environment: {'FLUTTER_ROOT': sdk, 'PATH': 'empty'},
    );
    final check = (await dartNativeSdkChecks(runtime)).single;
    expect(check.status, DoctorStatus.failure);
    expect(check.message, contains('DN_ROOT'));
  });

  test(
    'checks SDK-local iPhone engines and compilers without a build',
    () async {
      precache();
      final probes = <String>[];
      final runtime = dnRuntime(
        root,
        environment: {'DN_ROOT': sdk},
        aotCompilers:
            ({
              required flutterRoot,
              required engineDirectory,
              required mode,
              sdkOnly = false,
            }) async {
              probes.add('${mode.name}:$sdkOnly');
              expect(flutterRoot, sdk);
              expect(
                engineDirectory,
                p.join(
                  sdk,
                  'bin',
                  'cache',
                  'artifacts',
                  'engine',
                  'ios-${mode.name}',
                ),
              );
              return p.join(engineDirectory, 'gen_snapshot');
            },
      );
      final checks = await dartNativeSdkChecks(runtime);
      expect(
        checks
            .where((c) => c.status != DoctorStatus.success)
            .map((c) => c.message),
        isEmpty,
      );
      expect(probes, ['profile:true', 'release:true']);
      expect(
        checks.where((c) => c.name.startsWith('AOT compiler')),
        hasLength(2),
      );
      expect(Directory(p.join(root, 'build')).existsSync(), isFalse);
    },
  );

  test('checks lowercase iOS engines in all modes without renaming', () async {
    precache(lowercase: true);
    List<String> paths() => Directory(
      root,
    ).listSync(recursive: true).map((entity) => entity.path).toList();
    final before = paths();
    final checks = await dartNativeSdkChecks(
      dnRuntime(root, environment: {'DN_ROOT': sdk}),
    );
    expect(
      checks.where((c) => c.status == DoctorStatus.success).map((c) => c.name),
      containsAll([
        'iOS engine (debug)',
        'iOS engine (profile)',
        'iOS engine (release)',
      ]),
    );
    expect(paths(), unorderedEquals(before));
  });

  Future<void> expectDebugEngineFailure() async {
    final checks = await dartNativeSdkChecks(
      dnRuntime(root, environment: {'DN_ROOT': sdk}),
    );
    final failure = checks.singleWhere((c) => c.status == DoctorStatus.failure);
    expect(failure.name, 'iOS engine (debug)');
    expect(failure.message, contains('dn precache --ios'));
  }

  test(
    'rejects a lowercase engine with a missing binary without repair',
    () async {
      precache(lowercase: true);
      final binary = write(
        'bin/cache/artifacts/engine/ios/flutter.xcframework/'
        'ios-arm64/flutter.framework/flutter',
      )..deleteSync();
      await expectDebugEngineFailure();
      expect(binary.existsSync(), isFalse);
    },
  );

  test(
    'stale engine fails debug without downloading or repairing it',
    () async {
      precache(lowercase: true);
      final stamp = write('bin/cache/ios-sdk.stamp', 'old');
      await expectDebugEngineFailure();
      expect(stamp.readAsStringSync(), 'old');
    },
  );

  test('the preferred AOT frontend needs its own host runtime', () async {
    precache();
    write('bin/cache/dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot');
    final runtime = dnRuntime(root, environment: {'DN_ROOT': sdk});
    Future<DoctorCheck> reload() async => (await dartNativeSdkChecks(
      runtime,
    )).singleWhere((c) => c.name == 'Hot reload');
    final missing = await reload();
    expect(missing.status, DoctorStatus.warning);
    expect(missing.path, endsWith('dartaotruntime'));
    write('bin/cache/dart-sdk/bin/dartaotruntime');
    expect((await reload()).status, DoctorStatus.success);
  });

  test('missing AOT and hot reload tools only warn', () async {
    precache();
    write(
      'bin/cache/dart-sdk/bin/snapshots/frontend_server.dart.snapshot',
    ).deleteSync();
    final checks = await dartNativeSdkChecks(
      dnRuntime(root, environment: {'DN_ROOT': sdk}),
    );
    expect(checks.worst, DoctorStatus.warning);
    expect(
      checks.where((c) => c.status == DoctorStatus.warning).map((c) => c.name),
      ['Hot reload', 'AOT compiler (profile)', 'AOT compiler (release)'],
    );
  });

  test(
    'checks the CocoaPods launcher selected by the project Gemfile',
    () async {
      final runtime = dnRuntime(
        root,
        environment: {'PATH': p.join('sdk', 'bin')},
      );
      write('bin/pod');
      expect((await dartNativePodChecks(runtime, root)).single.name, 'pod');
      File(p.join(root, 'Gemfile')).createSync();
      await expectLater(
        dartNativePodChecks(runtime, root),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            contains('bundle install'),
          ),
        ),
      );
      write('bin/bundle');
      expect((await dartNativePodChecks(runtime, root)).single.name, 'bundle');
      expect(Directory(p.join(root, 'ios')).existsSync(), isFalse);
    },
  );
}
