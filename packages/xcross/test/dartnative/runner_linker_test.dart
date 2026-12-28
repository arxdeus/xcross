// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:darwin_sdk_kit/shared/tbd/tbd_bundle_patch.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dart_ios/native_assets.dart';
import 'package:xcross/src/shared/dartnative/dartnative_bundle_assembler.dart';
import 'package:xcross/src/shared/dartnative/dartnative_linker.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';

import 'runtime_fixture.dart';

/// Creates a minimal valid Darwin SDK bundle under [configRoot] so
/// `DarwinSdkRepository.current()` succeeds without touching host state.
Directory _createFakeDarwinSdk(Directory configRoot) {
  final bundle = Directory(
    p.join(
      configRoot.path,
      'xcross',
      'swift-sdks',
      'xcross-darwin.artifactbundle',
    ),
  )..createSync(recursive: true);
  for (final name in ['info.json', 'swift-sdk.json', 'toolset.json']) {
    File(p.join(bundle.path, name)).writeAsStringSync('{}');
  }
  File(p.join(bundle.path, TbdBundlePatch.stampName)).writeAsStringSync('ok');
  Directory(
    p.join(
      bundle.path,
      'Developer',
      'Platforms',
      'iPhoneOS.platform',
      'Developer',
      'SDKs',
      'iPhoneOS18.5.sdk',
      'System',
      'Library',
      'Frameworks',
    ),
  ).createSync(recursive: true);
  for (final root in ['Toolchains', 'Runtimes']) {
    File(
        p.joinAll([
          bundle.path,
          'Developer',
          root,
          'XcodeDefault.xctoolchain',
          'usr',
          if (root == 'Toolchains') ...['lib', 'swift', 'iphoneos'] else 'bin',
          'layouts-arm64.yaml',
        ]),
      )
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('layout: ok\n');
  }
  return bundle;
}

