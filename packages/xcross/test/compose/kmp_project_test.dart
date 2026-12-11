// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/compose/kmp_entry_discovery.dart';
import 'package:xcross/src/shared/compose/models/compose_build_options.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swift/swift_host_paths.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import 'support/compose_platforms.dart';

void main() {
  late ComposeTestSession session;
  setUp(() {
    session = createComposeTestSession();
  });
  tearDown(() => session.dispose());
  group('KmpProject.detect', () {
    test('filters simulator-only modules before device disambiguation', () {
      final root = _fixture();
      _settings(root, 'include(":device", ":simulator")');
      _framework(root, 'device', baseName: 'Device');
      _rawBuildScript(root, 'simulator', '''
kotlin {
  iosSimulatorArm64()
  binaries.framework { baseName = "Simulator" }
}
''');

      expect(session.detectKmpProject(root.path).moduleName, 'device');
      expect(
        session
            .detectKmpProject(root.path, gradleTarget: 'iosSimulatorArm64')
            .moduleName,
        'simulator',
      );
    });

    for (final simulator in [false, true]) {
      final target = simulator ? 'iosSimulatorArm64' : 'iosArm64';
      final otherTarget = simulator ? 'iosArm64' : 'iosSimulatorArm64';
      test('reports missing selected $target before Swift disambiguation', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _rawBuildScript(root, 'shared', '''
kotlin {
  $otherTarget()
  // $target()
  binaries.framework { baseName = "Shared" }
}
''');
        _swift(root, p.join('iosApp', 'App.swift'), 'import Shared');

        expect(
          () => session.detectKmpProject(
            root.path,
            gradleTarget: simulator ? 'iosSimulatorArm64' : 'iosArm64',
          ),
          throwsA(
            isA<XcrossError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('No KMP module with $target()'),
                contains('Declare $target'),
              ),
            ),
          ),
        );
      });

      test('preserves shared framework defaults for $target', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _rawBuildScript(root, 'shared', '''
baseName = "Unrelated"
kotlin {
  listOf(iosArm64(), iosSimulatorArm64()).forEach {
    it.binaries.framework {
      export(project(":core")) { transitive = true }
      val unrelated = "} {"
    }
  }
}
xcframework { isStatic = true }
''');

        final project = session.detectKmpProject(
          root.path,
          gradleTarget: simulator ? 'iosSimulatorArm64' : 'iosArm64',
        );

        expect(project.baseName, 'Shared');
        expect(project.isStaticFramework, isFalse);
      });

      test('preserves uniform target framework metadata for $target', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _rawBuildScript(root, 'shared', '''
kotlin {
  iosArm64 {
    binaries.framework { baseName = "Unified"; isStatic = true }
  }
  iosSimulatorArm64 {
    binaries.framework { baseName = "Unified"; isStatic.set(true) }
  }
}
''');

        final project = session.detectKmpProject(
          root.path,
          gradleTarget: simulator ? 'iosSimulatorArm64' : 'iosArm64',
        );

        expect(project.baseName, 'Unified');
        expect(project.isStaticFramework, isTrue);
      });

      test('rejects conflicting target framework names for $target', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _rawBuildScript(root, 'shared', '''
kotlin {
  iosArm64 {
    binaries.framework { baseName = "Device" }
  }
  iosSimulatorArm64 {
    binaries.framework { baseName = "Simulator" }
  }
}
''');

        expect(
          () => session.detectKmpProject(
            root.path,
            gradleTarget: simulator ? 'iosSimulatorArm64' : 'iosArm64',
          ),
          throwsA(
            isA<XcrossError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Conflicting binaries.framework metadata'),
                contains('baseName="Device", isStatic=false'),
                contains('baseName="Simulator", isStatic=false'),
                contains('for $target'),
                contains('same literal baseName and isStatic'),
              ),
            ),
          ),
        );
      });
    }

    test('detects runnable shared module and Kotlin entry', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared', baseName: 'Shared');
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      final project = session.detectKmpProject(root.path);

      expect(project.moduleName, 'shared');
      expect(project.baseName, 'Shared');
      expect(project.entryKind, KmpEntryKind.runnableApp);
      expect(project.entryClass, 'MainViewControllerKt');
      expect(project.entrySelector, 'MainViewController');
    });

    test('detects nested included module disk path and leaf base name', () {
      final root = _fixture();
      _settings(root, 'include(":a:b")');
      _framework(root, p.join('a', 'b'));

      final project = session.detectKmpProject(root.path);

      expect(project.moduleName, 'a:b');
      expect(project.modulePath, p.join(root.path, 'a', 'b'));
      expect(project.baseName, 'B');
    });

    test('reads isStatic from the framework block', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared', baseName: 'Shared', isStatic: true);
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      expect(session.detectKmpProject(root.path).isStaticFramework, isTrue);
    });

    test('treats a framework without isStatic as dynamic', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared', baseName: 'Shared');
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      expect(session.detectKmpProject(root.path).isStaticFramework, isFalse);
    });

    // A false positive is the expensive direction: the app is then staged with
    // no framework embedded at all, and only fails once it is launched on a
    // device. `isStatic` appears outside the framework block in scripts that
    // also build an XCFramework, and in commented-out lines.
    test('ignores isStatic outside the framework block', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _rawBuildScript(root, 'shared', '''
kotlin {
  iosArm64()
  binaries.framework {
    baseName = "Shared"
  }
}

// isStatic = true
xcframework {
  isStatic = true
}
''');
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      expect(session.detectKmpProject(root.path).isStaticFramework, isFalse);
    });

    test('ignores isStatic commented out inside the framework block', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _rawBuildScript(root, 'shared', '''
kotlin {
  iosArm64()
  binaries.framework {
    baseName = "Shared"
    // isStatic = true
    /* isStatic = true */
  }
}
''');
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      expect(session.detectKmpProject(root.path).isStaticFramework, isFalse);
    });

    test('rejects conflicting isStatic across target framework blocks', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _rawBuildScript(root, 'shared', '''
kotlin {
  iosArm64 {
    binaries.framework {
      baseName = "Shared"
    }
  }
  iosSimulatorArm64 {
    binaries.framework {
      baseName = "Shared"
      isStatic = true
    }
  }
}
''');
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      for (final simulator in [false, true]) {
        expect(
          () => session.detectKmpProject(
            root.path,
            gradleTarget: simulator ? 'iosSimulatorArm64' : 'iosArm64',
          ),
          throwsA(
            isA<XcrossError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Conflicting binaries.framework metadata'),
                contains('baseName="Shared", isStatic=false'),
                contains('baseName="Shared", isStatic=true'),
                contains('separate the targets into modules'),
              ),
            ),
          ),
        );
      }
    });

    test('reads isStatic set through the property API', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _rawBuildScript(root, 'shared', '''
kotlin {
  iosArm64()
  binaries.framework {
    baseName = "Shared"
    isStatic.set(true)
  }
}
''');
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      expect(session.detectKmpProject(root.path).isStaticFramework, isTrue);
    });

    test('reads isStatic from a framework block with nested braces', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _rawBuildScript(root, 'shared', '''
kotlin {
  iosArm64()
  binaries.framework {
    baseName = "Shared"
    export(project(":core")) {
      transitive = true
    }
    isStatic = true
  }
}
''');
      _kotlinEntry(root, 'shared', file: 'MainViewController.kt');

      expect(session.detectKmpProject(root.path).isStaticFramework, isTrue);
    });

    test('parses Kotlin settings include call with multiple modules', () {
      final root = _fixture();
      _settings(root, 'include(":shared", ":other")');
      _framework(root, 'shared', baseName: 'Shared');
      _framework(root, 'other', baseName: 'Other');
      _swift(root, p.join('iosApp', 'App.swift'), 'import Shared');

      final project = session.detectKmpProject(root.path);

      expect(project.moduleName, 'shared');
    });

    test('parses Groovy settings include statement with multiple modules', () {
      final root = _fixture();
      _settings(
        root,
        "include ':shared', ':other'",
        fileName: 'settings.gradle',
      );
      _framework(root, 'shared', baseName: 'Shared');
      _framework(root, 'other', baseName: 'Other');
      _swift(root, p.join('iosApp', 'App.swift'), 'import Other');

      final project = session.detectKmpProject(root.path);

      expect(project.moduleName, 'other');
    });

    group('entry precedence', () {
      const swiftMain =
          'import SwiftUI\nimport Shared\n@main struct Demo: App { var body: some Scene { WindowGroup { Text("Hi") } } }';

      Directory both() {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _framework(root, 'shared', baseName: 'Shared');
        _kotlinEntry(root, 'shared', file: 'MainViewController.kt');
        _swift(root, p.join('iosApp', 'App.swift'), swiftMain);
        return root;
      }

      test('prefers the SwiftUI host over a Kotlin entry by default', () {
        final root = both();
        final project = session.detectKmpProject(root.path);
        expect(project.entryKind, KmpEntryKind.swiftApp);
        expect(project.swiftAppDir, p.join(root.path, 'iosApp'));
        expect(project.swiftSources, [
          p.join(root.path, 'iosApp', 'App.swift'),
        ]);
        expect(project.entryClass, isNull);
      });

      test('entry kotlin selects the Kotlin entry when both exist', () {
        final root = both();
        final project = session.detectKmpProject(
          root.path,
          entry: ComposeEntryPreference.kotlin,
        );
        expect(project.entryKind, KmpEntryKind.runnableApp);
        expect(project.entryClass, 'MainViewControllerKt');
      });

      test('entry swift without a SwiftUI host throws', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _framework(root, 'shared', baseName: 'Shared');
        _kotlinEntry(root, 'shared', file: 'MainViewController.kt');
        expect(
          () => session.detectKmpProject(
            root.path,
            entry: ComposeEntryPreference.swift,
          ),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.toString(),
              'message',
              contains('--entry swift'),
            ),
          ),
        );
      });

      test('entry kotlin without a Kotlin entry throws', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _framework(root, 'shared', baseName: 'Shared');
        _swift(root, p.join('iosApp', 'App.swift'), swiftMain);
        expect(
          () => session.detectKmpProject(
            root.path,
            entry: ComposeEntryPreference.kotlin,
          ),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.toString(),
              'message',
              contains('--entry kotlin'),
            ),
          ),
        );
      });

      test('UIKit-only Swift files do not override a Kotlin entry', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _framework(root, 'shared', baseName: 'Shared');
        _kotlinEntry(root, 'shared', file: 'MainViewController.kt');
        _swift(
          root,
          p.join('iosApp', 'ViewController.swift'),
          'import UIKit\nimport Shared\nclass ViewController: UIViewController {}',
        );
        final project = session.detectKmpProject(root.path);
        expect(project.entryKind, KmpEntryKind.runnableApp);
      });
    });

    group('SwiftPM checkouts under iosApp', () {
      const userMain =
          'import SwiftUI\nimport Lottie\n@main struct iOSApp: App { var body: some Scene { WindowGroup { ContentView() } } }';
      const lottieMain =
          'import SwiftUI\nimport Other\n@main struct ExampleApp: App { var body: some Scene { WindowGroup { Text("lottie-spm") } } }';

      Directory withCheckouts() {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _framework(root, 'shared', baseName: 'Shared');
        _swift(root, p.join('iosApp', 'iosApp', 'iOSApp.swift'), userMain);
        _swift(
          root,
          p.join('iosApp', 'iosApp', 'ContentView.swift'),
          'import SwiftUI\nimport Shared\nstruct ContentView: View { var body: some View { Text("Hi") } }',
        );
        for (final checkout in [
          p.join('iosApp', '.build', 'checkouts', 'lottie-spm'),
          p.join(
            'iosApp',
            'build',
            'SourcePackages',
            'checkouts',
            'lottie-spm',
          ),
          p.join('iosApp', 'Vendor', 'lottie-spm'),
        ]) {
          _swift(root, p.join(checkout, 'Package.swift'), '// swift-tools');
          _swift(
            root,
            p.join(checkout, 'Example', 'Example', 'ExampleApp.swift'),
            lottieMain,
          );
          _swift(
            root,
            p.join(checkout, 'Example', 'Example', 'ContentView.swift'),
            'import SwiftUI',
          );
        }
        return root;
      }

      void expectUserApp(Directory root) {
        final project = session.detectKmpProject(root.path);
        final app = p.join(root.path, 'iosApp', 'iosApp');
        expect(project.entryKind, KmpEntryKind.swiftApp);
        expect(project.swiftAppDir, app);
        expect(project.swiftSources, [
          p.join(app, 'ContentView.swift'),
          p.join(app, 'iOSApp.swift'),
        ]);
        expect(project.requiredSwiftModules, isNot(contains('Other')));
      }

      test('uses the app target sources of the xcodeproj', () {
        final root = withCheckouts();
        _swift(
          root,
          p.join('iosApp', 'iosApp.xcodeproj', 'project.pbxproj'),
          _appTargetPbxproj,
        );
        _swift(root, p.join('iosApp', 'iosApp', 'Unlisted.swift'), 'import X');
        expectUserApp(root);
      });

      test('falls back to a scan that skips checkouts and packages', () {
        expectUserApp(withCheckouts());
      });

      List<String> warnings(Directory root) {
        final files = session.fixtureRunner.host.fileSystem;
        final host = resolveSwiftHostSources(
          files,
          p.join(root.path, 'iosApp'),
        );
        return [
          ...host.warnings,
          ...KmpEntryDiscovery(files)
              .classifyEntry(p.join(root.path, 'shared'), root.path, host: host)
              .warnings,
        ];
      }

      test('warns about app target sources missing on disk', () {
        final root = withCheckouts();
        _swift(
          root,
          p.join('iosApp', 'iosApp.xcodeproj', 'project.pbxproj'),
          _appTargetPbxproj,
        );
        File(
          p.join(root.path, 'iosApp', 'iosApp', 'ContentView.swift'),
        ).deleteSync();
        expect(warnings(root), [contains('ContentView.swift')]);
      });

      test('warns when the app target lists no Swift sources', () {
        final root = withCheckouts();
        _swift(
          root,
          p.join('iosApp', 'iosApp.xcodeproj', 'project.pbxproj'),
          _appTargetPbxproj.replaceFirst('files = (B1, B2)', 'files = ()'),
        );
        expect(warnings(root), [contains('lists no Swift sources')]);
        expectUserApp(root);
      });

      test('warns when the Xcode project cannot be parsed', () {
        final root = withCheckouts();
        _swift(
          root,
          p.join('iosApp', 'iosApp.xcodeproj', 'project.pbxproj'),
          '{ not a pbxproj',
        );
        expect(warnings(root), [contains('Could not parse')]);
        expectUserApp(root);
      });

      test('warns about nested @main files it ignores', () {
        final root = withCheckouts();
        _swift(
          root,
          p.join('iosApp', 'iosApp', 'Demo', 'DemoApp.swift'),
          userMain,
        );
        expect(warnings(root), [contains('DemoApp.swift')]);
      });

      test('rejects several @main apps at the same depth', () {
        final root = withCheckouts();
        _swift(root, p.join('iosApp', 'Other', 'OtherApp.swift'), userMain);
        expect(
          () => session.detectKmpProject(root.path),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.toString(),
              'message',
              contains('multiple SwiftUI'),
            ),
          ),
        );
      });
    });

    group('nested iosApp host (#183)', () {
      const swiftMain =
          'import SwiftUI\n@main\nstruct FixtureApp: App {\n'
          '    var body: some Scene { WindowGroup { Text("Hello") } }\n}';

      /// The fixture from the issue: `app/iosApp` beside `app/shared`, with
      /// nothing but the `@main` Swift file to mark the iOS app.
      Directory nested() {
        final root = _fixture();
        _settings(root, 'include(":app:shared")');
        _framework(root, p.join('app', 'shared'), baseName: 'Shared');
        _kotlinEntry(
          root,
          p.join('app', 'shared'),
          file: 'MainViewController.kt',
        );
        _swift(
          root,
          p.join('app', 'iosApp', 'iosApp', 'iOSApp.swift'),
          swiftMain,
        );
        return root;
      }

      test('entry swift finds the nested SwiftUI host', () {
        final root = nested();
        final project = session.detectKmpProject(
          root.path,
          entry: ComposeEntryPreference.swift,
        );
        final iosApp = p.join(root.path, 'app', 'iosApp');
        expect(project.entryKind, KmpEntryKind.swiftApp);
        expect(project.iosAppDir, iosApp);
        expect(project.swiftAppDir, p.join(iosApp, 'iosApp'));
        expect(project.swiftSources, [
          p.join(iosApp, 'iosApp', 'iOSApp.swift'),
        ]);
      });

      test('auto prefers the nested SwiftUI host over the Kotlin entry', () {
        final root = nested();
        final project = session.detectKmpProject(root.path);
        expect(project.entryKind, KmpEntryKind.swiftApp);
        expect(
          project.swiftAppDir,
          p.join(root.path, 'app', 'iosApp', 'iosApp'),
        );
      });

      test('entry kotlin still selects the Kotlin entry', () {
        final root = nested();
        final project = session.detectKmpProject(
          root.path,
          entry: ComposeEntryPreference.kotlin,
        );
        expect(project.entryKind, KmpEntryKind.runnableApp);
        expect(project.iosAppDir, p.join(root.path, 'app', 'iosApp'));
      });

      test('excludes test targets and previews of the nested host', () {
        final root = nested();
        _swift(
          root,
          p.join('app', 'iosApp', 'iosAppTests', 'AppTests.swift'),
          'import XCTest\n$swiftMain',
        );
        _swift(
          root,
          p.join('app', 'iosApp', 'iosApp', 'Preview Content', 'P.swift'),
          'import Missing',
        );
        final project = session.detectKmpProject(root.path);
        expect(project.swiftSources, [
          p.join(root.path, 'app', 'iosApp', 'iosApp', 'iOSApp.swift'),
        ]);
        expect(project.requiredSwiftModules, {'SwiftUI'});
      });

      test('reads the identity from the nested app xcconfig', () {
        final root = nested();
        File(
            p.join(
              root.path,
              'app',
              'iosApp',
              'Configuration',
              'Config.xcconfig',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'PRODUCT_NAME = Nested\n'
            'PRODUCT_BUNDLE_IDENTIFIER = org.example.nested\n',
          );
        final project = session.detectKmpProject(root.path);
        expect(project.appName, 'Nested');
        expect(project.bundleId, 'org.example.nested');
      });

      test('disambiguates modules by the nested host imports', () {
        final root = _fixture();
        _settings(root, 'include(":app:shared", ":app:other")');
        _framework(root, p.join('app', 'shared'), baseName: 'Shared');
        _framework(root, p.join('app', 'other'), baseName: 'Other');
        _swift(
          root,
          p.join('app', 'iosApp', 'iosApp', 'iOSApp.swift'),
          'import Other\n$swiftMain',
        );
        expect(session.detectKmpProject(root.path).moduleName, 'app:other');
      });

      test('a root iosApp wins over a nested one', () {
        final root = nested();
        _swift(root, p.join('iosApp', 'App.swift'), swiftMain);
        final project = session.detectKmpProject(root.path);
        expect(project.iosAppDir, p.join(root.path, 'iosApp'));
        expect(project.swiftAppDir, p.join(root.path, 'iosApp'));
      });

      test('an iosApp holding only build output does not shadow it', () {
        final root = nested();
        Directory(
          p.join(root.path, 'iosApp', '.build', 'runner'),
        ).createSync(recursive: true);
        final project = session.detectKmpProject(root.path);
        expect(project.iosAppDir, p.join(root.path, 'app', 'iosApp'));
        expect(project.entryKind, KmpEntryKind.swiftApp);
      });

      test('entry swift names where it looked when there is no host', () {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _framework(root, 'shared', baseName: 'Shared');
        _kotlinEntry(root, 'shared', file: 'MainViewController.kt');
        expect(
          () => session.detectKmpProject(
            root.path,
            entry: ComposeEntryPreference.swift,
          ),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains(p.join(root.path, 'iosApp')),
                contains(p.join(root.path, '*', 'iosApp')),
              ),
            ),
          ),
        );
      });
    });

    group('configured iOS app directory', () {
      const swiftMain =
          'import SwiftUI\nimport Shared\n@main\nstruct FixtureApp: App {\n'
          '    var body: some Scene { WindowGroup { Text("Hello") } }\n}';

      /// Two candidate apps (`mobile/ios` that detection would never find and
      /// a detectable root `iosApp`), so only configuration can select the
      /// first one.
      Directory twoApps() {
        final root = _fixture();
        _settings(root, 'include(":shared")');
        _framework(root, 'shared', baseName: 'Shared');
        _kotlinEntry(root, 'shared', file: 'MainViewController.kt');
        _swift(
          root,
          p.join('mobile', 'ios', 'App', 'MobileApp.swift'),
          swiftMain,
        );
        _swift(root, p.join('iosApp', 'App.swift'), swiftMain);
        return root;
      }

      void setting(Directory root, String value) => File(
        p.join(root.path, 'xcross_project.yaml'),
      ).writeAsStringSync('ios_app_dir: $value\n');

      test('--ios-app-dir selects a folder detection does not find', () {
        final root = twoApps();
        final project = session.detectKmpProject(
          root.path,
          iosAppDir: p.join('mobile', 'ios'),
        );
        final ios = p.join(root.path, 'mobile', 'ios');
        expect(project.iosAppDir, ios);
        expect(project.entryKind, KmpEntryKind.swiftApp);
        expect(project.swiftAppDir, p.join(ios, 'App'));
        expect(project.swiftSources, [p.join(ios, 'App', 'MobileApp.swift')]);
      });

      test('accepts an absolute path', () {
        final root = twoApps();
        final ios = p.join(root.path, 'mobile', 'ios');
        expect(
          session.detectKmpProject(root.path, iosAppDir: ios).iosAppDir,
          ios,
        );
      });

      test('the ios_app_dir project setting selects it too', () {
        final root = twoApps();
        setting(root, 'mobile/ios');
        final project = session.detectKmpProject(root.path);
        expect(project.iosAppDir, p.join(root.path, 'mobile', 'ios'));
        expect(project.entryKind, KmpEntryKind.swiftApp);
      });

      test('--ios-app-dir wins over the project setting', () {
        final root = twoApps();
        setting(root, 'mobile/ios');
        expect(
          session.detectKmpProject(root.path, iosAppDir: 'iosApp').iosAppDir,
          p.join(root.path, 'iosApp'),
        );
      });

      test('reads the xcconfig identity from the configured folder', () {
        final root = twoApps();
        File(
            p.join(
              root.path,
              'mobile',
              'ios',
              'Configuration',
              'Config.xcconfig',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'PRODUCT_NAME = Mobile\n'
            'PRODUCT_BUNDLE_IDENTIFIER = org.example.mobile\n',
          );
        final project = session.detectKmpProject(
          root.path,
          iosAppDir: 'mobile/ios',
        );
        expect(project.appName, 'Mobile');
        expect(project.bundleId, 'org.example.mobile');
      });

      test('entry kotlin keeps the Kotlin entry with a configured folder', () {
        final root = twoApps();
        final project = session.detectKmpProject(
          root.path,
          iosAppDir: 'mobile/ios',
          entry: ComposeEntryPreference.kotlin,
        );
        expect(project.entryKind, KmpEntryKind.runnableApp);
        expect(project.iosAppDir, p.join(root.path, 'mobile', 'ios'));
      });

      test('a missing configured folder fails instead of falling back', () {
        final root = twoApps();
        expect(
          () => session.detectKmpProject(root.path, iosAppDir: 'mobile/oops'),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('--ios-app-dir'),
                contains(p.join(root.path, 'mobile', 'oops')),
              ),
            ),
          ),
        );
        setting(root, 'mobile/oops');
        expect(
          () => session.detectKmpProject(root.path),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.message,
              'message',
              allOf(contains('ios_app_dir'), contains('xcross_project.yaml')),
            ),
          ),
        );
      });
    });

    test('detects Swift @main app and excludes Preview Content sources', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared', baseName: 'Shared');
      _swift(
        root,
        p.join('iosApp', 'App.swift'),
        'import SwiftUI\nimport Shared\n@main struct Demo: App { var body: some Scene { WindowGroup { Text("Hi") } } }',
      );
      _swift(
        root,
        p.join('iosApp', 'Preview Content', 'Ignored.swift'),
        'import Missing',
      );

      final project = session.detectKmpProject(root.path);

      expect(project.entryKind, KmpEntryKind.swiftApp);
      expect(project.swiftAppDir, p.join(root.path, 'iosApp'));
      expect(project.swiftSources, [p.join(root.path, 'iosApp', 'App.swift')]);
      expect(project.requiredSwiftModules, {'SwiftUI', 'Shared'});
    });

    test('detects committed Compose smoke examples', () {
      final compose = session.detectKmpProject(
        p.join(_repoRoot, 'examples', 'compose_app'),
      );
      final swift = session.detectKmpProject(
        p.join(_repoRoot, 'examples', 'kmp_swift_app'),
      );
      final composeBuild = File(
        p.join(
          _repoRoot,
          'examples',
          'compose_app',
          'shared',
          'build.gradle.kts',
        ),
      ).readAsStringSync();
      final composeCatalog = File(
        p.join(
          _repoRoot,
          'examples',
          'compose_app',
          'gradle',
          'libs.versions.toml',
        ),
      ).readAsStringSync();

      expect(compose.moduleName, 'shared');
      expect(compose.baseName, 'ComposeApp');
      expect(compose.entryKind, KmpEntryKind.runnableApp);
      expect(compose.entryClass, 'MainViewControllerKt');
      expect(compose.appName, 'ComposeApp');
      expect(compose.bundleId, 'org.example.ComposeApp');
      expect(composeBuild, contains('implementation(libs.compose.material3)'));
      expect(composeCatalog, contains('material3 = "1.9.0"'));
      expect(
        composeCatalog,
        contains(
          'compose-material3 = { module = "org.jetbrains.compose.material3:material3", version.ref = "material3" }',
        ),
      );
      expect(swift.moduleName, 'shared');
      expect(swift.baseName, 'Shared');
      expect(swift.entryKind, KmpEntryKind.swiftApp);
      expect(swift.swiftSources, [
        p.join(
          _repoRoot,
          'examples',
          'kmp_swift_app',
          'iosApp',
          'KmpSwiftApp',
          'KmpSwiftApp.swift',
        ),
      ]);
      expect(swift.appName, 'KmpSwiftApp');
      expect(swift.bundleId, 'org.example.KmpSwiftApp');
    });

    test('detects framework only module when no app entry exists', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared');

      final project = session.detectKmpProject(root.path);

      expect(project.entryKind, KmpEntryKind.frameworkOnly);
      expect(project.entryClass, isNull);
      expect(project.entrySelector, isNull);
    });

    test('throws when no iOS framework module exists', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      Directory(p.join(root.path, 'shared')).createSync(recursive: true);
      File(
        p.join(root.path, 'shared', 'build.gradle.kts'),
      ).writeAsStringSync('kotlin { jvm() }');

      expect(
        () => session.detectKmpProject(root.path),
        throwsA(isA<XcrossError>()),
      );
    });

    test(
      'throws ambiguity error for two matching modules without Swift import',
      () {
        final root = _fixture();
        _settings(root, 'include(":shared")\ninclude(":other")');
        _framework(root, 'shared', baseName: 'Shared');
        _framework(root, 'other', baseName: 'Other');

        expect(
          () => session.detectKmpProject(root.path),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.message,
              'message',
              contains('multiple'),
            ),
          ),
        );
      },
    );

    test(
      'throws ambiguity error for conflicting imports across Swift files',
      () {
        final root = _fixture();
        _settings(root, 'include(":shared")\ninclude(":other")');
        _framework(root, 'shared', baseName: 'Shared');
        _framework(root, 'other', baseName: 'Other');
        _swift(
          root,
          p.join('iosApp', 'App.swift'),
          'import SwiftUI\nimport Shared',
        );
        _swift(root, p.join('iosApp', 'Feature.swift'), 'import Other');

        expect(
          () => session.detectKmpProject(root.path),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.message,
              'message',
              contains('multiple'),
            ),
          ),
        );
      },
    );

    test('ignores preview and test Swift imports when disambiguating', () {
      final root = _fixture();
      _settings(root, 'include(":shared")\ninclude(":other")');
      _framework(root, 'shared', baseName: 'Shared');
      _framework(root, 'other', baseName: 'Other');
      _swift(root, p.join('iosApp', 'App.swift'), 'import Shared');
      _swift(
        root,
        p.join('iosApp', 'Preview Content', 'Preview.swift'),
        'import Other',
      );
      _swift(
        root,
        p.join('iosApp', 'AppTests', 'AppTests.swift'),
        'import Other',
      );

      final project = session.detectKmpProject(root.path);

      expect(project.moduleName, 'shared');
    });

    test('detects Swift app with arbitrary SDK imports and conditionals', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared', baseName: 'Shared');
      _swift(
        root,
        p.join('iosApp', 'App.swift'),
        'import SwiftUI\nimport CoreMotion\nimport AVFoundation\n'
        'import MapKit\nimport FirebaseCore\nimport Shared\n'
        '#if canImport(UIKit)\nimport UIKit\n#endif\n'
        '// import Hidden\n'
        '@main\nstruct Demo: App { var body: some Scene { WindowGroup { Text("Hi") } } }',
      );

      final project = session.detectKmpProject(root.path);

      expect(project.entryKind, KmpEntryKind.swiftApp);
      expect(project.requiredSwiftModules, {
        'SwiftUI',
        'CoreMotion',
        'AVFoundation',
        'MapKit',
        'FirebaseCore',
        'Shared',
      });
      expect(
        project.swiftImports
            .singleWhere((i) => i.module == 'UIKit')
            .conditional,
        isTrue,
      );
    });

    test('Swift import disambiguation is exact and ignores comments', () {
      final root = _fixture();
      _settings(root, 'include(":shared")\ninclude(":other")');
      _framework(root, 'shared', baseName: 'Shared');
      _framework(root, 'other', baseName: 'Other');
      _swift(
        root,
        p.join('iosApp', 'App.swift'),
        'import SharedUI\n// import Shared\nimport Other',
      );

      expect(session.detectKmpProject(root.path).moduleName, 'other');
    });

    test('resolves identity from explicit options before xcconfig', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared');
      _xcconfig(
        root,
        productName: 'Config App',
        bundleId: 'org.example.config',
      );

      final project = session.detectKmpProject(
        root.path,
        bundleId: 'org.example.cli',
        appName: 'CLI App',
      );

      expect(project.bundleId, 'org.example.cli');
      expect(project.appName, 'CLI App');
      expect(project.appNameOverridden, isTrue);
    });

    test('ignores a blank --app-name and trims a padded one', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared');
      _xcconfig(
        root,
        productName: 'Config App',
        bundleId: 'org.example.config',
      );

      for (final blank in ['', '   ']) {
        final project = session.detectKmpProject(root.path, appName: blank);

        expect(project.appName, 'Config App');
        expect(project.appNameOverridden, isFalse);
      }

      final padded = session.detectKmpProject(root.path, appName: '  CLI App ');

      expect(padded.appName, 'CLI App');
      expect(padded.appNameOverridden, isTrue);
    });

    test('resolves identity from xcconfig before sanitized root defaults', () {
      final root = _fixture(name: 'My Root App!');
      _settings(root, 'include(":shared")');
      _framework(root, 'shared');
      _xcconfig(
        root,
        productName: 'Config App',
        bundleId: 'org.example.config',
      );

      final project = session.detectKmpProject(root.path);

      expect(project.bundleId, 'org.example.config');
      expect(project.appName, 'Config App');
      expect(project.appNameOverridden, isFalse);
    });

    test('reads the app target settings of the build configuration', () {
      final root = _fixture();
      _settings(root, 'include(":shared")');
      _framework(root, 'shared');
      final xcodeproj = Directory(
        p.join(root.path, 'iosApp', 'iosApp.xcodeproj'),
      )..createSync(recursive: true);
      File(p.join(xcodeproj.path, 'project.pbxproj')).writeAsStringSync(r'''
{
	objects = {
		P1 = {isa = PBXProject; buildConfigurationList = PL; targets = (T1);};
		PL = {isa = XCConfigurationList; buildConfigurations = (PD, PR);};
		PD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {ORG = org.example;};};
		PR = {isa = XCBuildConfiguration; name = Release; buildSettings = {ORG = org.example;};};
		T1 = {isa = PBXNativeTarget; name = iosApp; productType = "com.apple.product-type.application"; buildConfigurationList = TL;};
		TL = {isa = XCConfigurationList; buildConfigurations = (TD, TR);};
		TD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {PRODUCT_BUNDLE_IDENTIFIER = "${ORG}.debug";};};
		TR = {isa = XCBuildConfiguration; name = Release; buildSettings = {PRODUCT_BUNDLE_IDENTIFIER = "$(ORG).app";};};
	};
	rootObject = P1;
}
''');

      final debug = session.detectKmpProject(root.path);
      final release = session.detectKmpProject(
        root.path,
        configuration: ComposeConfiguration.release,
      );

      expect(debug.bundleId, 'org.example.debug');
      expect(release.bundleId, 'org.example.app');
      expect(release.appName, 'iosApp');
    });

    test('resolves identity from sanitized root directory defaults', () {
      final root = _fixture(name: 'My Root App!');
      _settings(root, 'include(":shared")');
      _framework(root, 'shared');

      final project = session.detectKmpProject(root.path);

      expect(project.bundleId, 'com.example.myrootapp');
      expect(project.appName, 'My Root App');
    });
  });
}

