// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/linux/compose/linux_compose_host.dart';
import 'package:xcross/src/shared/compose/compose_host.dart';
import 'package:xcross/src/shared/compose/compose_install_effects.dart';
import 'package:xcross/src/shared/compose/compose_process_contracts.dart';
import 'package:xcross/src/shared/compose/compose_setup_options.dart'
    as compose;
import 'package:xcross/src/shared/compose/compose_setup_options.dart';
import 'package:xcross/src/shared/compose/toolchain/archive_extractor.dart'
    as compose;
import 'package:xcross/src/shared/compose/toolchain/archive_extractor.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain.dart'
    as compose;
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_installer.dart'
    as compose;
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_installer.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_resolver.dart'
    as compose;
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_resolver.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';

import 'support/compose_platforms.dart';

void main() {
  late ComposeTestSession session;
  setUp(() {
    session = createComposeTestSession();
  });
  tearDown(() => session.dispose());
  test(
    testOn: '!windows',

    'configured SDK repositories stay independent from the absent default',
    () async {
      final root = Directory.systemTemp.createTempSync('compose-selected-sdk-');
      addTearDown(() => root.deleteSync(recursive: true));
      final selectedHost = LinuxHost(
        architecture: 'x64',
        environment: {'HOME': root.path},
      );
      final selectedTarget = fixtureIPhoneTargetFor(
        LinuxComposeHost(selectedHost),
      );
      final repositories = <DarwinSdkRepository<PlatformHostInterface>>[];
      for (final name in ['first', 'second']) {
        final bundle = p.join(root.path, name);
        for (final metadata in [
          'info.json',
          'swift-sdk.json',
          'toolset.json',
        ]) {
          File(p.join(bundle, metadata))
            ..createSync(recursive: true)
            ..writeAsStringSync('{}');
        }
        Directory(
          p.join(
            bundle,
            'Developer',
            'Platforms',
            'iPhoneOS.platform',
            'Developer',
            'SDKs',
            'iPhoneOS.sdk',
            'System',
            'Library',
            'Frameworks',
          ),
        ).createSync(recursive: true);
        for (final layout in [
          p.join(
            'Developer',
            'Toolchains',
            'XcodeDefault.xctoolchain',
            'usr',
            'lib',
            'swift',
            'iphoneos',
            'layouts-arm64.yaml',
          ),
          p.join(
            'Developer',
            'Runtimes',
            'XcodeDefault.xctoolchain',
            'usr',
            'bin',
            'layouts-arm64.yaml',
          ),
        ]) {
          File(p.join(bundle, layout))
            ..createSync(recursive: true)
            ..writeAsStringSync('layout');
        }
        repositories.add(
          DarwinSdkRepository(
            selectedHost,
            log: session.fixtureLog,
            installBundle: bundle,
          ),
        );
      }
      final defaultRepository = DarwinSdkRepository(
        selectedHost,
        log: session.fixtureLog,
      );
      expect(defaultRepository.current(), isNull);
      for (final repository in repositories) {
        final resolver = ComposeToolchainResolver.withSeams(
          selectedTarget,
          runner: ProcessRunner(
            selectedHost,
            log: session.fixtureLog,
            stdinStream: const Stream<List<int>>.empty(),
            stdoutSink: session.stdoutSink,
            stderrSink: session.stderrSink,
          ),
          log: session.fixtureLog,
          downloader: session.fixtureDownloader,
          sdkRepository: repository,
          cacheRoot: p.join(root.path, 'konan'),
          which: (name, {environment, extraDirectories = const []}) async =>
              '/fixture/$name',
          run: (executable, arguments, {workingDirectory, environment}) async =>
              const ComposeProcessResult(
                0,
                '',
                'os.arch = amd64\nopenjdk version "21.0.2"',
              ),
          resolveLd64Lld: (_) async => '/fixture/ld64.lld',
        );
        final problems = await resolver.problems(
          environment: {'HOME': root.path, 'JAVA_HOME': '/fixture/jdk'},
          projectRoot: root.path,
        );
        expect(
          problems.where(
            (problem) =>
                problem.contains('Darwin SDK') ||
                problem.contains('iphoneos SDK'),
          ),
          isEmpty,
        );
        expect(repository.current()?.bundle, repository.installBundle);
      }
      expect(defaultRepository.current(), isNull);
      expect(
        repositories.first.current()?.bundle,
        isNot(repositories.last.current()?.bundle),
      );
    },
  );

  group('ComposeSetupOptions.resolve', () {
    late Directory home;
    late Directory project;

    setUp(() {
      home = Directory.systemTemp.createTempSync('xcross-compose-home-');
      project = Directory.systemTemp.createTempSync('xcross-compose-project-');
    });

    tearDown(() {
      home.deleteSync(recursive: true);
      project.deleteSync(recursive: true);
    });

    test('uses KN_VERSION before project files and builds the cache path', () {
      File(p.join(project.path, 'gradle.properties'))
        ..createSync(recursive: true)
        ..writeAsStringSync('kotlin.version=1.9.0\n');

      final options = ComposeSetupOptions.resolve(
        env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
        projectRoot: project.path,
        host: session.hosts.windowsX64,
      );

      expect(options.version, '2.2.20');
      expect(
        options.kotlinHome,
        p.join(
          home.path,
          '.konan',
          'kotlin-native-prebuilt-windows-x86_64-2.2.20',
        ),
      );
      expect(
        options.hostArchiveUrl,
        endsWith('/2.2.20/kotlin-native-prebuilt-2.2.20-windows-x86_64.zip'),
      );
      expect(
        options.overlayArtifact,
        'kotlin-native-prebuilt-2.2.20-macos-aarch64.tar.gz',
      );
    });

    for (final version in ['2.2.20', '2.4.0', '2.4.20', '2.4.21']) {
      test('resolves macOS ARM64 $version without an x64 overlay', () {
        final options = ComposeSetupOptions.resolve(
          env: {'HOME': home.path, 'KN_VERSION': version},
          projectRoot: project.path,
          host: session.hosts.macosArm64,
        );
        expect(
          options.hostArchiveUrl,
          endsWith(
            '/$version/kotlin-native-prebuilt-$version-macos-aarch64.tar.gz',
          ),
        );
        expect(
          options.kotlinHome,
          endsWith('kotlin-native-prebuilt-macos-aarch64-$version'),
        );
        expect(options.overlayArtifact, isNull);
      });
    }

    test('prefers explicit and configured Konan data roots', () {
      expect(
        ComposeSetupOptions.resolve(
          cacheRootOverride: '/configured/konan',
          env: {'HOME': home.path, 'KONAN_DATA_DIR': '/explicit/konan'},
          projectRoot: project.path,
          host: session.hosts.linuxX64,
        ).cacheRoot,
        '/configured/konan',
      );
      expect(
        ComposeSetupOptions.resolve(
          cacheRootOverride: '/configured/konan',
          env: {'HOME': home.path},
          projectRoot: project.path,
          host: session.hosts.linuxX64,
        ).cacheRoot,
        '/configured/konan',
      );
    });

    test(
      testOn: '!windows',

      'falls back from Gradle version catalog to Gradle properties to default',
      () {
        String resolveVersion([String? override]) =>
            ComposeSetupOptions.resolve(
              env: {'HOME': home.path, 'KN_VERSION': ?override},
              projectRoot: project.path,
              host: session.hosts.linuxX64,
            ).version;

        final properties = File(p.join(project.path, 'gradle.properties'))
          ..writeAsStringSync('kotlin.version=2.1.21\n');
        final rootCatalog = File(p.join(project.path, 'libs.versions.toml'))
          ..writeAsStringSync('[versions] # compiler\nkotlin = "2.4.20"\n');
        final catalog =
            File(p.join(project.path, 'gradle', 'libs.versions.toml'))
              ..createSync(recursive: true)
              ..writeAsStringSync('[versions]\nkotlin = "2.2.10"\n');
        expect(resolveVersion('2.3.0'), '2.3.0');
        expect(resolveVersion(), '2.2.10');

        const libraryOnly =
            '[versions]\nagp = "8.0.0"\n'
            '[libraries]\nkotlin = "org.jetbrains.kotlin:kotlin-stdlib:2.0.0"\n';
        catalog.writeAsStringSync(libraryOnly);
        expect(resolveVersion(), '2.4.20');

        for (final header in ['["versions"]', "['versions']"]) {
          rootCatalog.writeAsStringSync(
            '[libraries]\nkotlin = "org.example:library:1.0"\n'
            '$header\nkotlin = "2.4.20"\n',
          );
          expect(resolveVersion(), '2.4.20', reason: header);
        }

        rootCatalog.writeAsStringSync(libraryOnly);
        expect(resolveVersion(), '2.1.21');

        properties.deleteSync();
        expect(
          resolveVersion(),
          ComposeSetupOptions.defaultKotlinNativeVersion,
        );
      },
    );
  });

  group('ComposeToolchainResolver', () {
    group('PATH JVM home', () {
      late Directory home;
      late Map<String, String> environment;
      late String javaHome;

      setUp(() {
        home = Directory.systemTemp.createTempSync('xcross-compose-java-');
        environment = {'HOME': home.path};
        javaHome = p.join(home.path, 'JDK with spaces', 'Contents', 'Home');
        File(session.hosts.macosArm64.javaExecutable(javaHome))
          ..createSync(recursive: true)
          ..writeAsStringSync('java');
        File(p.join(home.path, 'gradlew')).writeAsStringSync('#!/bin/sh');
        final options = ComposeSetupOptions.resolve(
          env: environment,
          projectRoot: home.path,
          host: session.hosts.macosArm64,
        );
        _writeValidCache(options, binary: 'konanc', marker: 'complete');
      });

      tearDown(() => home.deleteSync(recursive: true));

      for (final candidate in [
        '/usr/bin/java',
        '/opt/homebrew/bin/java',
        '/home/user/.local/share/mise/shims/java',
      ]) {
        test(
          testOn: '!windows',
          'uses reported JVM home with spaces for $candidate',
          () async {
            final resolver = _resolverWithPreflight(
              session,
              host: session.hosts.macosArm64,
              javaHome: javaHome,
              javaExecutable: candidate,
              javaSettings: '    java.home = $javaHome\r\n',
              javaArchitecture: 'aarch64',
              sdk: FakeDarwinSdk('/sdk'),
              home: home.path,
            );

            final toolchain = await resolver.resolve(
              environment: environment,
              projectRoot: home.path,
            );

            expect(toolchain, isNotNull);
            expect(toolchain!.javaHome, javaHome);
            expect(toolchain.javaExecutable, candidate);
            expect(environment.containsKey('JAVA_HOME'), isFalse);
          },
        );
      }

      test(
        testOn: '!windows',
        'uses reported JVM home for a filesystem symlink',
        () async {
          final candidate = p.join(home.path, 'homebrew', 'bin', 'java');
          Directory(p.dirname(candidate)).createSync(recursive: true);
          Link(
            candidate,
          ).createSync(session.hosts.macosArm64.javaExecutable(javaHome));
          final resolver = _resolverWithPreflight(
            session,
            host: session.hosts.macosArm64,
            javaHome: javaHome,
            javaExecutable: candidate,
            javaSettings: '    java.home = $javaHome\n',
            javaArchitecture: 'arm64',
            sdk: FakeDarwinSdk('/sdk'),
            home: home.path,
          );

          final toolchain = await resolver.resolve(
            environment: environment,
            projectRoot: home.path,
          );

          expect(toolchain, isNotNull);
          expect(toolchain!.javaHome, javaHome);
          expect(toolchain.javaExecutable, candidate);
        },
      );

      test(
        testOn: '!windows',

        'preserves explicit JAVA_HOME over reported home and PATH',
        () async {
          final explicitHome = p.join(home.path, 'explicit-jdk');
          environment['JAVA_HOME'] = explicitHome;
          final probed = <String>[];
          final resolver = ComposeToolchainResolver.withSeams(
            fixtureIPhoneTargetFor(session.hosts.macosArm64),
            log: session.fixtureLog,
            downloader: session.fixtureDownloader,
            which: (name, {environment, extraDirectories = const []}) async {
              expect(name, isNot('java'));
              return p.join(home.path, name);
            },
            run:
                (executable, arguments, {workingDirectory, environment}) async {
                  probed.add(executable);
                  expect(arguments, ['-XshowSettings:properties', '-version']);
                  return ComposeProcessResult(
                    0,
                    '    java.home = $javaHome\n',
                    'os.arch = aarch64\nopenjdk version "21.0.2"',
                  );
                },
            currentDarwinSdk: (_) => FakeDarwinSdk('/sdk'),
            resolveLd64Lld: (_) async => '/tools/ld64.lld',
            runner: session.fixtureProcessRunner(
              fixtureIPhoneTargetFor(session.hosts.macosArm64).host,
            ),
          );

          final toolchain = await resolver.resolve(
            environment: environment,
            projectRoot: home.path,
          );

          expect(toolchain, isNotNull);
          expect(toolchain!.javaHome, explicitHome);
          expect(
            toolchain.javaExecutable,
            session.hosts.macosArm64.javaExecutable(explicitHome),
          );
          expect(probed, [toolchain.javaExecutable]);
        },
      );

      for (final settings in {
        'missing': '',
        'empty': '    java.home = \n    user.home = /not/a/jdk\n',
        'relative': '    java.home = relative/jdk\n',
        'nonexistent': '    java.home = /missing/xcross-test-jdk\n',
        'wrong property': '    java.home.extra = /not/a/jdk\n',
      }.entries) {
        test(
          testOn: '!windows',
          'reports actionable ${settings.key} JVM home',
          () async {
            final resolver = _resolverWithPreflight(
              session,
              host: session.hosts.macosArm64,
              javaHome: javaHome,
              javaExecutable: '/usr/bin/java',
              javaSettings: settings.value,
              javaArchitecture: 'aarch64',
              sdk: FakeDarwinSdk('/sdk'),
              home: home.path,
            );
            final problems = await resolver.problems(
              environment: environment,
              projectRoot: home.path,
            );

            expect(problems, hasLength(1));
            expect(problems.single, contains('java.home'));
            expect(problems.single, contains('/usr/bin/java'));
            expect(problems.single, contains('Set JAVA_HOME'));
            expect(
              await resolver.resolve(
                environment: environment,
                projectRoot: home.path,
              ),
              isNull,
            );
            await expectLater(
              resolver.ensure(environment: environment, projectRoot: home.path),
              throwsA(
                isA<XcrossError>().having(
                  (error) => error.message,
                  'message',
                  contains('Set JAVA_HOME'),
                ),
              ),
            );
          },
        );
      }

      test('rejects reported home without bin/java', () async {
        final resolver = _resolverWithPreflight(
          session,
          host: session.hosts.macosArm64,
          javaHome: javaHome,
          javaExecutable: '/usr/bin/java',
          javaSettings: '    java.home = ${home.path}\n',
          javaArchitecture: 'aarch64',
          sdk: FakeDarwinSdk('/sdk'),
          home: home.path,
        );

        expect(
          await resolver.problems(
            environment: environment,
            projectRoot: home.path,
          ),
          contains(contains('install containing bin/java')),
        );
      });

      test(
        testOn: '!windows',
        'rejects incompatible PATH JVM architecture before home',
        () async {
          final resolver = _resolverWithPreflight(
            session,
            host: session.hosts.macosArm64,
            javaHome: javaHome,
            javaExecutable: '/usr/bin/java',
            sdk: FakeDarwinSdk('/sdk'),
            home: home.path,
          );

          final problems = await resolver.problems(
            environment: environment,
            projectRoot: home.path,
          );

          expect(problems, hasLength(1));
          expect(problems.single, contains('JDK architecture amd64'));
        },
      );
    });

    test(
      testOn: '!windows',
      'overlay installer copies ios_simulator_arm64 when present and isComplete requires it',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-sim-overlay-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-sim-project-',
        );
        addTearDown(() {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        });
        final environment = {
          'HOME': home.path,
          'XCROSS_CACHE': p.join(home.path, '.xcross'),
        };
        final host = LinuxComposeHost(
          LinuxHost(architecture: 'x64', temporaryDirectory: home.path),
        );
        final options = ComposeSetupOptions.resolve(
          env: environment,
          projectRoot: project.path,
          host: host,
        );
        final installer = ComposeToolchainInstaller.withSeams(
          session.fixtureProcessRunner(host.host),
          downloader: session.fixtureDownloader,
          downloadToFile: (url, file) async {
            await file.writeAsString('archive');
          },
          extractArchive: (archive, destination) async {
            final root = p.join(destination.path, 'bundle');
            final isOverlay = p.basename(archive.path).contains('macos');
            final entries = isOverlay
                ? [
                    'konan/targets/ios_arm64/native.bc',
                    'klib/platform/ios_arm64/UIKit',
                    'konan/targets/ios_simulator_arm64/native.bc',
                    'klib/platform/ios_simulator_arm64/UIKit',
                  ]
                : [
                    'bin/konanc',
                    'konan/lib/kotlin-native-compiler-embeddable.jar',
                  ];
            for (final rel in entries) {
              File(p.join(root, rel))
                ..createSync(recursive: true)
                ..writeAsStringSync(rel);
            }
          },
          patchCompilerJar: (_) async {},
          runChecked: (_, _, {workingDirectory, environment}) async {},
        );

        await installer.install(options: options);
        expect(
          File(
            p.join(
              options.kotlinHome,
              'klib/platform/ios_simulator_arm64/UIKit',
            ),
          ).existsSync(),
          isTrue,
        );
        expect(
          ComposeToolchainInstaller.isComplete(
            options,
            konanTarget: 'ios_simulator_arm64',
          ),
          isTrue,
        );

        // Removing the simulator platform library invalidates completeness for
        // ios_simulator_arm64 while leaving ios_arm64 complete.
        Directory(
          p.join(options.kotlinHome, 'klib/platform/ios_simulator_arm64'),
        ).deleteSync(recursive: true);
        expect(
          ComposeToolchainInstaller.isComplete(
            options,
            konanTarget: 'ios_arm64',
          ),
          isTrue,
        );
        expect(
          ComposeToolchainInstaller.isComplete(
            options,
            konanTarget: 'ios_simulator_arm64',
          ),
          isFalse,
        );
      },
    );

    for (final architecture in ['aarch64', 'arm64', 'amd64', 'unknown']) {
      test(
        testOn: '!windows',
        'checks macOS ARM64 JVM $architecture before loading JNI',
        () async {
          final home = Directory.systemTemp.createTempSync(
            'xcross-compose-macos-',
          );
          addTearDown(() => home.deleteSync(recursive: true));
          final environment = {
            'HOME': home.path,
            'JAVA_HOME': p.join(home.path, 'jdk'),
          };
          File(p.join(home.path, 'gradlew')).writeAsStringSync('#!/bin/sh');
          final options = ComposeSetupOptions.resolve(
            env: environment,
            projectRoot: home.path,
            host: session.hosts.macosArm64,
          );
          File(options.host.konancExecutable(options.kotlinHome))
            ..createSync(recursive: true)
            ..writeAsStringSync('konanc');
          _writeCompleteMarker(options);
          final resolver = _resolverWithPreflight(
            session,
            host: session.hosts.macosArm64,
            javaHome: environment['JAVA_HOME']!,
            sdk: FakeDarwinSdk('/sdk'),
            home: home.path,
            javaArchitecture: architecture,
          );
          final problems = await resolver.problems(
            environment: environment,
            projectRoot: home.path,
          );
          if (architecture == 'aarch64' || architecture == 'arm64') {
            expect(problems, isEmpty);
            final toolchain = await resolver.resolve(
              environment: environment,
              projectRoot: home.path,
            );
            expect(toolchain!.gradleInvocation, [p.join(home.path, 'gradlew')]);
            final simulatorResolver = _resolverWithPreflight(
              session,
              host: session.hosts.macosArm64,
              target: session.fixtureSimulatorTarget,
              javaHome: environment['JAVA_HOME']!,
              sdk: FakeDarwinSdk('/sdk'),
              home: home.path,
              javaArchitecture: architecture,
            );
            final simulator = await simulatorResolver.ensure(
              environment: environment,
              projectRoot: home.path,
              allowInstall: false,
            );
            expect(simulator.target.konanTarget, 'ios_simulator_arm64');
            expect(simulator.darwinSdkPath, '/sdk/iPhoneSimulator.sdk');
            expect(toolchain.target.konanTarget, 'ios_arm64');
            expect(toolchain.darwinSdkPath, '/sdk');
            expect(toolchain.konancInvocation(['-version']), [
              options.host.konancExecutable(options.kotlinHome),
              '-version',
            ]);
          } else {
            expect(
              problems,
              contains(
                contains('JDK architecture $architecture does not match'),
              ),
            );
          }
        },
      );
    }

    test('does not resolve when Kotlin/Native is not installed', () async {
      final project = Directory.systemTemp.createTempSync(
        'xcross-compose-project-',
      );
      final home = Directory.systemTemp.createTempSync('xcross-compose-home-');
      try {
        File(p.join(project.path, 'gradlew')).writeAsStringSync('#!/bin/sh');
        final javaHome = p.join(home.path, 'jdk-21');
        final sdk = FakeDarwinSdk('/sdk');
        final resolver = _resolverWithPreflight(
          session,
          host: session.hosts.linuxX64,
          javaHome: javaHome,
          sdk: sdk,
          home: home.path,
        );

        final toolchain = await resolver.resolve(
          environment: {'HOME': home.path, 'JAVA_HOME': javaHome},
          projectRoot: project.path,
        );
        final problems = await resolver.problems(
          environment: {'HOME': home.path, 'JAVA_HOME': javaHome},
          projectRoot: project.path,
        );

        expect(toolchain, isNull);
        expect(problems, contains(contains('Kotlin/Native compiler')));
      } finally {
        project.deleteSync(recursive: true);
        home.deleteSync(recursive: true);
      }
    });

    test(
      testOn: '!windows',
      'lists every requirement with its location or problem',
      () async {
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        try {
          final gradlew = File(p.join(project.path, 'gradlew'))
            ..writeAsStringSync('#!/bin/sh');
          final javaHome = p.join(home.path, 'jdk-21');
          final resolver = _resolverWithPreflight(
            session,
            host: session.hosts.linuxX64,
            javaHome: javaHome,
            sdk: FakeDarwinSdk('/sdk'),
            home: home.path,
          );

          final requirements = await resolver.requirements(
            environment: {'HOME': home.path, 'JAVA_HOME': javaHome},
            projectRoot: project.path,
          );

          expect(requirements.map((requirement) => requirement.name), [
            ComposeRequirement.kotlinNative,
            ComposeRequirement.jdk,
            ComposeRequirement.gradle,
            ComposeRequirement.swiftc,
            ComposeRequirement.clang,
            ComposeRequirement.darwinSdk,
            ComposeRequirement.ld64Lld,
          ]);
          final kotlin = requirements.first;
          expect(kotlin.isReady, isFalse);
          expect(kotlin.problem, contains('Kotlin/Native compiler'));
          final gradle = requirements[2];
          expect(gradle.isReady, isTrue);
          expect(gradle.path, gradlew.path);
          expect(requirements.skip(1).every((r) => r.isReady), isTrue);
        } finally {
          project.deleteSync(recursive: true);
          home.deleteSync(recursive: true);
        }
      },
    );

    test(
      'reports actionable missing JDK, Gradle, Swift, clang, ld64.lld, and SDK problems',
      () async {
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        try {
          final resolver = ComposeToolchainResolver.withSeams(
            fixtureIPhoneTargetFor(session.hosts.linuxX64),
            log: session.fixtureLog,
            downloader: session.fixtureDownloader,
            which: (_, {environment, extraDirectories = const []}) async =>
                null,
            currentDarwinSdk: (_) => null,
            resolveLd64Lld: (_) async =>
                throw XcrossError('No ld64.lld that can link for iOS.'),
            runner: session.fixtureProcessRunner(
              fixtureIPhoneTargetFor(session.hosts.linuxX64).host,
            ),
          );

          final problems = await resolver.problems(
            environment: {'HOME': home.path},
            projectRoot: project.path,
          );

          expect(problems, contains(contains('JDK 21+')));
          expect(problems, contains(contains('Gradle wrapper or gradle')));
          expect(problems, contains(contains('swiftc')));
          expect(problems, contains(contains('clang')));
          expect(problems, contains(contains('ld64.lld')));
          expect(problems, contains(contains('Darwin SDK')));
        } finally {
          project.deleteSync(recursive: true);
          home.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',

      'resolves JDK 21+, Gradle wrapper, Darwin tools, and Windows batch invocation',
      () async {
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        try {
          final gradlew = File(p.join(project.path, 'gradlew.bat'))
            ..writeAsStringSync('@echo off');
          final javaHome = p.join(home.path, 'jdk-21');
          final sdk = FakeDarwinSdk('/sdk-bundle', '/sdk/iPhoneOS.sdk');
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'JAVA_HOME': javaHome},
            projectRoot: project.path,
            host: session.hosts.windowsX64,
          );
          Directory(
            p.join(options.kotlinHome, 'bin'),
          ).createSync(recursive: true);
          File(
            options.host.konancExecutable(options.kotlinHome),
          ).writeAsStringSync('konanc');
          _writeCompleteMarker(options);
          final resolver = _resolverWithPreflight(
            session,
            host: session.hosts.windowsX64,
            javaHome: javaHome,
            sdk: sdk,
            home: home.path,
          );

          final toolchain = await resolver.resolve(
            environment: {'HOME': home.path, 'JAVA_HOME': javaHome},
            projectRoot: project.path,
          );

          expect(toolchain, isNotNull);
          expect(toolchain!.javaHome, javaHome);
          expect(toolchain.gradleExecutable, gradlew.path);
          expect(toolchain.gradleInvocation, [gradlew.path]);
          expect(toolchain.swiftc, endsWith('swiftc.exe'));
          expect(toolchain.clang, endsWith('clang.exe'));
          expect(toolchain.ld64Lld, endsWith('ld64.lld'));
          expect(toolchain.darwinSdkPath, '/sdk/iPhoneOS.sdk');
          expect(toolchain.darwinSdkBundle, '/sdk-bundle');
        } finally {
          project.deleteSync(recursive: true);
          home.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',
      'ensure installs on a fresh cache and re-runs preflight',
      () async {
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        var installs = 0;
        try {
          File(p.join(project.path, 'gradlew')).writeAsStringSync('#!/bin/sh');
          final javaHome = p.join(home.path, 'jdk-21');
          final sdk = FakeDarwinSdk('/sdk');
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (_, _) async {},
            extractArchive: (_, _) async {},
            patchCompilerJar: (_) async {},
            runChecked: (_, _, {workingDirectory, environment}) async {},
            installRoot: (options, {required force}) async {
              installs++;
              Directory(
                p.join(options.kotlinHome, 'bin'),
              ).createSync(recursive: true);
              File(
                options.host.konancExecutable(options.kotlinHome),
              ).writeAsStringSync('konanc');
              _writeCompleteMarker(options);
              return options.kotlinHome;
            },
          );
          final resolver = _resolverWithPreflight(
            session,
            host: session.hosts.linuxX64,
            javaHome: javaHome,
            sdk: sdk,
            home: home.path,
            installer: installer,
          );

          final toolchain = await resolver.ensure(
            environment: {'HOME': home.path, 'JAVA_HOME': javaHome},
            projectRoot: project.path,
          );

          expect(installs, 1);
          expect(toolchain.konancExecutable, isA<String>());
          expect(File(toolchain.konancExecutable).existsSync(), isTrue);
        } finally {
          project.deleteSync(recursive: true);
          home.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',
      'ensure reinstalls a markerless Kotlin Native cache',
      () async {
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        var installs = 0;
        try {
          File(p.join(project.path, 'gradlew')).writeAsStringSync('#!/bin/sh');
          final javaHome = p.join(home.path, 'jdk-21');
          final sdk = FakeDarwinSdk('/sdk');
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'JAVA_HOME': javaHome},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          File(options.host.konancExecutable(options.kotlinHome))
            ..createSync(recursive: true)
            ..writeAsStringSync('markerless-konanc');
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            installRoot: (options, {required force}) async {
              expect(force, isTrue);
              installs++;
              File(options.host.konancExecutable(options.kotlinHome))
                ..createSync(recursive: true)
                ..writeAsStringSync('complete-konanc');
              _writeCompleteMarker(options);
              return options.kotlinHome;
            },
          );
          final resolver = _resolverWithPreflight(
            session,
            host: session.hosts.linuxX64,
            javaHome: javaHome,
            sdk: sdk,
            home: home.path,
            installer: installer,
          );

          final toolchain = await resolver.ensure(
            environment: {'HOME': home.path, 'JAVA_HOME': javaHome},
            projectRoot: project.path,
          );

          expect(installs, 1);
          expect(
            File(toolchain.konancExecutable).readAsStringSync(),
            'complete-konanc',
          );
        } finally {
          project.deleteSync(recursive: true);
          home.deleteSync(recursive: true);
        }
      },
    );

    test('ensure reports non-Kotlin prerequisites before installing', () async {
      final project = Directory.systemTemp.createTempSync(
        'xcross-compose-project-',
      );
      final home = Directory.systemTemp.createTempSync('xcross-compose-home-');
      var installs = 0;
      try {
        final installer = ComposeToolchainInstaller.withSeams(
          session.fixtureRunner,
          downloader: session.fixtureDownloader,
          installRoot: (options, {required force}) async {
            installs++;
            Directory(
              p.join(options.kotlinHome, 'bin'),
            ).createSync(recursive: true);
            File(
              options.host.konancExecutable(options.kotlinHome),
            ).writeAsStringSync('konanc');
            return options.kotlinHome;
          },
        );
        final resolver = ComposeToolchainResolver.withSeams(
          fixtureIPhoneTargetFor(session.hosts.linuxX64),
          log: session.fixtureLog,
          downloader: session.fixtureDownloader,
          which: (_, {environment, extraDirectories = const []}) async => null,
          currentDarwinSdk: (_) => null,
          resolveLd64Lld: (_) async =>
              throw XcrossError('No ld64.lld that can link for iOS.'),
          installer: installer,
          runner: session.fixtureProcessRunner(
            fixtureIPhoneTargetFor(session.hosts.linuxX64).host,
          ),
        );

        await expectLater(
          resolver.ensure(
            environment: {'HOME': home.path},
            projectRoot: project.path,
          ),
          throwsA(
            isA<XcrossError>().having(
              (error) => error.message,
              'message',
              contains('JDK 21+'),
            ),
          ),
        );

        expect(installs, 0);
      } finally {
        project.deleteSync(recursive: true);
        home.deleteSync(recursive: true);
      }
    });
  });

  group('ArchiveExtractor', () {
    test('rejects zip entries that escape the destination', () async {
      final archive = Archive()
        ..addFile(
          ArchiveFile('../escape.txt', 4, Uint8List.fromList('nope'.codeUnits)),
        );
      final bytes = ZipEncoder().encode(archive);
      final zip = File(
        p.join(
          Directory.systemTemp.createTempSync('xcross-archive-').path,
          'bad.zip',
        ),
      )..writeAsBytesSync(bytes);
      final dest = Directory.systemTemp.createTempSync('xcross-extract-');
      try {
        await expectLater(
          ArchiveExtractor(
            session.fixtureRunner.host,
          ).extractArchive(zip, dest),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.message,
              'message',
              contains('escapes'),
            ),
          ),
        );
      } finally {
        zip.parent.deleteSync(recursive: true);
        dest.deleteSync(recursive: true);
      }
    });
  });

  group('ComposeToolchainInstaller', () {
    // The Linux and macOS fixture hosts use POSIX paths, which do not map
    // onto a Windows temp directory (see the other `!windows` installer tests).
    group('Kotlin/Native archives', testOn: '!windows', () {
      for (final platform in ['linux', 'windows']) {
        test(
          '$platform uses and caches the Kotlin 2.5.0 ARM64 overlay',
          () async {
            final root = session.temporaryRoot.path;
            final options = ComposeSetupOptions.resolve(
              env: {'HOME': root, 'KN_VERSION': '2.5.0'},
              projectRoot: root,
              host: platform == 'linux'
                  ? session.hosts.linuxX64
                  : session.hosts.windowsX64,
            );
            const arm = 'kotlin-native-prebuilt-2.5.0-macos-aarch64.tar.gz';
            final downloads = <String>[];
            final installer = _installerThatBuildsNewCache(
              session,
              options,
              downloadToFile: (url, file) async {
                downloads.add(url);
                expect(p.basename(file.path), p.url.basename(url));
                await file.writeAsString('archive');
              },
            );
            final home = await installer.install(options: options);
            final files = _snapshotDirectory(Directory(home));
            expect(files['konan/targets/ios_arm64/t'], 't');
            expect(files['klib/platform/ios_arm64/p'], 'p');
            expect(
              files['.xcross-compose-toolchain-complete'],
              contains('overlayArchive=$arm\n'),
            );
            expect(ComposeToolchainInstaller.isComplete(options), isTrue);
            await installer.install(options: options);
            expect(downloads, [
              '$kotlinNativeMavenBase/2.5.0/$arm',
              options.hostArchiveUrl,
            ]);
          },
        );
      }

      for (final (platform, version) in [
        ('linux', '2.4.0'),
        ('windows', '2.5.0'),
      ]) {
        test('$platform falls back to JetBrains releases on Maven 429', () async {
          final root = session.temporaryRoot.path;
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': root, 'KN_VERSION': version},
            projectRoot: root,
            host: platform == 'linux'
                ? session.hosts.linuxX64
                : session.hosts.windowsX64,
          );
          final downloads = <String>[];
          final installer = _installerThatBuildsNewCache(
            session,
            options,
            downloadToFile: (url, file) async {
              downloads.add(url);
              if (url.startsWith(kotlinNativeMavenBase)) {
                throw DownloadRateLimitError(url, 4);
              }
              expect(p.basename(file.path), p.url.basename(url));
              await file.writeAsString('archive');
            },
          );
          await installer.install(options: options);
          expect(ComposeToolchainInstaller.isComplete(options), isTrue);
          await installer.install(options: options);
          expect(downloads, [
            for (final artifact in [
              options.overlayArtifact!,
              options.host.hostArtifact(version),
            ]) ...[
              '$kotlinNativeMavenBase/$version/$artifact',
              'https://github.com/JetBrains/kotlin/releases/download/v$version/$artifact',
            ],
          ]);
        });
      }

      test(
        'a GitHub 404 after a Maven 429 does not imply an unsupported version',
        () async {
          final root = session.temporaryRoot.path;
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': root},
            projectRoot: root,
            host: session.hosts.linuxX64,
          );
          final artifact = options.overlayArtifact!;
          final installer = _installerThatBuildsNewCache(
            session,
            options,
            downloadToFile: (url, _) => Future.error(
              url == options.archiveUrl(artifact)
                  ? DownloadRateLimitError(url, 4)
                  : DownloadNotFoundError(url, 404),
            ),
          );
          await expectLater(
            installer.install(options: options),
            throwsA(
              isA<XcrossError>().having(
                (e) => e.message,
                'message',
                allOf(
                  contains('HTTP 429'),
                  contains(options.archiveUrl(artifact)),
                  contains('HTTP 404'),
                  contains(options.githubArchiveUrl(artifact)),
                  isNot(contains('not supported')),
                ),
              ),
            ),
          );
          expect(ComposeToolchainInstaller.isComplete(options), isFalse);
        },
      );

      test('propagates overlay network failures', () async {
        final root = session.temporaryRoot.path;
        final options = ComposeSetupOptions.resolve(
          env: {'HOME': root},
          projectRoot: root,
          host: session.hosts.linuxX64,
        );
        final downloads = <String>[];
        const failure = SocketException('network unavailable');
        final installer = _installerThatBuildsNewCache(
          session,
          options,
          downloadToFile: (url, _) {
            downloads.add(url);
            return Future.error(failure);
          },
        );
        await expectLater(
          installer.install(options: options),
          throwsA(same(failure)),
        );
        expect(downloads, [options.archiveUrl(options.overlayArtifact!)]);
      });

      test(
        'reports a missing ARM64 overlay before the host download',
        () async {
          final root = Directory.systemTemp.createTempSync('xcross-kn-404-');
          addTearDown(() => root.deleteSync(recursive: true));
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': root.path, 'KN_VERSION': '2.5.0-RC'},
            projectRoot: root.path,
            host: session.hosts.linuxX64,
          );
          final overlayUrl = options.archiveUrl(options.overlayArtifact!);
          final downloads = <String>[];
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (url, _) {
              downloads.add(url);
              return Future.error(DownloadNotFoundError(url, 404));
            },
          );
          await expectLater(
            installer.install(options: options),
            throwsA(
              isA<XcrossError>().having(
                (e) => e.toString(),
                'message',
                allOf(
                  contains('not supported'),
                  contains('2.5.0-RC'),
                  contains('macos-aarch64'),
                  contains(overlayUrl),
                ),
              ),
            ),
          );
          expect(downloads, [overlayUrl]);
        },
      );

      test('explains a nonexistent Kotlin/Native version', () async {
        final root = Directory.systemTemp.createTempSync('xcross-kn-404-');
        addTearDown(() => root.deleteSync(recursive: true));
        final options = ComposeSetupOptions.resolve(
          env: {'HOME': root.path, 'KN_VERSION': '9.9.9'},
          projectRoot: root.path,
          host: session.hosts.macosArm64,
        );
        final installer = ComposeToolchainInstaller.withSeams(
          session.fixtureRunner,
          downloader: session.fixtureDownloader,
          downloadToFile: (url, _) async =>
              throw DownloadNotFoundError(url, 404),
        );
        await expectLater(
          installer.install(options: options),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.toString(),
              'message',
              allOf(
                contains('Kotlin/Native 9.9.9 is not available'),
                contains(options.hostArchiveUrl),
              ),
            ),
          ),
        );
      });
    });

    for (final classifier in ['macos-aarch64', 'macos-x86_64']) {
      test(
        testOn: '!windows',
        'installs $classifier from one native archive',
        () async {
          final host = classifier == 'macos-aarch64'
              ? session.hosts.macosArm64
              : session.hosts.macosX64;
          final root = Directory.systemTemp.createTempSync(
            'xcross-compose-native-',
          );
          addTearDown(() => root.deleteSync(recursive: true));
          final options = ComposeSetupOptions.resolve(
            env: {
              'HOME': root.path,
              'KN_VERSION': '2.4.0',
              'JAVA_HOME': '/native/jdk',
            },
            projectRoot: root.path,
            host: host,
          );
          final downloads = <String>[];
          final patches = <String>[];
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (url, file) async {
              downloads.add(url);
              await file.writeAsString('archive');
            },
            extractArchive: (archive, destination) async {
              final path = p.join(destination.path, 'native');
              for (final name in [
                'bin/konanc',
                'konan/lib/kotlin-native-compiler-embeddable.jar',
                'konan/targets/ios_arm64/native.bc',
                'klib/platform/ios_arm64/UIKit',
              ]) {
                File(p.join(path, name))
                  ..createSync(recursive: true)
                  ..writeAsStringSync(name);
              }
            },
            patchCompilerJar: (file) async => patches.add(file.path),
            runChecked:
                (executable, arguments, {workingDirectory, environment}) async {
                  expect(executable, endsWith(p.join('bin', 'konanc')));
                  expect(
                    arguments,
                    containsAllInOrder(['-target', host.konanTarget]),
                  );
                  expect(environment!['JAVA_HOME'], '/native/jdk');
                  expect(environment['KONAN_DATA_DIR'], options.konanCache);
                },
          );
          await installer.install(options: options);
          expect(downloads, [options.hostArchiveUrl]);
          expect(patches, hasLength(1));
          expect(
            File(
              p.join(options.kotlinHome, 'klib/platform/ios_arm64/UIKit'),
            ).readAsStringSync(),
            'klib/platform/ios_arm64/UIKit',
          );
          expect(ComposeToolchainInstaller.isComplete(options), isTrue);
          expect(
            ComposeToolchainInstaller.completionMarkerContent(options),
            contains('overlayArchive=none'),
          );
          await installer.install(options: options);
          expect(downloads, hasLength(1));
        },
      );
    }

    test(
      testOn: '!windows',

      'uses cached fast path without download, extraction, process, or patch calls',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          Directory(
            p.join(options.kotlinHome, 'bin'),
          ).createSync(recursive: true);
          File(
            options.host.konancExecutable(options.kotlinHome),
          ).writeAsStringSync('konanc');
          _writeCompleteMarker(options);

          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (_, _) =>
                fail('download should not run on cached path'),
            extractArchive: (_, _) =>
                fail('extract should not run on cached path'),
            patchCompilerJar: (_) =>
                fail('patch should not run on cached path'),
            runChecked: (_, _, {workingDirectory, environment}) =>
                fail('warmup should not run on cached path'),
          );

          final installed = await installer.install(options: options);

          expect(installed, options.kotlinHome);
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    test(
      'does not accept a cache that lacks the completeness marker',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        var installs = 0;
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          File(options.host.konancExecutable(options.kotlinHome))
            ..createSync(recursive: true)
            ..writeAsStringSync('partial-konanc');
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            installRoot: (options, {required force}) async {
              installs++;
              return options.kotlinHome;
            },
          );

          await installer.install(options: options);

          expect(installs, 1);
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',

      'normalizes upstream roots, overlays iOS files, patches jars, warms with a temporary hello world compile, and installs atomically',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final downloads = <String>[];
        final extracted = <String>[];
        final extractionRoots = <String>[];
        final patched = <String>[];
        final commands = <List<String>>[];
        final installEvents = <String>[];
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.windowsX64,
          );

          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (url, file) async {
              downloads.add(url);
              file.createSync(recursive: true);
              file.writeAsStringSync(p.basename(file.path));
            },
            extractArchive: (archive, dest) async {
              extracted.add(p.basename(archive.path));
              extractionRoots.add(dest.path);
              final root = Directory(
                p.join(
                  dest.path,
                  p.basename(archive.path).contains('macos')
                      ? 'kotlin-native-prebuilt-macos-aarch64-2.2.20'
                      : 'kotlin-native-prebuilt-windows-x86_64-2.2.20',
                ),
              );
              if (p.basename(archive.path).contains('macos')) {
                File(
                    p.join(
                      root.path,
                      'konan',
                      'targets',
                      'ios_arm64',
                      'target.txt',
                    ),
                  )
                  ..createSync(recursive: true)
                  ..writeAsStringSync('target');
                File(
                    p.join(
                      root.path,
                      'klib',
                      'platform',
                      'ios_arm64',
                      'platform.txt',
                    ),
                  )
                  ..createSync(recursive: true)
                  ..writeAsStringSync('platform');
              } else {
                File(p.join(root.path, 'bin', 'konanc.bat'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('konanc');
                File(
                    p.join(
                      root.path,
                      'lib',
                      'kotlin-native-compiler-embeddable.jar',
                    ),
                  )
                  ..createSync(recursive: true)
                  ..writeAsStringSync('jar');
              }
            },
            patchCompilerJar: (file) async {
              installEvents.add('patch');
              patched.add(file.path);
            },
            runChecked:
                (executable, arguments, {workingDirectory, environment}) async {
                  installEvents.add('warm');
                  commands.add([executable, ...arguments]);
                },
          );

          final installed = await installer.install(
            options: options,
            force: true,
          );

          expect(installed, options.kotlinHome);
          expect(downloads, [
            options.archiveUrl(options.overlayArtifact!),
            options.hostArchiveUrl,
          ]);
          expect(
            extracted,
            contains(options.host.hostArtifact(options.version)),
          );
          expect(
            extracted,
            contains(session.hosts.macosArm64.hostArtifact(options.version)),
          );
          expect(
            extractionRoots,
            everyElement(isNot(contains(p.basename(options.kotlinHome)))),
          );
          expect(
            File(
              p.join(
                options.kotlinHome,
                'konan',
                'targets',
                'ios_arm64',
                'target.txt',
              ),
            ).existsSync(),
            isTrue,
          );
          expect(
            File(
              p.join(
                options.kotlinHome,
                'klib',
                'platform',
                'ios_arm64',
                'platform.txt',
              ),
            ).existsSync(),
            isTrue,
          );
          expect(
            patched.single,
            endsWith('kotlin-native-compiler-embeddable.jar'),
          );
          expect(installEvents, ['warm', 'patch']);
          expect(commands.single, [
            allOf(
              contains('.compose-staging-'),
              endsWith(p.join('bin', 'konanc.bat')),
            ),
            contains('hello.kt'),
            '-target',
            'mingw_x64',
            '-o',
            contains('hello'),
          ]);
          expect(
            Directory('${options.kotlinHome}.staging').existsSync(),
            isFalse,
          );
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',
      'installs an arbitrary Kotlin version from Maven Central',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final downloads = <String>[];
        final extracted = <String>[];
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.4.21'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (url, file) async {
              downloads.add(url);
              file.createSync(recursive: true);
              file.writeAsStringSync(p.basename(file.path));
            },
            extractArchive: (archive, dest) async {
              final name = p.basename(archive.path);
              extracted.add(name);
              final root = Directory(
                p.join(dest.path, p.basenameWithoutExtension(name)),
              );
              if (name.contains('macos')) {
                for (final dir in [
                  p.join('konan', 'targets', 'ios_arm64'),
                  p.join('klib', 'platform', 'ios_arm64'),
                ]) {
                  File(p.join(root.path, dir, 'marker.txt'))
                    ..createSync(recursive: true)
                    ..writeAsStringSync('marker');
                }
              } else {
                File(p.join(root.path, 'bin', 'konanc'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('konanc');
                File(
                    p.join(
                      root.path,
                      'lib',
                      'kotlin-native-compiler-embeddable.jar',
                    ),
                  )
                  ..createSync(recursive: true)
                  ..writeAsStringSync('jar');
              }
            },
            patchCompilerJar: (_) async {},
            runChecked:
                (
                  executable,
                  arguments, {
                  workingDirectory,
                  environment,
                }) async {},
          );

          final installed = await installer.install(
            options: options,
            force: true,
          );

          expect(installed, options.kotlinHome);
          expect(downloads, [
            options.archiveUrl(options.overlayArtifact!),
            options.hostArchiveUrl,
          ]);
          expect(extracted, hasLength(2));
          expect(ComposeToolchainInstaller.isComplete(options), isTrue);
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    group('completion marker', testOn: '!windows', () {
      late Directory home;
      late Directory project;
      setUp(() {
        home = Directory.systemTemp.createTempSync('xcross-compose-home-');
        project = Directory.systemTemp.createTempSync('xcross-compose-proj-');
      });
      tearDown(() {
        home.deleteSync(recursive: true);
        project.deleteSync(recursive: true);
      });

      ComposeSetupOptions resolve(String version) =>
          ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': version},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );

      // Markers written before #179 also carried checksum lines.
      String legacyMarker(String version) =>
          '${ComposeToolchainInstaller.completionMarkerContent(resolve(version))}'
          'hostSha256=not-a-real-digest\n'
          'overlaySha256=null\n';

      test('does not write checksum lines', () {
        final content = ComposeToolchainInstaller.completionMarkerContent(
          resolve('2.2.20'),
        );
        expect(content, isNot(contains('Sha256')));
      });

      test('accepts an older marker that carries checksum lines', () {
        final options = resolve('2.2.20');
        File(options.host.konancExecutable(options.kotlinHome))
          ..createSync(recursive: true)
          ..writeAsStringSync('konanc');
        File(ComposeToolchainInstaller.completionMarkerPath(options.kotlinHome))
          ..createSync(recursive: true)
          ..writeAsStringSync(legacyMarker('2.2.20'));
        expect(ComposeToolchainInstaller.isComplete(options), isTrue);
      });

      test('rejects a marker for a different version', () {
        final options = resolve('2.2.20');
        File(options.host.konancExecutable(options.kotlinHome))
          ..createSync(recursive: true)
          ..writeAsStringSync('konanc');
        File(ComposeToolchainInstaller.completionMarkerPath(options.kotlinHome))
          ..createSync(recursive: true)
          ..writeAsStringSync(legacyMarker('2.4.20'));
        expect(ComposeToolchainInstaller.isComplete(options), isFalse);
      });

      for (final staleOverlay in [
        'kotlin-native-prebuilt-2.2.20-macos-x86_64.tar.gz',
        'kotlin-native-prebuilt-2.4.0-macos-aarch64.tar.gz',
      ]) {
        test('rejects a cache built with $staleOverlay', () {
          final options = resolve('2.2.20');
          _writeValidCache(options, binary: 'konanc', marker: 'marker');
          final marker = File(
            ComposeToolchainInstaller.completionMarkerPath(options.kotlinHome),
          );
          marker.writeAsStringSync(
            marker.readAsStringSync().replaceFirst(
              options.overlayArtifact!,
              staleOverlay,
            ),
          );
          expect(ComposeToolchainInstaller.isComplete(options), isFalse);
        });
      }
    });
    test(
      testOn: '!windows',

      'warms POSIX hosts with a temporary hello world compile and cleans it',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final commands = <List<String>>[];
        String? warmDirectory;
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (_, file) async =>
                file.writeAsStringSync('archive'),
            extractArchive: (archive, dest) async {
              final root = Directory(
                p.join(
                  dest.path,
                  p.basename(archive.path).contains('macos')
                      ? 'kotlin-native-prebuilt-macos-aarch64-2.2.20'
                      : 'kotlin-native-prebuilt-linux-x86_64-2.2.20',
                ),
              );
              if (p.basename(archive.path).contains('macos')) {
                File(p.join(root.path, 'konan', 'targets', 'ios_arm64', 't'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('t');
                File(p.join(root.path, 'klib', 'platform', 'ios_arm64', 'p'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('p');
              } else {
                File(p.join(root.path, 'bin', 'konanc'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('konanc');
              }
            },
            patchCompilerJar: (_) async {},
            runChecked:
                (executable, arguments, {workingDirectory, environment}) async {
                  commands.add([executable, ...arguments]);
                  warmDirectory = p.dirname(arguments.first);
                },
          );

          await installer.install(options: options, force: true);

          expect(
            commands.single.first,
            allOf(
              contains('.compose-staging-'),
              endsWith(p.join('bin', 'konanc')),
            ),
          );
          expect(commands.single[1], endsWith('hello.kt'));
          expect(commands.single[2], '-target');
          expect(commands.single[3], 'linux_x64');
          expect(commands.single[4], '-o');
          expect(commands.single[5], contains('hello'));
          expect(Directory(warmDirectory!).existsSync(), isFalse);
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',

      'force moves an existing valid cache aside before replacement',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        final moves = <String>[];
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          final oldKonanc =
              File(options.host.konancExecutable(options.kotlinHome))
                ..createSync(recursive: true)
                ..writeAsStringSync('old');
          final installer = ComposeToolchainInstaller.withSeams(
            session.fixtureRunner,
            downloader: session.fixtureDownloader,
            downloadToFile: (_, file) async =>
                file.writeAsStringSync('archive'),
            extractArchive: (archive, dest) async {
              final root = Directory(
                p.join(
                  dest.path,
                  p.basename(archive.path).contains('macos')
                      ? 'kotlin-native-prebuilt-macos-aarch64-2.2.20'
                      : 'kotlin-native-prebuilt-linux-x86_64-2.2.20',
                ),
              );
              if (p.basename(archive.path).contains('macos')) {
                File(p.join(root.path, 'konan', 'targets', 'ios_arm64', 't'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('t');
                File(p.join(root.path, 'klib', 'platform', 'ios_arm64', 'p'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('p');
              } else {
                File(options.host.konancExecutable(root.path))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('new');
              }
            },
            patchCompilerJar: (_) async {},
            runChecked: (_, _, {workingDirectory, environment}) async {},
            renameDirectory: (source, newPath) {
              if (source.path == options.kotlinHome) {
                expect(oldKonanc.existsSync(), isTrue);
                moves.add(newPath);
              }
              return source.rename(newPath);
            },
          );

          await installer.install(options: options, force: true);

          expect(moves.single, contains('.compose-backup-'));
          expect(
            File(
              options.host.konancExecutable(options.kotlinHome),
            ).readAsStringSync(),
            'new',
          );
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',

      'does not copy staged cache directly into the final destination',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          final installer = _installerThatBuildsNewCache(
            session,
            options,
            renameDirectory: (source, newPath) {
              if (source.path.contains('.compose-staging-')) {
                throw const FileSystemException('rename interrupted');
              }
              return source.rename(newPath);
            },
          );

          await expectLater(
            installer.install(options: options, force: true),
            throwsA(
              isA<XcrossError>().having(
                (error) => error.message,
                'message',
                contains('rename interrupted'),
              ),
            ),
          );

          expect(Directory(options.kotlinHome).existsSync(), isFalse);
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',

      'force restores the original cache and cleans debris when staged replacement fails',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        String? backupContainer;
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          _writeValidCache(options, binary: 'old-binary', marker: 'old-marker');
          final originalBytes = _snapshotDirectory(
            Directory(options.kotlinHome),
          );
          final installer = _installerThatBuildsNewCache(
            session,
            options,
            renameDirectory: (source, newPath) {
              if (source.path == options.kotlinHome) {
                backupContainer = p.dirname(newPath);
                return source.rename(newPath);
              }
              if (source.path.contains('.compose-staging-')) {
                throw StateError('install rename failed');
              }
              return source.rename(newPath);
            },
          );

          await expectLater(
            installer.install(options: options, force: true),
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'message',
                'install rename failed',
              ),
            ),
          );

          expect(
            _snapshotDirectory(Directory(options.kotlinHome)),
            originalBytes,
          );
          expect(
            Directory('${options.kotlinHome}.staging').existsSync(),
            isFalse,
          );
          expect(backupContainer, isNotNull);
          expect(Directory(backupContainer!).existsSync(), isFalse);
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );

    test(
      testOn: '!windows',

      'force preserves backup path when staged replacement and restore both fail',
      () async {
        final home = Directory.systemTemp.createTempSync(
          'xcross-compose-home-',
        );
        final project = Directory.systemTemp.createTempSync(
          'xcross-compose-project-',
        );
        String? backupPath;
        try {
          final options = ComposeSetupOptions.resolve(
            env: {'HOME': home.path, 'KN_VERSION': '2.2.20'},
            projectRoot: project.path,
            host: session.hosts.linuxX64,
          );
          _writeValidCache(options, binary: 'old-binary', marker: 'old-marker');
          final installer = _installerThatBuildsNewCache(
            session,
            options,
            renameDirectory: (source, newPath) {
              if (source.path == options.kotlinHome) {
                backupPath = newPath;
                return source.rename(newPath);
              }
              if (source.path.contains('.compose-staging-')) {
                throw StateError('install rename failed');
              }
              if (source.path == backupPath) {
                throw StateError('restore rename failed');
              }
              return source.rename(newPath);
            },
          );

          Object? thrown;
          try {
            await installer.install(options: options, force: true);
          } on Object catch (error) {
            thrown = error;
          }

          expect(backupPath, isNotNull);
          expect(
            thrown,
            isA<XcrossError>()
                .having(
                  (error) => error.message,
                  'message',
                  contains('install rename failed'),
                )
                .having(
                  (error) => error.message,
                  'message',
                  contains('restore rename failed'),
                )
                .having(
                  (error) => error.message,
                  'message',
                  contains(backupPath),
                ),
          );
          expect(Directory(backupPath!).existsSync(), isTrue);
          expect(
            _snapshotDirectory(Directory(backupPath!)),
            containsPair('bin/konanc', 'old-binary'),
          );
          expect(
            Directory('${options.kotlinHome}.staging').existsSync(),
            isFalse,
          );
        } finally {
          home.deleteSync(recursive: true);
          project.deleteSync(recursive: true);
        }
      },
    );
  });

  test('compose.dart exports Task 4 public APIs', () {
    expect(
      session.hosts.linuxX64.hostArtifact('2.2.20'),
      contains('linux-x86_64'),
    );
    expect(compose.ComposeToolchain, isNotNull);
    expect(compose.ComposeToolchainResolver, isNotNull);
    expect(compose.ComposeSetupOptions.defaultKotlinNativeVersion, isNotEmpty);
    expect(compose.ComposeToolchainInstaller, isNotNull);
    expect(compose.ArchiveExtractor, isNotNull);
  });
}

ComposeToolchainInstaller _installerThatBuildsNewCache(
  ComposeTestSession session,
  ComposeSetupOptions options, {
  DownloadToFile? downloadToFile,
  RenameDirectory? renameDirectory,
}) => ComposeToolchainInstaller.withSeams(
  session.fixtureRunner,
  downloader: session.fixtureDownloader,
  downloadToFile:
      downloadToFile ?? (_, file) async => file.writeAsStringSync('archive'),
  extractArchive: (archive, dest) async {
    final root = Directory(
      p.join(dest.path, p.basenameWithoutExtension(archive.path)),
    );
    if (p.basename(archive.path).contains('macos')) {
      File(p.join(root.path, 'konan', 'targets', 'ios_arm64', 't'))
        ..createSync(recursive: true)
        ..writeAsStringSync('t');
      File(p.join(root.path, 'klib', 'platform', 'ios_arm64', 'p'))
        ..createSync(recursive: true)
        ..writeAsStringSync('p');
    } else {
      File(options.host.konancExecutable(root.path))
        ..createSync(recursive: true)
        ..writeAsStringSync('new-binary');
      File(p.join(root.path, 'lib', 'marker.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('new-marker');
    }
  },
  patchCompilerJar: (_) async {},
  runChecked: (_, _, {workingDirectory, environment}) async {},
  renameDirectory: renameDirectory,
);

void _writeValidCache(
  ComposeSetupOptions options, {
  required String binary,
  required String marker,
}) {
  File(options.host.konancExecutable(options.kotlinHome))
    ..createSync(recursive: true)
    ..writeAsStringSync(binary);
  File(p.join(options.kotlinHome, 'lib', 'marker.txt'))
    ..createSync(recursive: true)
    ..writeAsStringSync(marker);
  _writeCompleteMarker(options);
}

void _writeCompleteMarker(ComposeSetupOptions options) {
  File(ComposeToolchainInstaller.completionMarkerPath(options.kotlinHome))
    ..createSync(recursive: true)
    ..writeAsStringSync(
      ComposeToolchainInstaller.completionMarkerContent(options),
    );
}

/// Snapshots a directory as `relative path -> contents`.
///
/// Keys are forward-slashed so callers can assert one literal path on every
/// host; `p.relative` alone yields `bin\konanc` on Windows.
Map<String, String> _snapshotDirectory(Directory directory) => {
  for (final file in directory.listSync(recursive: true).whereType<File>())
    p
        .relative(file.path, from: directory.path)
        .replaceAll(String.fromCharCode(92), '/'): file
        .readAsStringSync(),
};

ComposeToolchainResolver _resolverWithPreflight(
  ComposeTestSession session, {
  required String javaHome,
  required FakeDarwinSdk sdk,
  required String home,
  ComposeHost? host,
  ComposeTarget<PlatformHostInterface>? target,
  ComposeToolchainInstaller? installer,
  String javaArchitecture = 'amd64',
  String? javaExecutable,
  String javaSettings = '',
}) => ComposeToolchainResolver.withSeams(
  target ?? fixtureIPhoneTargetFor(host ?? session.hosts.linuxX64),
  log: session.fixtureLog,
  which: (name, {environment, extraDirectories = const []}) async =>
      switch (name) {
        'java' =>
          javaExecutable ??
              (host ?? session.hosts.linuxX64).javaExecutable(javaHome),
        'swiftc' => p.join(
          home,
          (host ?? session.hosts.linuxX64).host.paths.executableName('swiftc'),
        ),
        'clang' => p.join(
          home,
          (host ?? session.hosts.linuxX64).host.paths.executableName('clang'),
        ),
        _ => null,
      },
  run: (executable, arguments, {workingDirectory, environment}) async =>
      executable.contains('java') && arguments.contains('-version')
      ? ComposeProcessResult(
          0,
          '',
          '${javaSettings}os.arch = $javaArchitecture\nopenjdk version "21.0.2"',
        )
      : const ComposeProcessResult(0, '', ''),
  currentDarwinSdk: (_) => sdk,
  resolveLd64Lld: (_) async => p.join(home, 'ld64.lld'),
  installer: installer,
  downloader: session.fixtureDownloader,
  runner: session.fixtureProcessRunner(
    (target ?? fixtureIPhoneTargetFor(host ?? session.hosts.linuxX64)).host,
  ),
);

@internal
final class FakeDarwinSdk implements ComposeDarwinSdk {
  FakeDarwinSdk(this.swiftSdkPath, [String? iphoneSdk])
    : _iphoneSdk = iphoneSdk ?? swiftSdkPath;

  @override
  final String swiftSdkPath;
  final String _iphoneSdk;

  @override
  String iosSdk(IosBuildPlatformInterface platform) =>
      platform is SimulatorBuildPlatform
      ? '$swiftSdkPath/iPhoneSimulator.sdk'
      : _iphoneSdk;
}