void main() {
  late Directory tempRoot;
  late Directory project;
  late Directory configRoot;
  late Directory cacheRoot;
  late Directory flutterRoot;
  late Directory appFramework;
  late String xcframework;
  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('xcross_dn_runner_');
    project = Directory(p.join(tempRoot.path, 'app'))..createSync();
    configRoot = Directory(p.join(tempRoot.path, 'config'))..createSync();
    cacheRoot = Directory(p.join(tempRoot.path, 'cache'))..createSync();
    flutterRoot = Directory(p.join(tempRoot.path, 'sdk'))..createSync();
    _createFakeDarwinSdk(configRoot);
    Directory(
      p.join(project.path, 'ios', 'Runner'),
    ).createSync(recursive: true);
    File(
      p.join(project.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: fixture\n');
    appFramework = Directory(p.join(tempRoot.path, 'App.framework'))
      ..createSync();
    File(p.join(appFramework.path, 'App')).writeAsStringSync('kernel');
    xcframework = p.join(flutterRoot.path, 'Flutter.xcframework');
    File(p.join(xcframework, 'ios-arm64', 'Flutter.framework', 'Flutter'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('engine');
  });
  tearDown(() => tempRoot.deleteSync(recursive: true));
  for (final mode in [FlutterBuildMode.debug, FlutterBuildMode.release]) {
    test(
      'DartNative $mode keeps project lifecycle and pod FFI symbols',
      () async {
        final runtime = dnRuntime(
          tempRoot.path,
          environment: {
            'XDG_CONFIG_HOME': configRoot.path,
            'XDG_CACHE_HOME': cacheRoot.path,
            'XCROSS_RUNNER': 'shim',
          },
        );
        final runner = p.join(project.path, 'ios', 'Runner');
        for (final name in ['AppDelegate', 'SceneDelegate']) {
          File(p.join(runner, '$name.swift')).writeAsStringSync(
            'import UIKit\nimport dartnative_ios\n'
            '${name == 'AppDelegate' ? '@main' : ''}\n'
            '@objc class $name: DartNative$name {}\n',
          );
        }
        File(p.join(runner, 'Info.plist')).writeAsStringSync(r'''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleShortVersionString</key><string>$(DN_BUILD_NAME)</string>
<key>CFBundleVersion</key><string>$(DN_BUILD_NUMBER)</string>
<key>CustomVersion</key><string>$(DN_BUILD_NAME)+$(DN_BUILD_NUMBER)</string>
<key>UIApplicationSceneManifest</key><dict>
<key>UISceneConfigurations</key><dict>
<key>UIWindowSceneSessionRoleApplication</key><array><dict>
<key>UISceneConfigurationName</key><string>Default Configuration</string>
<key>UISceneDelegateClassName</key><string>$(PRODUCT_MODULE_NAME).SceneDelegate</string>
</dict></array></dict></dict></dict></plist>''');
        final context = DartIosBuildContext(
          request: DartIosBuildRequest(
            runtime: runtime,
            projectRoot: project.path,
            bundleId: 'com.example.fixture',
            options: FlutterBuildOptions(
              pub: false,
              buildMode: mode,
              buildName: '2.3.4',
              buildNumber: '17',
            ),
          ),
          flutterRoot: flutterRoot.path,
        );
        final calls = <List<String>>[];
        final linker = DartNativeLinker(
          context,
          xcframework,
          projectRunnerBuilder: ProjectRunnerBuilder.withSeams(
            runtime,
            resolveClang: (_) async => '/bin/clang',
            resolveLd64Lld: () async => '/bin/ld64.lld',
            locateSwiftc: () async => '/bin/swiftc',
            extractSymbols: (_, _) async => true,
            locateStrip: () async => '/bin/llvm-strip',
            runChecked: (_, args, {required label}) async {
              calls.add(args);
              final output = args.indexOf('-o');
              if (output >= 0) {
                File(args[output + 1])
                  ..parent.createSync(recursive: true)
                  ..writeAsStringSync('runner-bin');
              }
            },
          ),
        );
        String pod(String path) =>
            p.joinAll([tempRoot.path, 'pods', ...path.split('/')]);
        final compiled = DartIosCompiledArtifacts(
          appFramework: appFramework.path,
          nativeAssets: const IosNativeAssetsBuildResult(
            manifestPath: '/unused',
            frameworks: [],
          ),
          pods: DartIosPodArtifacts(
            products: PodProducts(
              libraries: [pod('libExtras.a')],
              modulesDir: pod('modules'),
              moduleMaps: [
                pod('shipped/module.modulemap'),
                pod('Kit.framework/Modules/module.modulemap'),
              ],
              frameworkPaths: [pod('frameworks')],
              linkFlags: ['-framework', 'dartnative_ios'],
            ),
            registrant: null,
            registration: PluginRegistration.empty,
            bundles: [],
            resources: [],
          ),
        );
        final linked = await linker.link(compiled);
        expect(linked.runner.sceneDelegateClass, isNull);
        expect(linked.runner.xcframework, xcframework);
        expect(linked.runner.moduleName, 'Runner');
        final args = calls.expand((call) => call).toList();
        for (final name in ['AppDelegate.swift', 'SceneDelegate.swift']) {
          expect(args, contains(p.join(runner, name)));
        }
        expect(args.join(' '), isNot(contains('GeneratedRunnerSupport')));
        expect(args, isNot(contains('-dead_strip')));
        expect(args, isNot(contains(endsWith('libXcrossPodRegistrant.a'))));
        expect(args, isNot(contains('-fvisibility=hidden')));
        expect(args.contains('-S'), mode == FlutterBuildMode.release);
        final swift = calls.firstWhere(
          (call) => call.contains(p.join(runner, 'AppDelegate.swift')),
        );
        expect(
          swift,
          containsAll([pod('frameworks'), pod('modules'), pod('shipped')]),
        );
        expect(swift, isNot(contains(pod('Kit.framework/Modules'))));
        final link = calls.singleWhere(
          (call) => call.contains(pod('libExtras.a')),
        );
        expect(link, containsAll([pod('frameworks'), 'dartnative_ios']));
        if (mode == FlutterBuildMode.debug) {
          final bundle = await DartNativeBundleAssembler(
            context,
          ).assemble(linked);
          final plist = File(p.join(bundle, 'Info.plist')).readAsStringSync();
          expect(plist, contains('<string>Runner.SceneDelegate</string>'));
          expect(plist, contains('<string>Default Configuration</string>'));
          expect(plist, contains('<string>2.3.4+17</string>'));
          expect(plist, isNot(contains('RunnerSceneDelegate')));
        }
        for (final name in ['AppDelegate.swift', 'SceneDelegate.swift']) {
          File(p.join(runner, name)).deleteSync();
        }
        await expectLater(
          linker.link(compiled),
          throwsA(
            isA<FlutterBuildError>().having(
              (e) => e.toString(),
              'message',
              contains('DartNative requires Runner'),
            ),
          ),
        );
      },
    );
  }
}
