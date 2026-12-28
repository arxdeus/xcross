// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/apple/windows_command_line_spiller.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/compose/build/objc_runner_builder.dart';
import 'package:xcross/src/shared/compose/build/swift_runner_builder.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';

import 'support/compose_platforms.dart';

const _numericsMap =
    '/ws/checkouts/swift-numerics/Sources/_NumericsShims/include/'
    'module.modulemap';

void main() {
  late ComposeTestSession session;
  setUp(() {
    session = createComposeTestSession();
  });
  tearDown(() => session.dispose());
  test(
    'ObjC and Swift runners use simulator triples SDK linker and runtime',
    () async {
      final fixture =
          ComposeFixture.create(
              session,
              session.fixtureSimulatorTarget,
              sdkVersion: '26.5',
            )
            ..createSdk()
            ..createCompilerRt();
      addTearDown(fixture.dispose);
      final objc = <ComposeCall>[];
      await ObjcRunnerBuilder.withSeams(
        fixture.toolchain.runner,
        runChecked: (executable, arguments, {workingDirectory}) async {
          objc.add(ComposeCall(executable, arguments, workingDirectory));
          fixture.writeMachO(arguments[arguments.indexOf('-o') + 1]);
        },
      ).build(
        project: fixture.objcProject,
        frameworkPath: fixture.frameworkPath,
        toolchain: fixture.toolchain,
      );
      expect(
        objc.first.arguments,
        containsAllInOrder(['-target', 'arm64-apple-ios15.0-simulator']),
      );
      expect(
        objc.first.arguments,
        contains('-mios-simulator-version-min=15.0'),
      );
      expect(objc.first.arguments, contains(fixture.iphoneSdk));
      expect(
        objc.last.arguments,
        containsAllInOrder([
          '-platform_version',
          'ios-simulator',
          '15.0',
          '26.5',
        ]),
      );
      expect(objc.last.arguments, contains(fixture.compilerRtIosPath));
      expect(
        objc.last.arguments,
        contains(p.join(fixture.objcBuildDir, 'Runner')),
      );
      final swift = <ComposeCall>[];
      final output =
          await SwiftRunnerBuilder.withSeams(
            fixture.toolchain.runner,
            runChecked: (executable, arguments, {workingDirectory}) async {
              swift.add(ComposeCall(executable, arguments, workingDirectory));
              fixture.writeMachO(arguments[arguments.indexOf('-o') + 1]);
            },
          ).build(
            project: fixture.swiftProject,
            frameworkPath: fixture.frameworkPath,
            toolchain: fixture.toolchain,
          );
      expect(
        output,
        p.join(
          fixture.root,
          'build',
          'xcross-ios-simulator',
          'swift-runner',
          'Runner',
        ),
      );
      expect(
        swift.single.arguments,
        containsAllInOrder(['-target', 'arm64-apple-ios15.0-simulator']),
      );
      expect(
        swift.single.arguments,
        containsAllInOrder(['-sdk', fixture.iphoneSdk]),
      );
      expect(
        swift.single.arguments,
        containsAllInOrder(['-platform_version', '-Xlinker', 'ios-simulator']),
      );
      expect(swift.single.arguments, contains(fixture.compilerRtIosPath));
    },
  );

  test(
    'ObjC runner imports UIKit and framework and links exact iOS runner inputs',
    () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      final calls = <ComposeCall>[];
      addTearDown(fixture.dispose);

      final output =
          await ObjcRunnerBuilder.withSeams(
            fixture.toolchain.runner,
            runChecked: (executable, arguments, {workingDirectory}) async {
              calls.add(ComposeCall(executable, arguments, workingDirectory));
              if (executable == fixture.toolchain.clang) {
                File(
                  p.join(fixture.objcBuildDir, 'main.o'),
                ).writeAsStringSync('object');
              } else if (executable == fixture.toolchain.ld64Lld) {
                fixture.writeMachO(p.join(fixture.objcBuildDir, 'Runner'));
              }
            },
          ).build(
            project: fixture.objcProject,
            frameworkPath: fixture.frameworkPath,
            toolchain: fixture.toolchain,
          );

      expect(output, p.join(fixture.objcBuildDir, 'Runner'));
      expect(calls, hasLength(2));
      final mainSource = File(
        p.join(
          fixture.root,
          'build',
          'xcross-compose',
          'generated-runner',
          'main.m',
        ),
      ).readAsStringSync();
      expect(mainSource, contains('#import <UIKit/UIKit.h>'));
      expect(mainSource, contains('#import <Shared/Shared.h>'));
      expect(
        mainSource,
        contains('[SharedMainViewControllerKt MainViewController]'),
      );
      expect(mainSource, contains('UIApplicationMain'));
      // A transparent Compose layer over a colourless UIWindow renders as a
      // black screen on device, so the runner must colour the window.
      expect(
        mainSource,
        contains('window.backgroundColor = [UIColor systemBackgroundColor];'),
      );

      expect(calls.first.executable, fixture.toolchain.clang);
      expect(calls.first.workingDirectory, fixture.root);
      expect(
        calls.first.arguments,
        containsAllInOrder(['-target', 'arm64-apple-ios15.0']),
      );
      expect(
        calls.first.arguments,
        containsAllInOrder(['-isysroot', fixture.iphoneSdk]),
      );
      expect(
        calls.first.arguments,
        containsAllInOrder(['-F', p.dirname(fixture.frameworkPath)]),
      );
      expect(
        calls.first.arguments,
        containsAllInOrder(['-I', p.join(fixture.frameworkPath, 'Headers')]),
      );
      expect(
        calls.first.arguments,
        containsAllInOrder(['-miphoneos-version-min=15.0']),
      );

      expect(calls.last.executable, fixture.toolchain.ld64Lld);
      expect(calls.last.arguments, containsAllInOrder(['-arch', 'arm64']));
      expect(
        calls.last.arguments,
        containsAllInOrder(['-platform_version', 'ios', '15.0', '26.5']),
      );
      expect(
        calls.last.arguments,
        containsAllInOrder(['-syslibroot', fixture.iphoneSdk]),
      );
      expect(
        calls.last.arguments,
        containsAllInOrder(['-framework', 'Shared']),
      );
      expect(calls.last.arguments, containsAllInOrder(['-framework', 'UIKit']));
      final args = calls.last.arguments;
      expect(args.skip(args.indexOf('-dead_strip')).take(2), [
        '-dead_strip',
        '--dead-strip-duplicates',
      ]);
      // A KMP framework with Swift dependencies autolinks the Swift runtime
      // (#180): the SDK stubs and the toolchain's compatibility archives.
      expect(
        calls.last.arguments,
        containsAllInOrder([
          '-L',
          p.join(fixture.iphoneSdk, 'usr', 'lib', 'swift'),
          '-L',
          p.join(
            fixture.toolchain.darwinSdkBundle,
            'Developer',
            'Toolchains',
            'XcodeDefault.xctoolchain',
            'usr',
            'lib',
            'swift',
            'iphoneos',
          ),
          '-lobjc',
        ]),
      );
      expect(
        calls.last.arguments,
        containsAllInOrder(['-rpath', '@executable_path/Frameworks']),
      );
    },
  );

  test('Swift runner removes a stale Runner directory left by the generated '
      'runner before linking (#184)', () async {
    final fixture = ComposeFixture.create(session, session.fixtureIPhoneTarget)
      ..createSdk();
    addTearDown(fixture.dispose);
    final exePath = p.join(fixture.root, 'build', 'xcross-compose', 'Runner');
    File(p.join(exePath, 'main.m'))
      ..createSync(recursive: true)
      ..writeAsStringSync('stale');
    var sawDirectoryAtLink = true;

    final output =
        await SwiftRunnerBuilder.withSeams(
          fixture.toolchain.runner,
          runChecked: (executable, arguments, {workingDirectory}) async {
            sawDirectoryAtLink = Directory(exePath).existsSync();
            fixture.writeMachO(exePath);
          },
        ).build(
          project: fixture.swiftProject,
          frameworkPath: fixture.frameworkPath,
          toolchain: fixture.toolchain,
        );

    expect(sawDirectoryAtLink, isFalse);
    expect(output, exePath);
    expect(File(exePath).existsSync(), isTrue);
  });

  test(
    'Swift runner compiles all detected sources with resource dir, linker, framework search, and rpath',
    () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      final calls = <ComposeCall>[];
      addTearDown(fixture.dispose);

      final output =
          await SwiftRunnerBuilder.withSeams(
            fixture.toolchain.runner,
            runChecked: (executable, arguments, {workingDirectory}) async {
              calls.add(ComposeCall(executable, arguments, workingDirectory));
              fixture.writeMachO(
                p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
              );
            },
          ).build(
            project: fixture.swiftProject,
            frameworkPath: fixture.frameworkPath,
            toolchain: fixture.toolchain,
            deploymentTarget: '18.2',
          );

      expect(output, p.join(fixture.root, 'build', 'xcross-compose', 'Runner'));
      expect(calls, hasLength(1));
      expect(calls.single.executable, fixture.toolchain.swiftc);
      expect(calls.single.workingDirectory, fixture.root);
      expect(
        calls.single.arguments,
        containsAllInOrder(['-sdk', fixture.iphoneSdk]),
      );
      expect(
        calls.single.arguments,
        containsAllInOrder(['-target', 'arm64-apple-ios18.2']),
      );
      expect(
        calls.single.arguments,
        containsAllInOrder(['-resource-dir', fixture.resourceDir]),
      );
      expect(
        calls.single.arguments,
        containsAllInOrder(['-F', p.dirname(fixture.frameworkPath)]),
      );
      expect(
        calls.single.arguments,
        containsAllInOrder(['-framework', 'Shared']),
      );
      expect(calls.single.arguments, contains('-parse-as-library'));
      expect(
        calls.single.arguments,
        contains('-use-ld=${fixture.toolchain.ld64Lld}'),
      );
      expect(
        calls.single.arguments,
        containsAllInOrder([
          '-Xlinker',
          '-arch',
          '-Xlinker',
          'arm64',
          '-Xlinker',
          '-platform_version',
          '-Xlinker',
          'ios',
          '-Xlinker',
          '18.2',
          '-Xlinker',
          '26.5',
        ]),
      );
      final args = calls.single.arguments;
      expect(args.skip(args.indexOf('-dead_strip') - 1).take(4), [
        '-Xlinker',
        '-dead_strip',
        '-Xlinker',
        '--dead-strip-duplicates',
      ]);
      expect(
        calls.single.arguments,
        containsAllInOrder([
          '-Xlinker',
          '-rpath',
          '-Xlinker',
          '@executable_path/Frameworks',
        ]),
      );
      // No .../lib/clang/<version>/lib/darwin/libclang_rt.ios.a exists
      // under this fixture's darwinSdkBundle (createSdk() never calls
      // createCompilerRt()), so _compilerRtIos must find nothing and the
      // build must not fail or inject a bogus path.
      expect(calls.single.arguments, isNot(contains('libclang_rt.ios.a')));
      expect(
        calls.single.arguments,
        containsAll(fixture.swiftProject.swiftSources),
      );
    },
  );

  test('Swift runner routes Apple-only macro modules to the macro server '
      'ahead of the sources', () async {
    final fixture = ComposeFixture.create(session, session.fixtureIPhoneTarget)
      ..createSdk();
    addTearDown(fixture.dispose);
    final calls = <ComposeCall>[];
    final requested = <String>[];
    const plugins = [
      '-plugin-path',
      '/toolchain/usr/lib/swift/host/plugins',
      '-load-plugin-executable',
      '/xcross/lib/OpenAppleMacrosServer#SwiftUIMacros',
    ];

    await SwiftRunnerBuilder.withSeams(
      fixture.toolchain.runner,
      runChecked: (executable, arguments, {workingDirectory}) async {
        calls.add(ComposeCall(executable, arguments, workingDirectory));
        fixture.writeMachO(
          p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
        );
      },
      macroPlugins: (toolchain) async {
        requested.add(toolchain.swiftc);
        return plugins;
      },
    ).build(
      project: fixture.swiftProject,
      frameworkPath: fixture.frameworkPath,
      toolchain: fixture.toolchain,
    );

    expect(requested, [fixture.toolchain.swiftc]);
    final arguments = calls.single.arguments;
    expect(arguments, containsAllInOrder(plugins));
    expect(
      arguments.indexOf('-load-plugin-executable'),
      lessThan(arguments.indexOf(fixture.swiftProject.swiftSources.first)),
    );
  });

  test('Swift runner compiles and links against the host Swift packages, '
      'and without them passes exactly the same arguments as before', () async {
    final fixture = ComposeFixture.create(session, session.fixtureIPhoneTarget)
      ..createSdk();
    addTearDown(fixture.dispose);
    Future<List<String>> argumentsWith(HostPackageLink? packages) async {
      late List<String> arguments;
      await SwiftRunnerBuilder.withSeams(
        fixture.toolchain.runner,
        runChecked: (executable, args, {workingDirectory}) async {
          arguments = args;
          fixture.writeMachO(
            p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
          );
        },
      ).build(
        project: fixture.swiftProject,
        frameworkPath: fixture.frameworkPath,
        toolchain: fixture.toolchain,
        packages: packages,
      );
      return arguments;
    }

    const link = HostPackageLink(
      productName: 'AppPackageDependencies',
      libraryPath: '/ws/debug/libAppPackageDependencies.dylib',
      modulesDir: '/ws/debug/Modules',
      moduleMapFiles: [_numericsMap],
      frameworkSearchPaths: ['/ws/debug'],
      build: SwiftPmBuildResult(
        libraryPath: '/ws/debug/libAppPackageDependencies.dylib',
        dylibPaths: ['/ws/debug/libAppPackageDependencies.dylib'],
        modulesDir: '/ws/debug/Modules',
        moduleMapFiles: [_numericsMap],
        headerSearchPaths: ['/ws/checkouts/transitive/Core/Public'],
      ),
    );
    final without = await argumentsWith(null);
    expect(without, isNot(contains('-ObjC')));
    expect(
      fixture.toolchain.toNativeToolchain(llvmAr: 'llvm-ar').llvmAr,
      'llvm-ar',
    );
    final with_ = await argumentsWith(link);
    final extra = [
      '-I',
      '/ws/debug/Modules',
      '-Xcc',
      '-DSWIFT_PACKAGE',
      '-Xcc',
      '-I/ws/checkouts/transitive/Core/Public',
      '-Xcc',
      '-fmodule-map-file=$_numericsMap',
      '-F',
      '/ws/debug',
      '-Xlinker',
      '/ws/debug/libAppPackageDependencies.dylib',
    ];
    // The package flags go right before the sources; nothing else moves.
    final sources = without.indexOf(fixture.swiftProject.swiftSources.first);
    expect(with_, [
      ...without.sublist(0, sources),
      ...extra,
      ...without.sublist(sources),
    ]);
    final mixed = await argumentsWith(
      HostPackageLink.withPods(
        swiftPm: link,
        deploymentTarget: '15.0',
        pods: const PodProducts(
          libraries: ['/pods/libKit.a'],
          modulesDir: '/pods/modules',
          linkFlags: ['-framework', 'CoreData'],
        ),
        assets: (bundles: const [], resources: const []),
      ),
    );
    expect(
      mixed,
      containsAll([
        ...extra,
        '/pods/libKit.a',
        '/pods/modules',
        '-ObjC',
        'CoreData',
      ]),
    );
  });

  test('Swift runner links the real compiler-rt static library when the '
      'Darwin SDK bundle has one', () async {
    // A non-Apple clang driving the swiftc link (Ubuntu's packaged clang,
    // the Windows swift.org LLVM's clang) doesn't auto-link
    // libclang_rt.ios.a the way Apple's own clang does, and the link then
    // fails with "undefined symbol: ___isPlatformVersionAtLeast" (a
    // symbol libclang_rt.ios.a provides). Confirm the builder passes it
    // explicitly via -Xlinker when the Darwin SDK bundle has one staged.
    final fixture = ComposeFixture.create(session, session.fixtureIPhoneTarget)
      ..createSdk()
      ..createCompilerRt();
    final calls = <ComposeCall>[];
    addTearDown(fixture.dispose);

    await SwiftRunnerBuilder.withSeams(
      fixture.toolchain.runner,
      runChecked: (executable, arguments, {workingDirectory}) async {
        calls.add(ComposeCall(executable, arguments, workingDirectory));
        fixture.writeMachO(
          p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
        );
      },
    ).build(
      project: fixture.swiftProject,
      frameworkPath: fixture.frameworkPath,
      toolchain: fixture.toolchain,
    );

    expect(
      calls.single.arguments,
      containsAllInOrder(['-Xlinker', fixture.compilerRtIosPath]),
    );
  });

  test(
    'Swift runner picks the newest clang version directory deterministically '
    'when multiple exist',
    () async {
      // _compilerRtIos sorts candidate version directories rather than
      // trusting Directory.listSync()'s filesystem-dependent order, so this
      // must pick "21" over "19" regardless of listing order. Mirrors the
      // matching konan_configuration_test.dart test for
      // _findCompilerRtDarwinDir.
      final fixture =
          ComposeFixture.create(session, session.fixtureIPhoneTarget)
            ..createSdk()
            ..createCompilerRt();
      final olderDir = p.join(
        fixture.darwinSdkBundle,
        'Developer',
        'Toolchains',
        'XcodeDefault.xctoolchain',
        'usr',
        'lib',
        'clang',
        '19',
        'lib',
        'darwin',
      );
      Directory(olderDir).createSync(recursive: true);
      File(
        p.join(olderDir, 'libclang_rt.ios.a'),
      ).writeAsStringSync('WRONG-should-not-be-picked');
      final calls = <ComposeCall>[];
      addTearDown(fixture.dispose);

      await SwiftRunnerBuilder.withSeams(
        fixture.toolchain.runner,
        runChecked: (executable, arguments, {workingDirectory}) async {
          calls.add(ComposeCall(executable, arguments, workingDirectory));
          fixture.writeMachO(
            p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
          );
        },
      ).build(
        project: fixture.swiftProject,
        frameworkPath: fixture.frameworkPath,
        toolchain: fixture.toolchain,
      );

      expect(
        calls.single.arguments,
        containsAllInOrder(['-Xlinker', fixture.compilerRtIosPath]),
      );
    },
  );

  test(
    'rejects missing inputs and non Mach-O runner output without invoking file',
    () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      addTearDown(fixture.dispose);

      await expectLater(
        ObjcRunnerBuilder(fixture.toolchain.runner).build(
          project: fixture.objcProject,
          frameworkPath: p.join(fixture.root, 'missing.framework'),
          toolchain: fixture.toolchain,
        ),
        throwsA(isA<XcrossError>()),
      );

      await expectLater(
        SwiftRunnerBuilder.withSeams(
          fixture.toolchain.runner,
          runChecked: (executable, arguments, {workingDirectory}) async {
            File(p.join(fixture.root, 'build', 'xcross-compose', 'Runner'))
              ..createSync(recursive: true)
              ..writeAsStringSync('not macho');
          },
        ).build(
          project: fixture.swiftProject,
          frameworkPath: fixture.frameworkPath,
          toolchain: fixture.toolchain,
        ),
        throwsA(isA<XcrossError>()),
      );
    },
  );

  for (final valid in _validMachOOutputs) {
    test('ObjC runner accepts ${valid.name} 64-bit Mach-O magic', () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      addTearDown(fixture.dispose);

      final output =
          await ObjcRunnerBuilder.withSeams(
            fixture.toolchain.runner,
            runChecked: (executable, arguments, {workingDirectory}) async {
              if (executable == fixture.toolchain.clang) {
                File(p.join(fixture.objcBuildDir, 'main.o'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('object');
              } else {
                fixture.writeBytes(
                  p.join(fixture.objcBuildDir, 'Runner'),
                  valid.bytes,
                );
              }
            },
          ).build(
            project: fixture.objcProject,
            frameworkPath: fixture.frameworkPath,
            toolchain: fixture.toolchain,
          );

      expect(output, p.join(fixture.objcBuildDir, 'Runner'));
    });

    test('Swift runner accepts ${valid.name} 64-bit Mach-O magic', () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      addTearDown(fixture.dispose);

      final output =
          await SwiftRunnerBuilder.withSeams(
            fixture.toolchain.runner,
            runChecked: (executable, arguments, {workingDirectory}) async {
              fixture.writeBytes(
                p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
                valid.bytes,
              );
            },
          ).build(
            project: fixture.swiftProject,
            frameworkPath: fixture.frameworkPath,
            toolchain: fixture.toolchain,
          );

      expect(output, p.join(fixture.root, 'build', 'xcross-compose', 'Runner'));
    });
  }

  for (final invalid in _invalidMachOOutputs) {
    test('ObjC runner rejects ${invalid.name} Mach-O output', () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      addTearDown(fixture.dispose);

      await expectLater(
        ObjcRunnerBuilder.withSeams(
          fixture.toolchain.runner,
          runChecked: (executable, arguments, {workingDirectory}) async {
            if (executable == fixture.toolchain.clang) {
              File(p.join(fixture.objcBuildDir, 'main.o'))
                ..createSync(recursive: true)
                ..writeAsStringSync('object');
            } else {
              fixture.writeBytes(
                p.join(fixture.objcBuildDir, 'Runner'),
                invalid.bytes,
              );
            }
          },
        ).build(
          project: fixture.objcProject,
          frameworkPath: fixture.frameworkPath,
          toolchain: fixture.toolchain,
        ),
        throwsA(isA<XcrossError>()),
      );
    });

    test('Swift runner rejects ${invalid.name} Mach-O output', () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      addTearDown(fixture.dispose);

      await expectLater(
        SwiftRunnerBuilder.withSeams(
          fixture.toolchain.runner,
          runChecked: (executable, arguments, {workingDirectory}) async {
            fixture.writeBytes(
              p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
              invalid.bytes,
            );
          },
        ).build(
          project: fixture.swiftProject,
          frameworkPath: fixture.frameworkPath,
          toolchain: fixture.toolchain,
        ),
        throwsA(isA<XcrossError>()),
      );
    });
  }

  test(
    'ObjcRunnerBuilder spills oversized clang/ld64.lld arguments via CommandLineSpiller',
    () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      addTearDown(fixture.dispose);
      final calls = <List<String>>[];
      final spiller = WindowsCommandLineSpiller.forFileSystem(
        fileSystem: fixture.target.host.fileSystem,
        paths: fixture.target.host.paths.context,
        threshold: 64,
      );

      await ObjcRunnerBuilder.withSeams(
        fixture.toolchain.runner,
        commandLineSpiller: spiller,
        runChecked: (executable, arguments, {workingDirectory}) async {
          calls.add(arguments);
          if (executable == fixture.toolchain.ld64Lld) {
            fixture.writeMachO(p.join(fixture.objcBuildDir, 'Runner'));
          }
        },
      ).build(
        project: fixture.objcProject,
        frameworkPath: fixture.frameworkPath,
        toolchain: fixture.toolchain,
      );

      expect(calls, hasLength(2));
      for (final callArgs in calls) {
        final rspArg = callArgs.singleWhere((arg) => arg.startsWith('@'));
        final rspFile = File(rspArg.substring(1));
        expect(rspFile.existsSync(), isTrue);
        expect(rspFile.readAsStringSync().trim(), isNotEmpty);
      }
    },
  );

  test(
    'SwiftRunnerBuilder spills oversized swiftc arguments via CommandLineSpiller',
    () async {
      final fixture = ComposeFixture.create(
        session,
        session.fixtureIPhoneTarget,
      )..createSdk();
      addTearDown(fixture.dispose);
      late List<String> swiftArgs;
      final spiller = WindowsCommandLineSpiller.forFileSystem(
        fileSystem: fixture.target.host.fileSystem,
        paths: fixture.target.host.paths.context,
        threshold: 64,
      );

      await SwiftRunnerBuilder.withSeams(
        fixture.toolchain.runner,
        commandLineSpiller: spiller,
        runChecked: (executable, arguments, {workingDirectory}) async {
          swiftArgs = arguments;
          fixture.writeMachO(
            p.join(fixture.root, 'build', 'xcross-compose', 'Runner'),
          );
        },
      ).build(
        project: fixture.swiftProject,
        frameworkPath: fixture.frameworkPath,
        toolchain: fixture.toolchain,
      );

      final rspArg = swiftArgs.singleWhere((arg) => arg.startsWith('@'));
      final rspFile = File(rspArg.substring(1));
      expect(rspFile.existsSync(), isTrue);
      expect(rspFile.readAsStringSync(), contains('-target'));
    },
  );
}

