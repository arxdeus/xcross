// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dartnative/dartnative_bundle.dart';
import 'package:xcross/src/shared/dartnative/dartnative_compiler.dart';
import 'package:xcross/src/shared/dartnative/dartnative_pack_operation.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_assets_compiler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';

import '../flutter/build/support/native_flutter_fixtures.dart';
import 'runtime_fixture.dart';

void main() {
  late String root;
  late String sdk;
  late String assets;
  File write(String path, [String text = 'data']) => File(p.normalize(path))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  Matcher failsWith(String part) => throwsA(
    isA<FlutterBuildError>().having(
      (e) => e.message,
      'message',
      contains(part),
    ),
  );
  setUp(() {
    final temp = Directory.systemTemp.createTempSync('dn_test_');
    addTearDown(() => temp.deleteSync(recursive: true));
    root = temp.path;
    sdk = p.join(root, 'sdk');
    assets = p.join(root, 'assets');
    write(
      '$root/pubspec.yaml',
      'name: example\ndependencies:\n  dartnative: any\n',
    );
    write('$root/ios/Podfile', "platform :ios, '15.0'");
    write(
      '$root/.dart_tool/package_config.json',
      '{"configVersion":2,"packages":[]}',
    );
    // Deliberately non-executable: --no-pub must not invoke dn.
    write('$sdk/bin/dn');
    Directory('$sdk/bin/internal').createSync();
    write('$root/flutter/bin/flutter');
  });
  Future<DartIosBuildContext<LinuxHost>> resolve({
    bool configured = true,
    String? launcherTarget,
    LinkRecordingProcesses? processes,
    String? flavor,
    FlutterBuildMode mode = FlutterBuildMode.debug,
  }) {
    final runtime = dnRuntime(
      root,
      launcherTarget: launcherTarget,
      processes: processes,
      environment: {
        // A drive letter would split a POSIX PATH at the colon.
        'PATH': p.join('flutter', 'bin'),
        'FLUTTER_ROOT': '$root/flutter',
        if (configured) 'DN_ROOT': sdk,
      },
    );
    return DartNativeProjectResolver<LinuxHost>().resolve(
      DartIosBuildRequest(
        runtime: runtime,
        projectRoot: root,
        bundleId: 'org.example.app',
        options: FlutterBuildOptions(
          pub: false,
          flavor: flavor,
          buildMode: mode,
          target: 'lib/custom.dart',
          buildNumber: '42',
          dartDefines: const ['LABEL=café,a', 'FLAG=true'],
        ),
      ),
    );
  }

  test('DartNative validation preserves a previous Flutter app', () async {
    final project = await Directory.systemTemp.createTemp('xcross-pack-dn-');
    addTearDown(() => project.delete(recursive: true));
    File(
      p.join(project.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: demo\n');
    File(p.join(project.path, 'ios', 'Runner', 'Info.plist'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '<plist version="1.0"><dict><key>CFBundleIdentifier</key> '
        '<string>org.example.demo</string></dict></plist>',
      );
    final runtime = dnRuntime(root);
    final previous = File(
      p.join(
        runtime.policy.outputDirectory(project.path),
        'demo.app',
        'Runner',
      ),
    )..createSync(recursive: true);
    await expectLater(
      DartNativePackOperation.pack(
        runtime: runtime,
        options: const FlutterBuildOptions(pub: false),
        projectRoot: project.path,
      ),
      throwsA(
        isA<FlutterBuildError>().having(
          (error) => error.message,
          'message',
          contains('dartnative dependency'),
        ),
      ),
    );
    expect(previous.existsSync(), isTrue);
  });
  test('DartNative uses iOS assets and SDK fonts', () async {
    final tmp = Directory(root);
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  assets: [other.txt]
  fonts:
    - family: Icons
      fonts:
        - asset: icons.ttf
dartnative:
  assets:
    - path: iOS.txt
      platforms: [ios]
    - path: android.txt
      platforms: [android]
''');
    final runtime = dnRuntime(root);
    expect(runtime.pubspecs.loadSync(tmp.path).assets, ['other.txt']);
    final info = runtime.pubspecs.loadSync(
      tmp.path,
      assetSection: 'dartnative',
    );
    expect(
      [
        for (final entry in info.assetEntries)
          if (entry.appliesTo(platform: 'ios', flavor: null)) entry.path,
      ],
      ['iOS.txt'],
    );
    final sdk = Directory(p.join(tmp.path, 'assembled'))..createSync();
    File(p.join(tmp.path, 'icons.ttf')).writeAsStringSync('original');
    File(p.join(sdk.path, 'icons.ttf')).writeAsStringSync('subset');
    File(p.join(tmp.path, '.dart_tool', 'package_config.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion":2,"packages":[]}');
    final compiler = FlutterAssetsCompiler(
      fileSystem: runtime.host.fileSystem,
      paths: runtime.host.paths.context,
      projectRoot: tmp.path,
      flutterRoot: tmp.path,
      assembledFonts: sdk.path,
      assetSection: 'dartnative',
    );
    final output = p.join(tmp.path, 'out');
    final fonts = await compiler.copyFonts(output, info);
    expect(fonts.single['family'], 'Icons');
    expect(File(p.join(output, 'icons.ttf')).readAsStringSync(), 'subset');
  });
  group('DartNativeProjectResolver', () {
    test('resolves a PATH symlink to the SDK', () async {
      final context = await resolve(
        configured: false,
        launcherTarget: p.join(sdk, 'bin', 'dn'),
      );
      expect(context.flutterRoot, Directory(sdk).resolveSymbolicLinksSync());
    });
    test('rejects a PATH wrapper without SDK directories', () async {
      write('$root/flutter/bin/dn');
      final processes = LinkRecordingProcesses(exitCode: 1);
      await expectLater(
        resolve(configured: false, processes: processes),
        failsWith('Invalid DartNative SDK'),
      );
      expect(processes.arguments.single, ['--version', '--machine']);
    });
    test('accepts a direct dependency missing from the lockfile', () async {
      write('$root/pubspec.lock', 'packages: {}');
      expect((await resolve()).flutterRoot, sdk);
    });
    test('rejects a transitive dependency in the lockfile', () async {
      write('$root/pubspec.yaml', 'name: example\n');
      write(
        '$root/pubspec.lock',
        'packages:\n  dartnative: {dependency: transitive}\n',
      );
      await expectLater(resolve(), failsWith('dartnative dependency'));
    });
    test(
      '--no-pub uses DN_ROOT instead of FLUTTER_ROOT without launching dn',
      () async {
        final context = await resolve();
        expect(context.flutterRoot, sdk);
      },
    );
    test('Flutter alone is not a DartNative SDK', () async {
      await expectLater(resolve(configured: false), failsWith('DN_ROOT'));
    });
    test('requires dartnative as a regular dependency', () async {
      write(
        '$root/pubspec.yaml',
        'name: example\ndev_dependencies:\n  dartnative: any\n',
      );
      await expectLater(resolve(), failsWith('dartnative dependency'));
    });
    for (final path in [
      'ios/Podfile',
      'sdk/bin/dn',
      '.dart_tool/package_config.json',
    ]) {
      test('reports missing $path', () async {
        File('$root/$path').deleteSync();
        await expectLater(resolve(), failsWith(path.split('/').last));
      });
    }
  });
  test('dn defaults only for valid settings and never reports credentials', () {
    String root(String settings) =>
        dartNativeAssetsRoot(LinuxHost(), settings, '/project');
    expect(root('{}'), '/project/build/native_assets/ios');
    expect(
      root('{"build-dir":"custom%20output"}'),
      '/project/custom output/native_assets/ios',
    );
    expect(root('{"build-dir":"custom"}'), '/project/custom/native_assets/ios');
    for (final settings in [
      '{"license-key":"secret"',
      '[]',
      '{"build-dir":"/secret"}',
      '{"build-dir":"https://secret"}',
      '{"build-dir":"secret#fragment"}',
      '{"build-dir":42}',
    ]) {
      expect(
        () => root(settings),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.toString(),
            'message',
            isNot(contains('secret')),
          ),
        ),
      );
    }
  });

  group('DartNativeBundle', () {
    Future<DartIosBuildContext<LinuxHost>> project({
      String? flavor,
      List<String> defines = const [],
      FlutterBuildMode mode = FlutterBuildMode.debug,
    }) {
      write('$root/pubspec.yaml', '''
name: example
version: 2.3.4+5
dependencies: {dartnative: any}
flutter: {default-flavor: old}
dartnative:
  default-flavor: staging
  assets:
    - path: staging.txt
      flavors: [staging]
''');
      write(
        '$root/ios/Runner/Info.plist',
        '<plist version="1.0"><dict><key>CFBundleIdentifier</key> '
            '<string>org.example.demo</string></dict></plist>',
      );
      final request = DartNativePackOperation.resolveRequest(
        runtime: dnRuntime(root, environment: {'DN_ROOT': sdk}),
        projectRoot: root,
        options: FlutterBuildOptions(
          flavor: flavor,
          pub: false,
          target: 'lib/other.dart',
          buildNumber: '17',
          dartDefines: defines,
          buildMode: mode,
        ),
      );
      return DartNativeProjectResolver<LinuxHost>().resolve(request);
    }

    test(
      'manifest flavor filters assets without losing the JIT license path',
      () async {
        final context = await project();
        expect(context.options.flavor, 'staging');
        expect(
          context.request.pubspec.assetEntries.single.appliesTo(
            platform: 'ios',
            flavor: context.options.flavor,
          ),
          isTrue,
        );
        expect(context.dartDefines, contains('FLUTTER_APP_FLAVOR=staging'));
        final args = DartNativeBundle(context).arguments(assets);
        expect(args.take(2), ['build', 'bundle']);
        expect(
          args,
          containsAll([
            '--target=lib/other.dart',
            '--dart-define=FLUTTER_BUILD_NAME=2.3.4',
            '--dart-define=FLUTTER_BUILD_NUMBER=17',
          ]),
        );
        expect(args.any((s) => s.contains('FLUTTER_APP_FLAVOR')), isFalse);
      },
    );
    test(
      'assemble receives the default flavor unless overridden on the CLI',
      () async {
        for (final flavor in [null, 'prod']) {
          final context = await project(
            flavor: flavor,
            mode: FlutterBuildMode.release,
          );
          final selected = flavor ?? 'staging';
          expect(context.options.flavor, selected);
          expect(context.dartDefines, contains('FLUTTER_APP_FLAVOR=$selected'));
          expect(
            DartNativeBundle(context).arguments(assets),
            contains('-dFlavor=$selected'),
          );
        }
      },
    );
    test('similarly named user keys survive the SDK flavor rewrite', () async {
      final context = await project(defines: ['FLUTTER_APP_FLAVOR_LABEL=foo']);
      final args = DartNativeBundle(context).arguments(assets);
      expect(args.first, 'assemble');
      expect(args.any((a) => a.startsWith('-dFlavor=')), isFalse);
      expect(
        context.dartDefines,
        containsAll([
          'FLUTTER_APP_FLAVOR=staging',
          'FLUTTER_APP_FLAVOR_LABEL=foo',
        ]),
      );
    });
    test('an explicit Dart flavor override survives SDK assembly', () async {
      final context = await project(
        flavor: 'prod',
        defines: ['FLUTTER_APP_FLAVOR=manual'],
      );
      final args = DartNativeBundle(context).arguments(assets);
      expect(context.options.flavor, 'prod');
      expect(args.first, 'assemble');
      expect(args.any((a) => a.startsWith('-dFlavor=')), isFalse);
      expect(
        context.dartDefines.where((d) => d.startsWith('FLUTTER_APP_FLAVOR=')),
        ['FLUTTER_APP_FLAVOR=manual'],
      );
    });
    test('JIT uses build bundle with raw user defines', () async {
      final args = DartNativeBundle(await resolve()).arguments(assets);
      expect(args.take(2), ['build', 'bundle']);
      expect(
        args,
        containsAll([
          '--debug',
          '--target-platform=ios',
          '--no-pub',
          '--target=lib/custom.dart',
          '--build-number=42',
          '--dart-define=FLUTTER_BUILD_NAME=1.0.0',
          '--dart-define=FLUTTER_BUILD_NUMBER=42',
          '--dart-define=LABEL=café,a',
          '--dart-define=FLAG=true',
        ]),
      );
    });
    for (final mode in [FlutterBuildMode.debug, FlutterBuildMode.release]) {
      test(
        '${mode.name} with hooks uses assemble and encoded defines',
        () async {
          final context = await resolve(mode: mode);
          final args = DartNativeBundle(
            context,
          ).arguments(assets, iosSdk: '/fake/iOS SDK');
          expect(args.first, 'assemble');
          expect(args.last, 'copy_flutter_bundle');
          expect(
            args,
            containsAll([
              '-dBuildMode=${mode.name}',
              '-dTargetPlatform=ios',
              '-dDnAppId=org.example.app',
              '-dTargetFile=lib/custom.dart',
              '-dSdkRoot=/fake/iOS SDK',
              '-dIosArchs=arm64',
              '-dTreeShakeIcons=${mode == FlutterBuildMode.release}',
            ]),
          );
          const prefix = '--DartDefines=';
          final encoded = args
              .singleWhere((a) => a.startsWith(prefix))
              .substring(prefix.length);
          final defines = encoded
              .split(',')
              .map((s) => utf8.decode(base64.decode(s)));
          expect(defines, context.dartDefines);
          expect(defines, containsAll(['LABEL=café,a', 'FLAG=true']));
        },
      );
    }
    test('flavored debug builds pass flavor to assemble', () async {
      final args = DartNativeBundle(
        await resolve(flavor: 'demo'),
      ).arguments(assets);
      expect(args.first, 'assemble');
      expect(args, contains('-dFlavor=demo'));
    });
    test('AOT without hooks still assembles the kernel', () async {
      final args = DartNativeBundle(
        await resolve(mode: FlutterBuildMode.release),
      ).arguments(assets);
      expect(args.first, 'assemble');
      expect(args, contains('-dBuildMode=release'));
      expect(args.any((a) => a.startsWith('-dSdkRoot=')), isFalse);
    });
    group('kernel', () {
      const id = '0123456789abcdef0123456789abcdef';
      setUp(() {
        write('$assets/NativeAssetsManifest.json', '{}');
        write('$assets/AssetManifest.bin');
      });
      test('JIT reads kernel_blob.bin without a build id', () async {
        final bundle = DartNativeBundle(await resolve());
        write('$assets/vm_snapshot_data');
        write('$assets/isolate_snapshot_data');
        final kernel = write('$assets/kernel_blob.bin');
        expect(await bundle.kernel(assets), kernel.path);
      });
      group('JIT snapshot validation', () {
        late DartNativeBundle<LinuxHost> bundle;
        late String sdkSnapshot;
        setUp(() async {
          bundle = DartNativeBundle(await resolve());
          sdkSnapshot = p.join(sdk, 'vm_isolate_snapshot.bin');
          write('$assets/kernel_blob.bin');
          write('$assets/isolate_snapshot_data');
        });

        Future<String> kernel() =>
            bundle.kernel(assets, sdkVmSnapshot: sdkSnapshot);

        test('accepts an empty VM snapshot matching the SDK', () async {
          write(sdkSnapshot, '');
          write('$assets/vm_snapshot_data', '');
          expect(await kernel(), p.join(assets, 'kernel_blob.bin'));
        });
        test('rejects an empty VM output if the SDK file is missing', () async {
          write('$assets/vm_snapshot_data', '');
          await expectLater(kernel(), failsWith('vm_snapshot_data'));
        });
        test('rejects an empty VM output if the SDK file has data', () async {
          write(sdkSnapshot);
          write('$assets/vm_snapshot_data', '');
          await expectLater(kernel(), failsWith('vm_snapshot_data'));
        });
        test('still requires the VM output to exist', () async {
          write(sdkSnapshot, '');
          await expectLater(kernel(), failsWith('vm_snapshot_data'));
        });
        test('never accepts an empty isolate snapshot', () async {
          write(sdkSnapshot, '');
          write('$assets/vm_snapshot_data', '');
          write('$assets/isolate_snapshot_data', '');
          await expectLater(kernel(), failsWith('isolate_snapshot_data'));
        });
      });
      test(
        'AOT selects only the marked build even with another kernel',
        () async {
          final bundle = DartNativeBundle(
            await resolve(mode: FlutterBuildMode.release),
          );
          final kernel = write('$root/.dart_tool/flutter_build/$id/app.dill');
          write('$root/.dart_tool/flutter_build/${'a' * 32}/app.dill');
          write('$assets/.last_build_id', '$id\n');
          expect(await bundle.kernel(assets), kernel.path);
          kernel.deleteSync();
          write('$assets/.last_build_id', id);
          await expectLater(bundle.kernel(assets), failsWith('app.dill'));
        },
      );
      for (final marker in <String?>[null, '../outside', 'abc', 'z' * 32]) {
        test('AOT rejects invalid build id: $marker', () async {
          final bundle = DartNativeBundle(
            await resolve(mode: FlutterBuildMode.release),
          );
          if (marker != null) write('$assets/.last_build_id', marker);
          await expectLater(bundle.kernel(assets), failsWith('build id'));
        });
      }
    });
  });
}