final String _repoRoot = Directory.fromUri(
  Isolate.resolvePackageUriSync(Uri.parse('package:xcross/'))!,
).parent.parent.parent.path;

Directory _fixture({String name = 'kmp_project'}) {
  final parent = Directory.systemTemp.createTempSync('xcross_fixture_');
  final root = Directory(p.join(parent.path, name))
    ..createSync(recursive: true);
  addTearDown(() => parent.deleteSync(recursive: true));
  return root;
}

void _settings(
  Directory root,
  String content, {
  String fileName = 'settings.gradle.kts',
}) {
  File(p.join(root.path, fileName)).writeAsStringSync(content);
}

void _framework(
  Directory root,
  String module, {
  String? baseName,
  bool isStatic = false,
}) {
  final dir = Directory(p.join(root.path, module))..createSync(recursive: true);
  File(p.join(dir.path, 'build.gradle.kts')).writeAsStringSync('''
kotlin {
  iosArm64()
  binaries.framework {
    ${baseName == null ? '' : 'baseName = "$baseName"'}
    ${isStatic ? 'isStatic = true' : ''}
  }
}
''');
}

/// Writes a module build script verbatim, for the shapes [_framework]'s
/// template cannot express.
void _rawBuildScript(Directory root, String module, String content) {
  final dir = Directory(p.join(root.path, module))..createSync(recursive: true);
  File(p.join(dir.path, 'build.gradle.kts')).writeAsStringSync(content);
}