final _validMachOOutputs = <MachOOutput>[
  MachOOutput('little-endian', _machoBytes([0xcf, 0xfa, 0xed, 0xfe])),
  MachOOutput('big-endian', _machoBytes([0xfe, 0xed, 0xfa, 0xcf])),
];

final _invalidMachOOutputs = <MachOOutput>[
  const MachOOutput('empty', []),
  const MachOOutput('4-byte', [0xfe, 0xed, 0xfa, 0xcf]),
  const MachOOutput('truncated-header', [
    0xfe,
    0xed,
    0xfa,
    0xcf,
    0,
    0,
    0,
    12,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    2,
  ]),
  MachOOutput('reversed-32-bit-magic', _machoBytes([0xce, 0xfa, 0xed, 0xfe])),
  const MachOOutput('invalid-magic', [
    0xca,
    0xfe,
    0xba,
    0xbe,
    0,
    0,
    0,
    12,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    2,
    0,
    0,
    0,
    2,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
  ]),
];

List<int> _machoBytes(List<int> magic) => [
  ...magic,
  ...List<int>.filled(28, 0),
];

@internal
final class MachOOutput {
  const MachOOutput(this.name, this.bytes);

  final String name;
  final List<int> bytes;
}

@internal
final class ComposeFixture {
  ComposeFixture._(this.session, this.temp, this.target, this.sdkVersion)
    : root = temp.path,
      frameworkPath = p.join(temp.path, 'Shared.framework');

