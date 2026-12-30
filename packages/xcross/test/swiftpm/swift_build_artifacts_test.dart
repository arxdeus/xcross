// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/assembly.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/product_layout.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_artifacts.dart';

import 'swiftpm_test_context.dart';

@internal
final class SwiftBuildTestExecution<T extends PlatformHostInterface>
    implements SwiftPmBuildExecution<T> {
  SwiftBuildTestExecution(this.run);
  final void Function(SwiftPmBuildCommand) run;

  @override
  Future<void> execute(SwiftPmBuildCommand command) async => run(command);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class SwiftBuildTestServices
    implements SwiftPmHostBuildServices<PlatformHostInterface> {
  final rewritten = <String>[];
  @override
  Future<void> rewriteDylib(String path, Set<String> names) async {
    rewritten.add(path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _binary({required bool executable}) {
  final bytes = Uint8List(160);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0xfeedfacf, Endian.little)
    ..setUint32(12, executable ? 2 : 6, Endian.little)
    ..setUint32(16, 1, Endian.little)
    ..setUint32(20, 96, Endian.little)
    ..setUint32(32, executable ? 0x0c : 0x0d, Endian.little)
    ..setUint32(36, 96, Endian.little)
    ..setUint32(40, 24, Endian.little);
  bytes.setAll(56, ascii.encode('@rpath/libDyn.dylib'));
  return bytes;
}

void main() {
  late Directory root;
  late String out;
  late String products;
  late SwiftBuildTestServices services;
  late SwiftPmAssembly<PlatformHostInterface> assembly;
  File product(String name) => File(p.join(products, name));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('swift build ');
    addTearDown(() => root.delete(recursive: true));
    out = p.join(root.path, 'out');
    products = p.join(out, 'Products', 'Debug-iphoneos');
    await Directory(products).create(recursive: true);
    services = SwiftBuildTestServices();
    assembly = SwiftPmAssembly(
      hostBuildServices: services,
      fileSystem: PosixSwiftPmArtifactFileSystem(detectPlatformHost()),
    );
  });

  test('layouts resolve simulator release products independently', () {
    const target = IosDeploymentTarget(
      '17.0',
      platform: SimulatorBuildPlatform(),
    );
    const release = SwiftPmBuildConfiguration.release;
    expect(
      const NativeProductLayout().productsDirectory(root.path, target, release),
      p.join(root.path, target.swiftSdkTriple, 'release'),
    );
    expect(
      const SwiftBuildProductLayout().productsDirectory(
        root.path,
        target,
        release,
      ),
      p.join(out, 'Products', 'Release-iphonesimulator'),
    );
  });

  test(
    'builds source fallback headers before scanning Swift consumers',
    () async {
      final runtime = testSwiftPmRuntime();
      const target = IosDeploymentTarget(
        '17.0',
        platform: SimulatorBuildPlatform(),
      );
      final directory = p.join(
        out,
        'Intermediates.noindex',
        'GeneratedModuleMaps-iphonesimulator',
      );
      final calls = <List<String>>[];
      const args = ['--product', 'App'];
      final command = SwiftPmBuildCommand(
        executable: 'swift-build',
        arguments: args,
        environment: const {},
        scratchPath: root.path,
        targetBuildDir: p.join(out, 'Products', 'Debug-iphonesimulator'),
        consumerProducts: const {},
        policy: runtime.backend.commandPolicy,
      );
      await runtime.backend.compile(
        SwiftPmCompilation(
          plan: runtime.buildPlan,
          reader: runtime.planReader,
          consumerRepair: runtime.consumerRepair,
          execution: SwiftBuildTestExecution((call) {
            calls.add(call.arguments);
            if (call.arguments.contains('--target')) {
              Directory(directory).createSync(recursive: true);
              for (final name in ['Bridge', 'Unrelated']) {
                File(p.join(directory, '$name-Swift.h')).createSync();
                File(p.join(directory, '$name.modulemap')).createSync();
              }
            }
          }),
          command: command,
          target: target,
          product: 'App',
          interopTargets: const {'Unrelated'},
          fallbackModules: const {'Bridge'},
          warmup: (call) async => calls.add(call.arguments),
        ),
      );
      expect(calls, [
        args,
        ['--target', 'Bridge'],
        [
          ...args,
          '-Xswiftc',
          '-Xcc',
          '-Xswiftc',
          '-I$directory',
          '-Xswiftc',
          '-Xcc',
          '-Xswiftc',
          '-fmodule-map-file=${p.join(directory, 'Bridge.modulemap')}',
        ],
      ]);
    },
  );

  test(
    'the native layout uses Modules and leaves unknown bundle resources unset',
    () async {
      await product('App').writeAsBytes(_binary(executable: true));
      await Directory(p.join(products, 'Sample_Core.bundle')).create();
      await Directory(p.join(products, 'Core.swiftmodule')).create();
      final modules = await Directory(p.join(products, 'Modules')).create();
      final result = await assembly.discoverExecutable(
        products,
        productName: 'App',
        layout: const NativeProductLayout(),
      );
      expect(result.modulesPath, modules.path);
      expect(result.resourceBundles.single.resources, isNull);
    },
  );

  test('ignores malformed projects without dropping valid packages', () async {
    final contents = {
      'guid': 'PACKAGE:sample-id',
      'projectName': 'Sample',
      'projectDirectory': root.path,
    };
    await File(p.join(root.path, 'manifest.pif')).writeAsString(
      jsonEncode([
        null,
        {'type': 'project', 'contents': false},
        {
          'type': 'project',
          'contents': {...contents, 'projectName': 42},
        },
        {'type': 'project', 'contents': contents},
      ]),
    );
    final artifacts = SwiftBuildArtifacts(
      products,
      PosixSwiftPmArtifactFileSystem(detectPlatformHost()),
    );
    expect((await artifacts.packages()).single.identity, 'sample-id');
  });

  test(
    'stages executable and dylib beside modules and built bundles',
    () async {
      final app = await product('App').writeAsBytes(_binary(executable: true));
      final dylib = await product(
        'libDyn.dylib',
      ).writeAsBytes(_binary(executable: false));
      await Directory(p.join(products, 'Core.swiftmodule')).create();
      final bundle = await Directory(
        p.join(products, 'Sample_Core.bundle'),
      ).create();
      await File(p.join(bundle.path, 'note.txt')).writeAsString('built');
      await File(p.join(root.path, 'manifest.pif')).writeAsString(
        jsonEncode([
          {
            'type': 'project',
            'contents': {
              'guid': 'PACKAGE:sample-id',
              'projectName': 'Sample',
              'projectDirectory': root.path,
            },
          },
        ]),
      );
      final result = await assembly.discoverExecutable(
        products,
        productName: 'App',
        layout: const SwiftBuildProductLayout(),
      );
      expect(result.executablePath, app.path);
      expect(result.modulesPath, products);
      expect(result.resourceBundlePaths, [bundle.path]);
      expect(result.resourceBundles.single.resources, isEmpty);
      expect(
        result.resourceBundles.single.bundleIdentifier,
        'sample-id.Core.resources',
      );
      expect(result.dylibPaths, [dylib.path]);
      expect(services.rewritten, [dylib.path]);
      for (final file in [app, dylib]) {
        expect(
          String.fromCharCodes(await file.readAsBytes()),
          contains('@rpath/Dyn.framework/Dyn\x00'),
        );
      }
      final library = await assembly.discoverAndRewriteDylibs(
        products,
        productName: 'Dyn',
        layout: const SwiftBuildProductLayout(),
      );
      expect(library.libraryPath, dylib.path);
      expect(library.modulesDir, products);
      expect(
        library.dynamicProducts.single.installName,
        '@rpath/Dyn.framework/Dyn',
      );
    },
  );

  test(
    'requires a Swift Build link plan and returns archive and Clang maps',
    () async {
      final archive = await product('libStat.a').writeAsString('!<arch>\n');
      final plan = product('libDyn.dylib').path;
      await File(plan).writeAsString('not an embeddable product');
      await File(p.join(out, 'debug.yaml')).writeAsString('''
commands:
  "link":
    tool: shell
    args: ["swiftc","-lstale","-o",${jsonEncode(plan)}]
''');
      await Directory(p.join(products, 'Modules')).create();
      final discover = assembly.discoverAndRewriteDylibs;
      await expectLater(
        discover(
          products,
          productName: 'Stat',
          staticLinkPlanProduct: 'Dyn',
          layout: const SwiftBuildProductLayout(),
        ),
        throwsA(
          isA<SwiftPmError>().having(
            (e) => e.message,
            'message',
            contains('Swift Build link plan'),
          ),
        ),
      );
      final intermediates = p.join(out, 'Intermediates.noindex');
      final map = await File(
        p.join(intermediates, 'GeneratedModuleMaps-iphoneos', 'CMod.modulemap'),
      ).create(recursive: true);
      await map.writeAsString('module CMod {}');
      final manifest = await File(
        p.join(
          intermediates,
          'XCBuildData',
          'sample.xcbuilddata',
          'manifest.json',
        ),
      ).create(recursive: true);
      await manifest.writeAsString(
        jsonEncode({
          'commands': {
            'Ld': {
              'args': [
                'clang',
                '-dynamiclib',
                '-framework',
                'UIKit',
                '-lz',
                '-o',
                plan,
              ],
            },
            'Copy': {
              'outputs': [map.path],
            },
          },
        }),
      );
      final result = await discover(
        products,
        productName: 'Stat',
        staticLinkPlanProduct: 'Dyn',
        layout: const SwiftBuildProductLayout(),
      );
      expect(result.libraryPath, archive.path);
      expect(result.modulesDir, isNull);
      expect(result.staticLinkArguments, ['-framework', 'UIKit', '-lz']);
      expect(result.moduleMapFiles, [map.path]);
      expect(result.dylibPaths, isEmpty);
    },
  );

  test('archives only objects linked by the selected product', () async {
    final inputs = [product('Plugins.o').path, product('Plugin A.o').path];
    final archive = product('libPlugins.a');
    final manifest = await File(
      p.join(
        out,
        'Intermediates.noindex',
        'XCBuildData',
        'sample.xcbuilddata',
        'manifest.json',
      ),
    ).create(recursive: true);
    await manifest.writeAsString(
      jsonEncode({
        'commands': {
          'Other': {
            'args': ['clang', '-o', product('libOther.dylib').path],
            'inputs': [product('Other.o').path],
          },
          'Plan': {
            'args': ['swiftc', '-lz', '-o', product('libPlan.dylib').path],
            'inputs': [
              ...inputs,
              inputs.first,
              product('Plan.LinkFileList').path,
              p.join(out, 'Products', 'Release-iphoneos', 'Stale.o'),
            ],
          },
        },
      }),
    );
    var calls = 0;
    Future<SwiftPmBuildResult> discover() => assembly.discoverAndRewriteDylibs(
      products,
      productName: 'Plugins',
      staticLinkPlanProduct: 'Plan',
      promotedProducts: const {'Other'},
      layout: const SwiftBuildProductLayout(),
      writeArchive: (output, objects) async {
        calls++;
        expect(output, archive.path);
        expect(objects, inputs);
        await archive.writeAsString('!<arch>\n');
      },
    );
    expect((await discover()).libraryPath, archive.path);
    expect((await discover()).staticLinkArguments, ['-lz']);
    expect(calls, 1);
    // libtool has merged a library that the plan links, so archive again.
    product('libz.a').createSync();
    expect((await discover()).staticLinkArguments, ['-lz']);
    expect(calls, 2);
  });

  test('rejects missing executable and empty archive before staging', () async {
    await expectLater(
      assembly.discoverExecutable(
        products,
        productName: 'Missing',
        layout: const SwiftBuildProductLayout(),
      ),
      throwsA(isA<SwiftPmError>()),
    );
    await product('libStat.a').create();
    await expectLater(
      assembly.discoverAndRewriteDylibs(
        products,
        productName: 'Stat',
        staticLinkPlanProduct: 'Dyn',
        layout: const SwiftBuildProductLayout(),
      ),
      throwsA(
        isA<SwiftPmError>().having(
          (e) => e.message,
          'message',
          contains('libStat.a'),
        ),
      ),
    );
  });
}
