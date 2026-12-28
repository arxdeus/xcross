// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/compose/build/compose_app_assembler.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

import 'support/compose_platforms.dart';

void main() {
  late ComposeTestSession session;
  setUp(() {
    session = createComposeTestSession();
  });
  tearDown(() => session.dispose());
  test(
    testOn: '!windows',

    'simulator bundle isolates resources plist output and ad-hoc signing',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final deviceApp = fixture.createPreviousApp();
      fixture.createResources(
        'kotlin-multiplatform-resources/aggregated-resources/iosArm64',
        {'composeResources/sample/device.txt': 'device'},
      );
      fixture.createResources(
        'kotlin-multiplatform-resources/aggregated-resources/iosSimulatorArm64',
        {'composeResources/sample/sim.txt': 'simulator'},
      );
      final signed = <String>[];
      final app =
          await ComposeAppAssembler.withSeams(
            session.fixtureSimulatorTarget,
            ProcessRunner(
              log: session.fixtureLog,
              session.fixtureSimulatorTarget.host,
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: session.stdoutSink,
              stderrSink: session.stderrSink,
            ),
            log: session.fixtureLog,
            finishBundle: (path) async {
              expect(File(p.join(path, 'Runner')).existsSync(), isTrue);
              expect(
                File(
                  p.join(
                    path,
                    'compose-resources',
                    'composeResources',
                    'sample',
                    'sim.txt',
                  ),
                ).existsSync(),
                isTrue,
              );
              signed.add(path);
            },
          ).assemble(
            project: fixture.project,
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
            deploymentTarget: '18.2',
          );
      expect(
        app,
        p.join(fixture.root, 'build', 'xcross-ios-simulator', 'Example.app'),
      );
      expect(signed, hasLength(1));
      expect(
        File(p.join(deviceApp, 'Runner')).readAsStringSync(),
        'old-runner',
      );
      expect(
        File(
          p.join(
            app,
            'compose-resources',
            'composeResources',
            'sample',
            'device.txt',
          ),
        ).existsSync(),
        isFalse,
      );
      final plist =
          PropertyListSerialization.propertyListWithString(
                File(p.join(app, 'Info.plist')).readAsStringSync(),
              )
              as Map;
      expect(plist['CFBundleSupportedPlatforms'], ['iPhoneSimulator']);
      expect(plist['MinimumOSVersion'], '18.2');
      expect(plist['DTPlatformName'], 'iphonesimulator');
      expect(plist['DTSDKName'], startsWith('iphonesimulator'));
      expect(
        File(p.join(app, 'embedded.mobileprovision')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    testOn: '!windows',

    'failed simulator signing preserves previous simulator bundle',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final previous =
          File(
              p.join(
                fixture.root,
                'build',
                'xcross-ios-simulator',
                'Example.app',
                'Runner',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('old');
      await expectLater(
        ComposeAppAssembler.withSeams(
          session.fixtureSimulatorTarget,
          ProcessRunner(
            log: session.fixtureLog,
            session.fixtureSimulatorTarget.host,
            stdinStream: const Stream<List<int>>.empty(),
            stdoutSink: session.stdoutSink,
            stderrSink: session.stderrSink,
          ),
          log: session.fixtureLog,
          finishBundle: (_) async => throw StateError('signing failed'),
        ).assemble(
          project: fixture.project,
          runnerPath: fixture.runnerPath,
          frameworkPath: fixture.frameworkPath,
        ),
        throwsStateError,
      );
      expect(previous.readAsStringSync(), 'old');
    },
  );

  test(
    testOn: '!windows',
    'assembles clean app bundle with runner plist framework and executable bits',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      final stale = Directory(
        p.join(fixture.root, 'build', 'xcross-ios', 'Example.app'),
      )..createSync(recursive: true);
      File(p.join(stale.path, 'stale.txt')).writeAsStringSync('stale');
      addTearDown(fixture.dispose);

      final appPath =
          await ComposeAppAssembler(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.project,
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
          );

      expect(
        appPath,
        p.join(fixture.root, 'build', 'xcross-ios', 'Example.app'),
      );
      expect(File(p.join(appPath, 'stale.txt')).existsSync(), isFalse);
      expect(File(p.join(appPath, 'Runner')).readAsStringSync(), 'runner');
      expect(
        File(
          p.join(appPath, 'Frameworks', 'Shared.framework', 'Shared'),
        ).readAsStringSync(),
        'framework',
      );
      expect(
        File(
          p.join(
            appPath,
            'Frameworks',
            'Shared.framework',
            'Headers',
            'Shared.h',
          ),
        ).readAsStringSync(),
        'header',
      );
      expect(
        File(
          p.join(appPath, 'Frameworks', 'Shared.framework', 'link'),
        ).existsSync(),
        isFalse,
      );
      final plist =
          PropertyListSerialization.propertyListWithString(
                File(p.join(appPath, 'Info.plist')).readAsStringSync(),
              )
              as Map;
      expect(plist['CFBundleExecutable'], 'Runner');
      if (!Platform.isWindows) {
        expect(
          FileStat.statSync(p.join(appPath, 'Runner')).mode & 0x49,
          isNonZero,
        );
        expect(
          FileStat.statSync(
                p.join(appPath, 'Frameworks', 'Shared.framework', 'Shared'),
              ).mode &
              0x49,
          isNonZero,
        );
      }
    },
  );

  test(
    testOn: '!windows',
    'static framework is linked in, not embedded in the bundle',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);

      final appPath =
          await ComposeAppAssembler.withSeams(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.staticProject,
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
          );

      expect(File(p.join(appPath, 'Runner')).existsSync(), isTrue);
      expect(File(p.join(appPath, 'Info.plist')).existsSync(), isTrue);
      // A static framework's code is inside Runner; copying the archive in would
      // ship hundreds of megabytes of dead weight and break the signing layout.
      expect(Directory(p.join(appPath, 'Frameworks')).existsSync(), isFalse);
    },
  );

  test(
    'pod staging reports case-insensitive collisions as XcrossError',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final resource = File(p.join(fixture.root, 'pod', 'RUNNER'))
        ..createSync(recursive: true)
        ..writeAsStringSync('pod');
      final link = HostPackageLink.withPods(
        swiftPm: null,
        deploymentTarget: '16.0',
        pods: const PodProducts(libraries: [], modulesDir: '/pods/modules'),
        assets: (
          bundles: [],
          resources: [
            SwiftPmBundleResource(source: resource.path, relative: 'RUNNER'),
          ],
        ),
      );
      await expectLater(
        ComposeAppAssembler.withSeams(
          session.fixtureIPhoneTarget,
          session.fixtureRunner,
          log: session.fixtureLog,
        ).assemble(
          project: fixture.staticProject,
          runnerPath: fixture.runnerPath,
          frameworkPath: fixture.frameworkPath,
          packages: link,
        ),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            'CocoaPods resource collision: RUNNER',
          ),
        ),
      );
    },
    testOn: '!windows',
  );

  test(
    'pods-only host links native products and stages loose and bundled resources',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final loose = File(p.join(fixture.root, 'loose.json'))
        ..writeAsStringSync('loose');
      final bundle = p.join(fixture.root, 'LocalKit.bundle');
      File(p.join(bundle, 'data.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('bundled');
      final vendor = p.join(fixture.root, 'Vendor.framework');
      File(p.join(vendor, 'Vendor'))
        ..createSync(recursive: true)
        ..writeAsStringSync('binary');
      final dylib = File(p.join(fixture.root, 'libExtra.dylib'))
        ..writeAsStringSync('extra');
      final link = HostPackageLink.withPods(
        swiftPm: null,
        deploymentTarget: '16.0',
        pods: PodProducts(
          embedFrameworks: [vendor, dylib.path],
          libraries: ['/pods/libLocalKit.a'],
          modulesDir: '/pods/modules',
          modules: {'Local-Kit': 'LocalKit'},
          moduleMaps: ['/pods/Kit.modulemap'],
          headerPaths: ['/pods/include'],
          frameworkPaths: ['/pods/frameworks'],
        ),
        assets: (
          bundles: [SwiftPmResourceBundle(bundlePath: bundle)],
          resources: [
            SwiftPmBundleResource(source: loose.path, relative: 'loose.json'),
          ],
        ),
      );
      expect(link.modules, {'LocalKit'});
      expect(link.swiftcArguments, [
        '-Xcc',
        '-fmodule-map-file=/pods/Kit.modulemap',
        '-F',
        '/pods/frameworks',
        '-I',
        '/pods/modules',
        '-Xcc',
        '-I/pods/include',
        '-Xlinker',
        '/pods/libLocalKit.a',
      ]);
      final app =
          await ComposeAppAssembler.withSeams(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.staticProject,
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
            packages: link,
          );
      expect(
        File(
          p.join(app, 'Frameworks', 'Vendor.framework', 'Vendor'),
        ).readAsStringSync(),
        'binary',
      );
      expect(
        File(p.join(app, 'Frameworks', 'libExtra.dylib')).readAsStringSync(),
        'extra',
      );
      expect(File(p.join(app, 'loose.json')).readAsStringSync(), 'loose');
      expect(
        File(p.join(app, 'LocalKit.bundle', 'data.json')).readAsStringSync(),
        'bundled',
      );
    },
    testOn: '!windows',
  );

  test(
    testOn: '!windows',
    'embeds Swift package products even when the KMP framework is static',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final debug = p.join(fixture.root, 'swiftpm', 'debug');
      final dylib = File(p.join(debug, 'libAppPackageDependencies.dylib'))
        ..createSync(recursive: true)
        ..writeAsStringSync('dylib');
      final binary = p.join(debug, 'Tiny.framework');
      File(p.join(binary, 'Tiny'))
        ..createSync(recursive: true)
        ..writeAsStringSync('tiny');
      File(p.join(binary, 'Headers', 'Tiny.h'))
        ..createSync(recursive: true)
        ..writeAsStringSync('h');
      Directory(p.join(binary, 'Modules')).createSync();
      final bundle = p.join(debug, 'LocalPkg_LocalPkg.bundle');
      File(p.join(bundle, 'greeting.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');
      final link = HostPackageLink(
        productName: 'AppPackageDependencies',
        libraryPath: dylib.path,
        modulesDir: null,
        moduleMapFiles: const [],
        frameworkSearchPaths: [debug],
        build: SwiftPmBuildResult(
          libraryPath: dylib.path,
          dylibPaths: [dylib.path],
          modulesDir: null,
          dynamicProducts: [
            SwiftPmDynamicProduct(
              libraryPath: dylib.path,
              packageIdentity: null,
            ),
          ],
          frameworkPaths: [binary],
          resourceBundlePaths: [bundle],
          resourceBundles: [SwiftPmResourceBundle(bundlePath: bundle)],
        ),
      );

      final appPath =
          await ComposeAppAssembler.withSeams(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.staticProject,
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
            packages: link,
          );

      final product = p.join(
        appPath,
        'Frameworks',
        'AppPackageDependencies.framework',
      );
      expect(
        File(p.join(product, 'AppPackageDependencies')).readAsStringSync(),
        'dylib',
      );
      final plist =
          PropertyListSerialization.propertyListWithString(
                File(p.join(product, 'Info.plist')).readAsStringSync(),
              )
              as Map;
      expect(plist['CFBundlePackageType'], 'FMWK');
      expect(plist['CFBundleExecutable'], 'AppPackageDependencies');
      expect(plist['MinimumOSVersion'], '15.0');
      expect(plist['CFBundleSupportedPlatforms'], ['iPhoneOS']);
      expect(plist['DTPlatformName'], 'iphoneos');
      // Binary frameworks ship without headers and modules, as Xcode does.
      final tiny = p.join(appPath, 'Frameworks', 'Tiny.framework');
      expect(File(p.join(tiny, 'Tiny')).existsSync(), isTrue);
      expect(Directory(p.join(tiny, 'Headers')).existsSync(), isFalse);
      expect(Directory(p.join(tiny, 'Modules')).existsSync(), isFalse);
      // Resource bundles sit in the app root, where Bundle.module looks.
      final staged = p.join(appPath, 'LocalPkg_LocalPkg.bundle');
      expect(File(p.join(staged, 'greeting.json')).existsSync(), isTrue);
      expect(File(p.join(staged, 'Info.plist')).existsSync(), isTrue);
      // The static KMP framework is still not embedded.
      expect(
        Directory(
          p.join(appPath, 'Frameworks', 'Shared.framework'),
        ).existsSync(),
        isFalse,
      );
    },
  );

  test('rejects missing runner and framework inputs', () async {
    final fixture = ComposeFixture.create()..createInputs();
    addTearDown(fixture.dispose);

    await expectLater(
      ComposeAppAssembler(
        session.fixtureIPhoneTarget,
        session.fixtureRunner,
        log: session.fixtureLog,
      ).assemble(
        project: fixture.project,
        runnerPath: p.join(fixture.root, 'missing-runner'),
        frameworkPath: fixture.frameworkPath,
      ),
      throwsA(isA<XcrossError>()),
    );
    await expectLater(
      ComposeAppAssembler(
        session.fixtureIPhoneTarget,
        session.fixtureRunner,
        log: session.fixtureLog,
      ).assemble(
        project: fixture.project,
        runnerPath: fixture.runnerPath,
        frameworkPath: p.join(fixture.root, 'Missing.framework'),
      ),
      throwsA(isA<XcrossError>()),
    );
  });

  test(
    testOn: '!windows',

    'preserves prior app and cleans staging debris when framework copy fails',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      final previousApp = fixture.createPreviousApp();
      addTearDown(fixture.dispose);

      await expectLater(
        ComposeAppAssembler.withSeams(
          session.fixtureIPhoneTarget,
          session.fixtureRunner,
          log: session.fixtureLog,
          copyDirectory: (source, destination) {
            throw const FileSystemException('copy failed');
          },
        ).assemble(
          project: fixture.project,
          runnerPath: fixture.runnerPath,
          frameworkPath: fixture.frameworkPath,
        ),
        throwsA(isA<FileSystemException>()),
      );

      expect(
        File(p.join(previousApp, 'Runner')).readAsStringSync(),
        'old-runner',
      );
      expect(
        File(p.join(previousApp, 'Info.plist')).readAsStringSync(),
        'old-plist',
      );
      expect(
        Directory(
          p.dirname(previousApp),
        ).listSync(followLinks: false).map((entity) => p.basename(entity.path)),
        everyElement(isNot(anyOf(contains('.staging'), contains('.backup')))),
      );
    },
  );

  test(
    testOn: '!windows',
    'successful assembly replaces stale output through staging',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      final previousApp = fixture.createPreviousApp();
      addTearDown(fixture.dispose);

      final appPath =
          await ComposeAppAssembler.withSeams(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.project,
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
          );

      expect(appPath, previousApp);
      expect(File(p.join(appPath, 'Runner')).readAsStringSync(), 'runner');
      expect(
        File(p.join(appPath, 'Info.plist')).readAsStringSync(),
        isNot('old-plist'),
      );
      expect(File(p.join(appPath, 'old-only.txt')).existsSync(), isFalse);
      expect(
        Directory(
          p.dirname(appPath),
        ).listSync(followLinks: false).map((entity) => p.basename(entity.path)),
        everyElement(isNot(anyOf(contains('.staging'), contains('.backup')))),
      );
    },
  );

  test(
    testOn: '!windows',

    'install rename failure restores previous app and removes backup container',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      final previousApp = fixture.createPreviousApp();
      var failedInstall = false;
      addTearDown(fixture.dispose);

      await expectLater(
        ComposeAppAssembler.withSeams(
          session.fixtureIPhoneTarget,
          session.fixtureRunner,
          log: session.fixtureLog,
          renameDirectory: (source, newPath) {
            if (!failedInstall &&
                newPath == previousApp &&
                source.path != previousApp) {
              failedInstall = true;
              throw const FileSystemException('install failed');
            }
            return source.rename(newPath);
          },
        ).assemble(
          project: fixture.project,
          runnerPath: fixture.runnerPath,
          frameworkPath: fixture.frameworkPath,
        ),
        throwsA(isA<FileSystemException>()),
      );

      expect(failedInstall, isTrue);
      expect(
        File(p.join(previousApp, 'Runner')).readAsStringSync(),
        'old-runner',
      );
      expect(
        fixture.outputDirNames(),
        everyElement(isNot(contains('.backup'))),
      );
      expect(
        fixture.outputDirNames(),
        everyElement(isNot(contains('.staging'))),
      );
    },
  );

  test(
    testOn: '!windows',

    'restore failure preserves backup container and reports its path',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      final previousApp = fixture.createPreviousApp();
      var installFailed = false;
      addTearDown(fixture.dispose);

      await expectLater(
        ComposeAppAssembler.withSeams(
          session.fixtureIPhoneTarget,
          session.fixtureRunner,
          log: session.fixtureLog,
          renameDirectory: (source, newPath) {
            if (newPath == previousApp && source.path != previousApp) {
              if (!installFailed) {
                installFailed = true;
                throw const FileSystemException('install failed');
              }
              throw const FileSystemException('restore failed');
            }
            return source.rename(newPath);
          },
        ).assemble(
          project: fixture.project,
          runnerPath: fixture.runnerPath,
          frameworkPath: fixture.frameworkPath,
        ),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.toString(),
            'message',
            allOf(contains('restore failed'), contains('.backup')),
          ),
        ),
      );

      final backups = fixture.outputDirNames().where(
        (name) => name.contains('.backup'),
      );
      expect(backups, hasLength(1));
      final backupContainer = p.join(fixture.outputDir, backups.single);
      expect(
        File(
          p.join(backupContainer, 'Example.app', 'Runner'),
        ).readAsStringSync(),
        'old-runner',
      );
      expect(
        fixture.outputDirNames(),
        everyElement(isNot(contains('.staging'))),
      );
    },
  );

  test(
    testOn: '!windows',
    "copies the built target's Compose resources into the bundle",
    () async {
      final fixture = ComposeFixture.create();
      // The framework path names the target, and only that target's resources are
      // staged — the simulator's set would be dead weight in a device bundle.
      final deviceFramework = fixture.frameworkPathFor('iosArm64');
      fixture.createInputsAt(deviceFramework);
      fixture.createResources(
        'kotlin-multiplatform-resources/aggregated-resources/iosArm64/'
        'composeResources',
        {'com.example.app.resources/font/worksans_regular.ttf': 'device-font'},
      );
      fixture.createResources(
        'kotlin-multiplatform-resources/aggregated-resources/'
        'iosSimulatorArm64/composeResources',
        {'com.example.app.resources/font/worksans_regular.ttf': 'sim-font'},
      );
      addTearDown(fixture.dispose);

      final appPath =
          await ComposeAppAssembler.withSeams(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.project,
            runnerPath: fixture.runnerPath,
            frameworkPath: deviceFramework,
          );

      // Compose reads resources from the main bundle; without this directory the
      // first composition that loads a font throws MissingResourceException.
      expect(
        File(
          p.join(
            appPath,
            'compose-resources',
            'composeResources',
            'com.example.app.resources',
            'font',
            'worksans_regular.ttf',
          ),
        ).readAsStringSync(),
        'device-font',
      );
    },
  );

  test(
    testOn: '!windows',

    "prefers aggregated resources over the module's processed ones",
    () async {
      final fixture = ComposeFixture.create();
      final deviceFramework = fixture.frameworkPathFor('iosArm64');
      fixture.createInputsAt(deviceFramework);
      fixture.createResources(
        'kotlin-multiplatform-resources/aggregated-resources/iosArm64/'
        'composeResources',
        {
          'com.example.app.resources/font/worksans_regular.ttf': 'aggregated',
          // Contributed by a dependency, so only the aggregated tree has it.
          'io.coil_kt.coil3.coil_compose_core.generated.resources/coil.txt':
              'coil',
        },
      );
      fixture.createResources(
        'processedResources/iosArm64/main/composeResources',
        {'com.example.app.resources/font/worksans_regular.ttf': 'processed'},
      );
      addTearDown(fixture.dispose);

      final appPath =
          await ComposeAppAssembler.withSeams(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.project,
            runnerPath: fixture.runnerPath,
            frameworkPath: deviceFramework,
          );

      expect(
        File(
          p.join(
            appPath,
            'compose-resources',
            'composeResources',
            'com.example.app.resources',
            'font',
            'worksans_regular.ttf',
          ),
        ).readAsStringSync(),
        'aggregated',
      );
      expect(
        File(
          p.join(
            appPath,
            'compose-resources',
            'composeResources',
            'io.coil_kt.coil3.coil_compose_core.generated.resources',
            'coil.txt',
          ),
        ).existsSync(),
        isTrue,
      );
    },
  );

  test(
    testOn: '!windows',

    'adds no compose-resources directory to a project without them',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);

      final appPath =
          await ComposeAppAssembler.withSeams(
            session.fixtureIPhoneTarget,
            session.fixtureRunner,
            log: session.fixtureLog,
          ).assemble(
            project: fixture.project,
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
          );

      expect(
        Directory(p.join(appPath, 'compose-resources')).existsSync(),
        isFalse,
      );
    },
  );

  // Staging nothing is correct for a project with no resources and wrong for a
  // project whose resources were simply not found: that bundle throws
  // MissingResourceException on the first resource it reads, with nothing in
  // the build log pointing back here. `Log` writes to the process's own stderr,
  // so the warning is observed by running the assembler in a child process.
  test(
    testOn: '!windows',
    'warns when resources exist but their layout is unrecognised',
    () async {
      final fixture = ComposeFixture.create();
      final framework = fixture.frameworkPathFor('iosArm64');
      fixture.createInputsAt(framework);
      fixture.createResources('some-unknown-layout/composeResources', {
        'pkg/font.ttf': 'font',
      });
      addTearDown(fixture.dispose);

      final script = File(p.join(fixture.root, 'assemble.dart'))
        ..writeAsStringSync('''
import 'dart:io';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:xcross/src/host/linux/compose/linux_compose_host.dart';
import 'package:xcross/src/shared/compose/build/compose_app_assembler.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/target/iphone/compose/iphone_compose_target.dart';

Future<void> main() async {
  final host = LinuxHost(architecture: 'x64');
  final target = IPhoneComposeTarget(IPhoneTarget(host), LinuxComposeHost(host));
  final log = Log(output: StreamLogOutput(stdout: stdout, stderr: stderr, supportsAnsi: false, terminalColumns: () => 80));
  await ComposeAppAssembler(target, ProcessRunner(host, log: log, stdinStream: const Stream<List<int>>.empty(), stdoutSink: stdout, stderrSink: stderr), log: log).assemble(
    project: KmpProject(
      root: r'${fixture.root}',
      modulePath: r'${p.join(fixture.root, 'shared')}',
      moduleName: 'shared',
      baseName: 'Shared',
      entryKind: KmpEntryKind.swiftApp,
      bundleId: 'dev.example.shared',
      appName: 'Example',
    ),
    runnerPath: r'${fixture.runnerPath}',
    frameworkPath: r'$framework',
  );
}
''');
      final result = await Process.run(Platform.resolvedExecutable, [
        '--packages=${_packageConfig()}',
        script.path,
      ]);

      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(result.stderr, contains('MissingResourceException'));
      expect(
        Directory(
          p.join(fixture.outputDir, 'Example.app', 'compose-resources'),
        ).existsSync(),
        isFalse,
        reason: 'the layout was not recognised, so nothing could be staged',
      );
    },
  );

  test(
    testOn: '!windows',
    'copies the swiftui app target bundle resources',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final iosApp = p.join(fixture.root, 'iosApp');
      _writeSwiftUiProject(iosApp);
      final app =
          await ComposeAppAssembler.withSeams(
            session.fixtureSimulatorTarget,
            ProcessRunner(
              log: session.fixtureLog,
              session.fixtureSimulatorTarget.host,
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: session.stdoutSink,
              stderrSink: session.stderrSink,
            ),
            log: session.fixtureLog,
            finishBundle: (_) async {},
          ).assemble(
            project: KmpProject(
              root: fixture.root,
              modulePath: p.join(fixture.root, 'shared'),
              moduleName: 'shared',
              baseName: 'Shared',
              entryKind: KmpEntryKind.swiftApp,
              bundleId: 'dev.example.shared',
              appName: 'Example',
              iosAppDir: iosApp,
            ),
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
          );
      expect(File(p.join(app, 'Inter.ttf')).readAsStringSync(), 'font');
      expect(File(p.join(app, 'anim.json')).existsSync(), isTrue);
      expect(
        File(p.join(app, 'en.lproj', 'Localizable.strings')).existsSync(),
        isTrue,
      );
      expect(File(p.join(app, 'Preview.json')).existsSync(), isFalse);
      expect(File(p.join(app, 'Missing.wav')).existsSync(), isFalse);
      expect(
        File(p.join(app, 'Info.plist')).readAsStringSync(),
        contains('CFBundleIdentifier'),
      );
    },
  );

  test(
    testOn: '!windows',
    'relocates resources outside hidden dirs and drops a skipped launch storyboard',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final iosApp = p.join(fixture.root, 'iosApp');
      _writeSwiftUiProject(iosApp, extras: true);
      final app =
          await ComposeAppAssembler.withSeams(
            session.fixtureSimulatorTarget,
            ProcessRunner(
              log: session.fixtureLog,
              session.fixtureSimulatorTarget.host,
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: session.stdoutSink,
              stderrSink: session.stderrSink,
            ),
            log: session.fixtureLog,
            finishBundle: (_) async {},
          ).assemble(
            project: KmpProject(
              root: fixture.root,
              modulePath: p.join(fixture.root, 'shared'),
              moduleName: 'shared',
              baseName: 'Shared',
              entryKind: KmpEntryKind.swiftApp,
              bundleId: 'dev.example.shared',
              appName: 'Example',
              iosAppDir: iosApp,
            ),
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
          );
      expect(File(p.join(app, 'moved.json')).readAsStringSync(), 'moved');
      final plist = File(p.join(app, 'Info.plist')).readAsStringSync();
      expect(plist, isNot(contains('UILaunchStoryboardName')));
      expect(plist, contains('UILaunchScreen'));
    },
  );

  test(
    testOn: '!windows',
    'compiles a simple launch storyboard and keeps UILaunchStoryboardName',
    () async {
      final fixture = ComposeFixture.create()..createInputs();
      addTearDown(fixture.dispose);
      final iosApp = p.join(fixture.root, 'iosApp');
      _writeSwiftUiProject(
        iosApp,
        extras: true,
        launchStoryboard: _simpleLaunchStoryboard,
      );
      final app =
          await ComposeAppAssembler.withSeams(
            session.fixtureSimulatorTarget,
            ProcessRunner(
              log: session.fixtureLog,
              session.fixtureSimulatorTarget.host,
              stdinStream: const Stream<List<int>>.empty(),
              stdoutSink: session.stdoutSink,
              stderrSink: session.stderrSink,
            ),
            log: session.fixtureLog,
            finishBundle: (_) async {},
          ).assemble(
            project: KmpProject(
              root: fixture.root,
              modulePath: p.join(fixture.root, 'shared'),
              moduleName: 'shared',
              baseName: 'Shared',
              entryKind: KmpEntryKind.swiftApp,
              bundleId: 'dev.example.shared',
              appName: 'Example',
              iosAppDir: iosApp,
            ),
            runnerPath: fixture.runnerPath,
            frameworkPath: fixture.frameworkPath,
          );
      final plist = File(p.join(app, 'Info.plist')).readAsStringSync();
      expect(plist, contains('UILaunchStoryboardName'));
      expect(
        Directory(p.join(app, 'LaunchScreen.storyboardc')).existsSync(),
        isTrue,
      );
    },
  );
}