  factory ComposeFixture.create(
    ComposeTestSession session,
    ComposeTarget<PlatformHostInterface> target, {
    String sdkVersion = '',
  }) => ComposeFixture._(
    session,
    Directory.systemTemp.createTempSync('xcross_runner_builder_test_'),
    target,
    sdkVersion,
  );
  final ComposeTestSession session;

  final Directory temp;
  final ComposeTarget<PlatformHostInterface> target;
  final String sdkVersion;
  final String root;
  final String frameworkPath;

  String get iphoneSdk => p.join(
    root,
    'DarwinSDK',
    'Developer',
    'Platforms',
    '${target.buildPlatform.platformName}.platform',
    'Developer',
    'SDKs',
    '${target.buildPlatform.platformName}$sdkVersion.sdk',
  );
  String get darwinSdkBundle => p.join(root, 'DarwinSDK');
  String get resourceDir => p.join(
    darwinSdkBundle,
    'Developer',
    'Toolchains',
    'XcodeDefault.xctoolchain',
    'usr',
    'lib',
    'swift',
  );
  String get objcBuildDir => target.runnerDirectory(root, 'objc');

  /// Where `_compilerRtIos` looks for `libclang_rt.ios.a`, mirroring the
  /// real `.../XcodeDefault.xctoolchain/usr/lib/clang/<version>/lib/darwin/`
  /// layout under a versioned clang subdirectory.
  String get compilerRtIosPath => p.join(
    darwinSdkBundle,
    'Developer',
    'Toolchains',
    'XcodeDefault.xctoolchain',
    'usr',
    'lib',
    'clang',
    '21',
    'lib',
    'darwin',
    target.compilerRtName,
  );