void _kotlinEntry(Directory root, String module, {required String file}) {
  final dir = Directory(p.join(root.path, module, 'src', 'iosMain', 'kotlin'))
    ..createSync(recursive: true);
  File(p.join(dir.path, file)).writeAsStringSync('''
import androidx.compose.ui.window.ComposeUIViewController
fun MainViewController() = ComposeUIViewController { }
''');
}

void _swift(Directory root, String relativePath, String content) {
  final file = File(p.join(root.path, relativePath));
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
}

void _xcconfig(
  Directory root, {
  required String productName,
  required String bundleId,
}) {
  final dir = Directory(p.join(root.path, 'iosApp', 'Configuration'))
    ..createSync(recursive: true);
  File(p.join(dir.path, 'Config.xcconfig')).writeAsStringSync('''
PRODUCT_NAME = $productName
PRODUCT_BUNDLE_IDENTIFIER = $bundleId
''');
}

const _appTargetPbxproj = r'''
// !$*UTF8*$!
{
	archiveVersion = 1;
	objectVersion = 56;
	objects = {
		P1 = {isa = PBXProject; mainGroup = G0; targets = (T1);};
		G0 = {isa = PBXGroup; children = (G1); sourceTree = "<group>";};
		G1 = {isa = PBXGroup; children = (F1, F2); path = iosApp; sourceTree = "<group>";};
		F1 = {isa = PBXFileReference; path = iOSApp.swift; sourceTree = "<group>";};
		F2 = {isa = PBXFileReference; path = ContentView.swift; sourceTree = "<group>";};
		B1 = {isa = PBXBuildFile; fileRef = F1;};
		B2 = {isa = PBXBuildFile; fileRef = F2;};
		S1 = {isa = PBXSourcesBuildPhase; files = (B1, B2);};
		T1 = {isa = PBXNativeTarget; name = iosApp; productType = "com.apple.product-type.application"; buildPhases = (S1);};
	};
	rootObject = P1;
}
''';