const _simpleLaunchStoryboard = '''
<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<document initialViewController="01J-lp-oVM">
<scenes><scene sceneID="EHf-IW-A2E"><objects>
<viewController id="01J-lp-oVM">
<view key="view" contentMode="scaleToFill" id="Ze5-6b-2t3">
<subviews>
<imageView contentMode="center" image="LaunchImage" id="YRO-k0-Ey4"/>
</subviews>
<color key="backgroundColor" red="1" green="1" blue="1" alpha="1" colorSpace="custom" customColorSpace="sRGB"/>
<constraints>
<constraint firstItem="YRO-k0-Ey4" firstAttribute="centerX" secondItem="Ze5-6b-2t3" secondAttribute="centerX" id="1a2-6s-vTC"/>
<constraint firstItem="YRO-k0-Ey4" firstAttribute="centerY" secondItem="Ze5-6b-2t3" secondAttribute="centerY" id="4X2-HB-R7a"/>
</constraints>
</view>
</viewController>
</objects></scene></scenes>
<resources><image name="LaunchImage" width="168" height="185"/></resources>
</document>
''';

void _writeSwiftUiProject(
  String iosApp, {
  bool extras = false,
  String launchStoryboard = '<document/>',
}) {
  void file(String path, String contents) => File(p.join(iosApp, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(contents);
  file('iosApp/Fonts/Inter.ttf', 'font');
  file('iosApp/anim.json', '{}');
  file('iosApp/en.lproj/Localizable.strings', 'en');
  file(
    'iosApp/Info.plist',
    '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
        '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0"><dict>'
        '${extras ? '<key>UILaunchStoryboardName</key><string>LaunchScreen</string>' : ''}'
        '</dict></plist>',
  );
  if (extras) {
    file('iosApp/Sub/moved.json', 'moved');
    file('.build/stale/moved.json', 'stale');
    file('iosApp/LaunchScreen.storyboard', launchStoryboard);
  }
  file('iosApp/Preview Content/Preview.json', 'preview');
  file('iosApp.xcodeproj/project.pbxproj', r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    F1 = {isa = PBXFileReference; path = Inter.ttf; sourceTree = "<group>"; };
    F2 = {isa = PBXFileReference; path = anim.json; sourceTree = "<group>"; };
    F3 = {isa = PBXFileReference; path = Missing.wav; sourceTree = "<group>"; };
    F4 = {isa = PBXFileReference; path = Info.plist; sourceTree = "<group>"; };
    F5 = {isa = PBXFileReference; path = Preview.json; sourceTree = "<group>"; };
    F7 = {isa = PBXFileReference; path = moved.json; sourceTree = "<group>"; };
    F8 = {isa = PBXFileReference; path = LaunchScreen.storyboard; sourceTree = "<group>"; };
    B7 = {isa = PBXBuildFile; fileRef = F7; };
    B8 = {isa = PBXBuildFile; fileRef = F8; };
    F6 = {isa = PBXFileReference; name = en; path = en.lproj/Localizable.strings; sourceTree = "<group>"; };
    V1 = {isa = PBXVariantGroup; children = (F6); name = Localizable.strings; sourceTree = "<group>"; };
    B1 = {isa = PBXBuildFile; fileRef = F1; };
    B2 = {isa = PBXBuildFile; fileRef = F2; };
    B3 = {isa = PBXBuildFile; fileRef = F3; };
    B4 = {isa = PBXBuildFile; fileRef = F4; };
    B5 = {isa = PBXBuildFile; fileRef = F5; };
    B6 = {isa = PBXBuildFile; fileRef = V1; };
    GF = {isa = PBXGroup; children = (F1); path = Fonts; sourceTree = "<group>"; };
    GP = {isa = PBXGroup; children = (F5); path = "Preview Content"; sourceTree = "<group>"; };
    GA = {isa = PBXGroup; children = (GF, F2, F3, F4, GP, V1, F7, F8); path = iosApp; sourceTree = "<group>"; };
    G0 = {isa = PBXGroup; children = (GA); sourceTree = "<group>"; };
    R1 = {isa = PBXResourcesBuildPhase; files = (B1, B2, B3, B4, B5, B6, B7, B8); };
    C1 = {isa = XCBuildConfiguration; buildSettings = {INFOPLIST_FILE = iosApp/Info.plist; DEVELOPMENT_ASSET_PATHS = "\"iosApp/Preview Content\""; }; name = Debug; };
    L1 = {isa = XCConfigurationList; buildConfigurations = (C1); };
    T1 = {isa = PBXNativeTarget; buildConfigurationList = L1; buildPhases = (R1); name = iosApp; productType = "com.apple.product-type.application"; };
    P1 = {isa = PBXProject; mainGroup = G0; targets = (T1); };
  };
  rootObject = P1;
}
''');
}

/// The workspace package config, so a child process can resolve `package:xcross`.
String _packageConfig() {
  var directory = Directory.current;
  while (true) {
    final candidate = File(
      p.join(directory.path, '.dart_tool', 'package_config.json'),
    );
    if (candidate.existsSync()) return candidate.path;
    final parent = directory.parent;
    if (parent.path == directory.path) {
      throw StateError('no .dart_tool/package_config.json above $directory');
    }
    directory = parent;
  }
}

@internal
final class ComposeFixture {
  ComposeFixture._(this.temp)
    : root = temp.path,
      runnerPath = p.join(temp.path, 'runner', 'Runner'),
      frameworkPath = p.join(temp.path, 'Shared.framework');

  factory ComposeFixture.create() => ComposeFixture._(
    Directory.systemTemp.createTempSync('xcross_app_assembler_test_'),
  );

  final Directory temp;
  final String root;
  final String runnerPath;
  final String frameworkPath;

  String get outputDir => p.join(root, 'build', 'xcross-ios');

  KmpProject get staticProject => KmpProject(
    root: root,
    modulePath: p.join(root, 'shared'),
    moduleName: 'shared',
    baseName: 'Shared',
    entryKind: KmpEntryKind.swiftApp,
    isStaticFramework: true,
    bundleId: 'dev.example.shared',
    appName: 'Example',
  );

  KmpProject get project => KmpProject(
    root: root,
    modulePath: p.join(root, 'shared'),
    moduleName: 'shared',
    baseName: 'Shared',
    entryKind: KmpEntryKind.swiftApp,
    bundleId: 'dev.example.shared',
    appName: 'Example',
  );

  void createInputs() => createInputsAt(frameworkPath);

  void createInputsAt(String path) {
    File(runnerPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('runner');
    Directory(p.join(path, 'Headers')).createSync(recursive: true);
    File(p.join(path, 'Shared')).writeAsStringSync('framework');
    File(p.join(path, 'Headers', 'Shared.h')).writeAsStringSync('header');
    if (!Platform.isWindows) {
      Link(p.join(path, 'link')).createSync(p.join(path, 'Shared'));
    }
  }

  /// A framework path in the layout Gradle produces, e.g.
  /// `<root>/shared/build/bin/iosArm64/debugFramework/Shared.framework`.
  String frameworkPathFor(String target) => p.join(
    root,
    'shared',
    'build',
    'bin',
    target,
    'debugFramework',
    'Shared.framework',
  );

  /// Writes resource files under the module's build directory, at [relative].
  void createResources(String relative, Map<String, String> files) {
    for (final entry in files.entries) {
      final file = File(p.join(root, 'shared', 'build', relative, entry.key));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
    }
  }

  String createPreviousApp() {
    final appPath = p.join(outputDir, 'Example.app');
    Directory(appPath).createSync(recursive: true);
    File(p.join(appPath, 'Runner')).writeAsStringSync('old-runner');
    File(p.join(appPath, 'Info.plist')).writeAsStringSync('old-plist');
    File(p.join(appPath, 'old-only.txt')).writeAsStringSync('old');
    return appPath;
  }

  Iterable<String> outputDirNames() => Directory(
    outputDir,
  ).listSync(followLinks: false).map((entity) => p.basename(entity.path));

  Future<void> dispose() async {
    if (temp.existsSync()) await temp.delete(recursive: true);
  }
}