  ComposeToolchain get toolchain => ComposeToolchain(
    log: session.fixtureLog,
    target: target,
    runner: ProcessRunner(
      log: session.fixtureLog,
      target.host,
      stdinStream: const Stream<List<int>>.empty(),
      stdoutSink: session.stdoutSink,
      stderrSink: session.stderrSink,
    ),
    kotlinHome: p.join(root, 'kotlin'),
    konanCache: p.join(root, 'konan-cache'),
    konancExecutable: p.join(root, 'kotlin', 'bin', 'konanc'),
    javaHome: p.join(root, 'jdk'),
    javaExecutable: p.join(root, 'jdk', 'bin', 'java'),
    gradleExecutable: 'gradle',
    swiftc: p.join(root, 'swiftc'),
    clang: p.join(root, 'clang'),
    ld64Lld: p.join(root, 'ld64.lld'),
    darwinSdkPath: iphoneSdk,
    darwinSdkBundle: darwinSdkBundle,
  );

  KmpProject get objcProject => KmpProject(
    root: root,
    modulePath: p.join(root, 'shared'),
    moduleName: 'shared',
    baseName: 'Shared',
    entryKind: KmpEntryKind.runnableApp,
    bundleId: 'dev.example.shared',
    appName: 'Example',
    entryClass: 'MainViewControllerKt',
    entrySelector: 'MainViewController',
  );

  KmpProject get swiftProject => KmpProject(
    root: root,
    modulePath: p.join(root, 'shared'),
    moduleName: 'shared',
    baseName: 'Shared',
    entryKind: KmpEntryKind.swiftApp,
    bundleId: 'dev.example.shared',
    appName: 'Example',
    swiftAppDir: p.join(root, 'iosApp'),
    swiftSources: [
      p.join(root, 'iosApp', 'App.swift'),
      p.join(root, 'iosApp', 'ContentView.swift'),
    ],
  );

  void createSdk() {
    Directory(p.join(frameworkPath, 'Headers')).createSync(recursive: true);
    File(p.join(frameworkPath, 'Shared')).writeAsStringSync('framework');
    File(
      p.join(frameworkPath, 'Headers', 'Shared.h'),
    ).writeAsStringSync('header');
    Directory(
      p.join(iphoneSdk, 'System', 'Library', 'Frameworks'),
    ).createSync(recursive: true);
    Directory(
      p.join(iphoneSdk, 'System', 'Library', 'SubFrameworks'),
    ).createSync(recursive: true);
    Directory(
      p.join(resourceDir, 'clang', 'include'),
    ).createSync(recursive: true);
    File(
      p.join(resourceDir, 'clang', 'include', 'stdarg.h'),
    ).writeAsStringSync('');
    for (final source in swiftProject.swiftSources) {
      File(source)
        ..createSync(recursive: true)
        ..writeAsStringSync('import SwiftUI');
    }
  }

  void createCompilerRt() {
    Directory(p.dirname(compilerRtIosPath)).createSync(recursive: true);
    File(compilerRtIosPath).writeAsStringSync('fake-compiler-rt');
  }

  void writeMachO(String path) {
    writeBytes(path, _machoBytes([0xfe, 0xed, 0xfa, 0xcf]));
  }

  void writeBytes(String path, List<int> bytes) {
    File(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);
  }

  Future<void> dispose() async {
    if (temp.existsSync()) await temp.delete(recursive: true);
  }
}

@internal
final class ComposeCall {
  const ComposeCall(this.executable, this.arguments, this.workingDirectory);
  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
}
