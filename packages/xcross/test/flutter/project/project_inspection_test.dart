// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// `xcross inspect project` behavior tests.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/command_runner.dart';
import 'package:cli_kit/composition/native_host.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cli/basic/inspect_command.dart';
import 'package:xcross/src/shared/cli/basic/inspect_project_command.dart';
import 'package:xcross/src/shared/flutter/project/project_inspection.dart';

String _plist(String body) =>
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<plist version="1.0">\n<dict>\n$body</dict>\n</plist>\n';

Uint8List _binaryPlist(Map<String, Object> values) {
  final data = PropertyListSerialization.dataWithPropertyList(values);
  return Uint8List.sublistView(data);
}

String _config(String id, String name, Map<String, String> settings) =>
    '\t\t$id /* $name */ = {\n'
    '\t\t\tisa = XCBuildConfiguration;\n'
    '\t\t\tbuildSettings = {\n'
    '${settings.entries.map((e) => '\t\t\t\t${e.key} = ${e.value};\n').join()}'
    '\t\t\t};\n'
    '\t\t\tname = $name;\n'
    '\t\t};\n';

/// A Flutter-like pbxproj: Runner (app) and RunnerTests, three configs each,
/// plus optional extra native targets (extensions, frameworks, libraries).
String _pbxproj({
  Map<String, String> app = const {},
  Map<String, String> release = const {},
  Map<String, String> projectSettings = const {},
  String tests = 'com.example.app.RunnerTests',
  String projectTarget = '12.0',
  List<({String id, String name, String productType, String bundleId})>
      extraTargets =
      const [],
}) {
  Map<String, String> appSettings(Map<String, String> extra) => {
    'PRODUCT_BUNDLE_IDENTIFIER': 'com.example.app',
    'DEVELOPMENT_TEAM': 'TEAM123456',
    'CODE_SIGN_STYLE': 'Automatic',
    'IPHONEOS_DEPLOYMENT_TARGET': '16.0',
    'CODE_SIGN_ENTITLEMENTS': 'Runner/Runner.entitlements',
    ...app,
    ...extra,
  };
  final targetIds = ['T1', 'T2', for (final target in extraTargets) target.id];
  final extraBlocks = StringBuffer();
  for (final target in extraTargets) {
    final listId = 'L_${target.id}';
    final cfgId = 'C_${target.id}';
    extraBlocks
      ..write(
        '\t\t${target.id} = {\n\t\t\tisa = PBXNativeTarget;\n'
        '\t\t\tname = "${target.name}";\n'
        '\t\t\tbuildConfigurationList = $listId;\n'
        '\t\t\tproductType = "${target.productType}";\n\t\t};\n',
      )
      ..write(
        '\t\t$listId = {\n\t\t\tisa = XCConfigurationList;\n'
        '\t\t\tbuildConfigurations = (\n\t\t\t\t$cfgId,\n\t\t\t);\n\t\t};\n',
      )
      ..write(
        _config(cfgId, 'Release', {
          'PRODUCT_BUNDLE_IDENTIFIER': target.bundleId,
        }),
      );
  }
  final rootSettings = {
    'IPHONEOS_DEPLOYMENT_TARGET': projectTarget,
    ...projectSettings,
  };
  return '// !\$*UTF8*\$!\n{\n'
      '\tarchiveVersion = 1;\n\tobjectVersion = 54;\n\tobjects = {\n'
      '\t\tP0 = {\n\t\t\tisa = PBXProject;\n'
      '\t\t\tbuildConfigurationList = PL;\n'
      '\t\t\ttargets = (\n'
      '${targetIds.map((id) => '\t\t\t\t$id,\n').join()}'
      '\t\t\t);\n\t\t};\n'
      '\t\tPL = {\n\t\t\tisa = XCConfigurationList;\n'
      '\t\t\tbuildConfigurations = (\n\t\t\t\tPD,\n\t\t\t\tPR,\n\t\t\t);\n\t\t};\n'
      '${_config('PD', 'Debug', rootSettings)}'
      '${_config('PR', 'Release', rootSettings)}'
      '\t\tT1 = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tname = Runner;\n'
      '\t\t\tbuildConfigurationList = L1;\n'
      '\t\t\tproductType = "com.apple.product-type.application";\n\t\t};\n'
      '\t\tL1 = {\n\t\t\tisa = XCConfigurationList;\n'
      '\t\t\tbuildConfigurations = (\n\t\t\t\tA1,\n\t\t\t\tA2,\n\t\t\t\tA3,\n'
      '\t\t\t);\n\t\t};\n'
      '${_config('A1', 'Debug', appSettings(const {}))}'
      '${_config('A2', 'Release', appSettings(release))}'
      '${_config('A3', 'Profile', appSettings(const {}))}'
      '\t\tT2 = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tname = RunnerTests;\n'
      '\t\t\tbuildConfigurationList = L2;\n'
      '\t\t\tproductType = "com.apple.product-type.bundle.unit-test";\n\t\t};\n'
      '\t\tL2 = {\n\t\t\tisa = XCConfigurationList;\n'
      '\t\t\tbuildConfigurations = (\n\t\t\t\tB1,\n\t\t\t\tB2,\n\t\t\t);\n\t\t};\n'
      '${_config('B1', 'Debug', {'PRODUCT_BUNDLE_IDENTIFIER': tests})}'
      '${_config('B2', 'Release', {'PRODUCT_BUNDLE_IDENTIFIER': tests})}'
      '$extraBlocks'
      '\t};\n\trootObject = P0;\n}\n';
}

const _info =
    '\t<key>CFBundleIdentifier</key>\n'
    '\t<string>\$(PRODUCT_BUNDLE_IDENTIFIER)</string>\n'
    '\t<key>CFBundleShortVersionString</key>\n'
    '\t<string>\$(FLUTTER_BUILD_NAME)</string>\n'
    '\t<key>CFBundleVersion</key>\n'
    '\t<string>\$(FLUTTER_BUILD_NUMBER)</string>\n';

String _googlePlist({
  String bundle = 'com.example.app',
  String app = '1:111:ios:aaa',
  String project = 'demo-project',
  String apiKey = 'AIzaPLISTKEY000',
}) => _plist(
  '\t<key>API_KEY</key>\n\t<string>$apiKey</string>\n'
  '\t<key>GCM_SENDER_ID</key>\n\t<string>111</string>\n'
  '\t<key>BUNDLE_ID</key>\n\t<string>$bundle</string>\n'
  '\t<key>PROJECT_ID</key>\n\t<string>$project</string>\n'
  '\t<key>STORAGE_BUCKET</key>\n\t<string>$project.appspot.com</string>\n'
  '\t<key>GOOGLE_APP_ID</key>\n\t<string>$app</string>\n',
);

String _options({
  String bundle = 'com.example.app',
  String app = '1:111:ios:aaa',
  String apiKey = 'AIzaPLISTKEY000',
}) =>
    "import 'package:firebase_core/firebase_core.dart';\n\n"
    'class DefaultFirebaseOptions {\n'
    '  static const FirebaseOptions android = FirebaseOptions(\n'
    "    apiKey: 'AIzaANDROID',\n"
    "    appId: '1:111:android:bbb',\n"
    "    messagingSenderId: '111',\n"
    "    projectId: 'demo-project',\n"
    '  );\n\n'
    '  static const FirebaseOptions ios = FirebaseOptions(\n'
    "    apiKey: '$apiKey',\n"
    "    appId: '$app',\n"
    "    messagingSenderId: '111',\n"
    "    projectId: 'demo-project',\n"
    "    storageBucket: 'demo-project.appspot.com',\n"
    "    iosBundleId: '$bundle',\n"
    '  );\n'
    '}\n';

String _firebaseJson(String app) =>
    '{"flutter":{"platforms":{"android":{"default":{"projectId":"demo-project",'
    '"appId":"1:111:android:bbb"}},"ios":{"default":{"projectId":"demo-project",'
    '"appId":"$app","fileOutput":"ios/Runner/GoogleService-Info.plist"}},'
    '"dart":{"lib/firebase_options.dart":{"projectId":"demo-project",'
    '"configurations":{"android":"1:111:android:bbb","ios":"$app"}}}}}}\n';

void main() {
  late Directory root;
  late StringBuffer out;
  late List<String> verboseLogs;

  setUp(() {
    root = Directory.systemTemp.createTempSync('project-inspect-');
    out = StringBuffer();
    verboseLogs = [];
  });
  tearDown(() => root.deleteSync(recursive: true));

  void write(String relative, String text) {
    final file = File(p.joinAll([root.path, ...relative.split('/')]));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(text);
  }

  void writeBytes(String relative, Uint8List bytes) {
    final file = File(p.joinAll([root.path, ...relative.split('/')]));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes);
  }

  /// A healthy project with push and Firebase.
  void project({String pbx = '', String? info}) {
    write('pubspec.yaml', 'name: app\nversion: 1.2.3+7\n');
    write(
      'ios/Runner.xcodeproj/project.pbxproj',
      pbx.isEmpty ? _pbxproj() : pbx,
    );
    write('ios/Runner/Info.plist', _plist(info ?? _info));
    write('ios/Podfile', "platform :ios, '16.0'\n");
    write(
      'ios/Runner/Runner.entitlements',
      _plist('\t<key>aps-environment</key>\n\t<string>development</string>\n'),
    );
    write('ios/Runner/GoogleService-Info.plist', _googlePlist());
    write('lib/firebase_options.dart', _options());
    write('firebase.json', _firebaseJson('1:111:ios:aaa'));
  }

  ProjectInspection inspect() {
    final fileSystem = detectPlatformHost().fileSystem;
    return ProjectInspector(
      fileSystem: fileSystem,
      paths: p.context,
      projectRoot: root.path,
      pbxReader: PbxProjectReader(fileSystem, p.context),
      logVerbose: verboseLogs.add,
    ).inspect();
  }

  InspectItem item(String id) => inspect().items.singleWhere((i) => i.id == id);

  CommandRunner<void> buildCommandRunner() {
    final fileSystem = detectPlatformHost().fileSystem;
    return CommandRunner<void>('xcross', 'test')..addCommand(
      InspectCommand(
        fileSystem: fileSystem,
        write: out.write,
        subcommands: [
          InspectProjectCommand(
            fileSystem: fileSystem,
            paths: p.context,
            pbxReader: PbxProjectReader(fileSystem, p.context),
            projectRoot: () => root.path,
            write: out.write,
            logVerbose: verboseLogs.add,
          ),
        ],
      ),
    );
  }

  Future<Map<String, Object?>> runJson() async {
    out.clear();
    await buildCommandRunner().run(['inspect', 'project', '--json']);
    return jsonDecode(out.toString().trim()) as Map<String, Object?>;
  }

  Future<String> runText() async {
    out.clear();
    await buildCommandRunner().run(['inspect', 'project']);
    return out.toString();
  }

  group('inspect project reads the iOS setup', () {
    test('a healthy project has no problems and names every value', () async {
      project();
      final json = await runJson();
      expect(json['type'], 'project_inspect');
      expect(json['bundleId'], 'com.example.app');
      expect(json['teamId'], 'TEAM123456');
      expect(json['version'], '1.2.3');
      expect(json['build'], 7);
      expect(json['errors'], 0);
      expect(json['warnings'], 0);
      expect(item('deployment_target').value, '16.0');
      expect(item('signing').value, 'Automatic');
      expect(item('aps_environment').value, 'development');
      expect(item('firebase_app_id').value, '1:111:ios:aaa');
      expect(item('firebase_project').value, 'demo-project');
      final key = item('firebase_api_key');
      expect(key.secret, isTrue);
      expect(key.displayValue, 'AIz…000');
      expect(item('bundle_id').path, 'ios/Runner.xcodeproj/project.pbxproj');
    });

    test(
      'text output formats groups, status marks, and summary line',
      () async {
        project();
        final text = await runText();
        expect(text, contains('App\n'));
        expect(text, contains('ok   Bundle ID'));
        expect(text, contains('com.example.app'));
        expect(text, contains('Push notifications\n'));
        expect(text, contains('Firebase (iOS app)\n'));
        expect(text, contains('AIz…000'));
        expect(text, isNot(contains('AIzaPLISTKEY000')));
        expect(text, endsWith('Ready.\n'));
      },
    );

    test(
      'text output reports problem and warning counts and exits 0',
      () async {
        project(
          pbx: _pbxproj(
            release: const {'PRODUCT_BUNDLE_IDENTIFIER': 'com.example.store'},
            tests: 'com.other.tests',
          ),
        );
        final text = await runText();
        expect(text, contains('FAIL Bundle ID'));
        expect(text, contains('warn RunnerTests bundle ID'));
        expect(text, endsWith('3 problems, 1 warning.\n'));
      },
    );

    test(
      r'$(inherited) deployment target resolves from the project configuration',
      () {
        project(
          pbx: _pbxproj(
            app: const {'IPHONEOS_DEPLOYMENT_TARGET': r'"$(inherited)"'},
          ),
        );
        write('ios/Podfile', "platform :ios, '17.0'\n");
        final lower = item('deployment_target');
        expect(lower.value, '12.0');
        expect(lower.status, InspectStatus.error);
        expect(lower.code, 'deployment_target.podfile_higher');

        write(
          'ios/Runner.xcodeproj/project.pbxproj',
          _pbxproj(
            app: const {'IPHONEOS_DEPLOYMENT_TARGET': r'"$(inherited)"'},
            projectTarget: '17.0',
          ),
        );
        final matching = item('deployment_target');
        expect(matching.value, '17.0');
        expect(matching.status, InspectStatus.ok);
        expect(matching.code, isNull);
      },
    );

    test(
      'flavored projects without a literal Release config resolve settings',
      () {
        const flavoredPbx = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 54;
  objects = {
    P0 = {
      isa = PBXProject;
      buildConfigurationList = PL;
      targets = (T1);
    };
    PL = {
      isa = XCConfigurationList;
      buildConfigurations = (PD, PR, SD, SR);
    };
    PD = {
      isa = XCBuildConfiguration;
      buildSettings = {
        DEVELOPMENT_TEAM = PROJTEAM01;
        CODE_SIGN_STYLE = Manual;
        IPHONEOS_DEPLOYMENT_TARGET = 15.0;
      };
      name = "Debug-dev";
    };
    PR = {
      isa = XCBuildConfiguration;
      buildSettings = {
        DEVELOPMENT_TEAM = PROJTEAM01;
        CODE_SIGN_STYLE = Manual;
        IPHONEOS_DEPLOYMENT_TARGET = 16.0;
      };
      name = "Release-dev";
    };
    SD = {
      isa = XCBuildConfiguration;
      buildSettings = {
        DEVELOPMENT_TEAM = PROJTEAM01;
        CODE_SIGN_STYLE = Manual;
        IPHONEOS_DEPLOYMENT_TARGET = 15.0;
      };
      name = "Debug-prod";
    };
    SR = {
      isa = XCBuildConfiguration;
      buildSettings = {
        DEVELOPMENT_TEAM = PROJTEAM01;
        CODE_SIGN_STYLE = Manual;
        IPHONEOS_DEPLOYMENT_TARGET = 16.0;
      };
      name = "Release-prod";
    };
    T1 = {
      isa = PBXNativeTarget;
      name = Runner;
      buildConfigurationList = L1;
      productType = "com.apple.product-type.application";
    };
    L1 = {
      isa = XCConfigurationList;
      buildConfigurations = (A1, A2, A3, A4);
    };
    A1 = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.app.dev;
        IPHONEOS_DEPLOYMENT_TARGET = "$(inherited)";
      };
      name = "Debug-dev";
    };
    A2 = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.app.dev;
        IPHONEOS_DEPLOYMENT_TARGET = "$(inherited)";
      };
      name = "Release-dev";
    };
    A3 = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
        IPHONEOS_DEPLOYMENT_TARGET = "$(inherited)";
      };
      name = "Debug-prod";
    };
    A4 = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
        IPHONEOS_DEPLOYMENT_TARGET = "$(inherited)";
      };
      name = "Release-prod";
    };
  };
  rootObject = P0;
}
''';
        project(pbx: flavoredPbx);
        write('ios/Podfile', "platform :ios, '16.0'\n");

        final bundle = item('bundle_id');
        expect(bundle.status, InspectStatus.ok);
        expect(bundle.code, isNull);
        expect(item('team_id').value, 'PROJTEAM01');
        expect(item('signing').value, 'Manual');
        final target = item('deployment_target');
        expect(target.value, '16.0');
        expect(target.status, InspectStatus.ok);
      },
    );

    test('respects custom INFOPLIST_FILE and semver pre-release versions', () {
      project(
        pbx: _pbxproj(
          app: const {'INFOPLIST_FILE': r'"$(TARGET_NAME)/Custom-Info.plist"'},
        ),
      );
      write('pubspec.yaml', 'name: app\nversion: 1.2.3-beta.1+42\n');
      File(p.join(root.path, 'ios', 'Runner', 'Info.plist')).deleteSync();
      write(
        'ios/Runner/Custom-Info.plist',
        _plist(
          '$_info\t<key>UIBackgroundModes</key>\n'
          '\t<array><string>remote-notification</string></array>\n'
          '\t<key>CustomClientID</key>\n\t<string>cid-99</string>\n',
        ),
      );

      final report = inspect();
      expect(report.version, '1.2.3-beta.1');
      expect(report.build, 42);
      expect(item('version').value, '1.2.3-beta.1 (42)');
      expect(item('version').status, InspectStatus.ok);
      expect(item('background_mode').value, 'remote-notification');
      expect(item('background_mode').path, 'ios/Runner/Custom-Info.plist');
      expect(item('info_customclientid').path, 'ios/Runner/Custom-Info.plist');
    });

    test(r'recognizes ${VAR} build variable syntax', () {
      project(
        pbx: _pbxproj(
          app: const {'PRODUCT_BUNDLE_IDENTIFIER': r'"${APP_BUNDLE_ID}"'},
        ),
        info:
            '\t<key>CFBundleIdentifier</key>\n'
            '\t<string>\${PRODUCT_BUNDLE_IDENTIFIER}</string>\n'
            '\t<key>CFBundleShortVersionString</key>\n'
            '\t<string>\${FLUTTER_BUILD_NAME}</string>\n'
            '\t<key>CFBundleVersion</key>\n'
            '\t<string>\${FLUTTER_BUILD_NUMBER}</string>\n',
      );
      expect(item('bundle_id').status, InspectStatus.warning);
      expect(item('bundle_id').code, 'bundle_id.variable');
      expect(item('version').status, InspectStatus.ok);
    });
  });

  group('inspect project detects upload-blocking issues', () {
    test(
      'configurations with different bundle IDs never print literal null',
      () {
        const pbxWithUnsetProfile = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 54;
  objects = {
    P0 = {
      isa = PBXProject;
      buildConfigurationList = PL;
      targets = (T1);
    };
    PL = {
      isa = XCConfigurationList;
      buildConfigurations = (PR);
    };
    PR = {
      isa = XCBuildConfiguration;
      buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 16.0; };
      name = Release;
    };
    T1 = {
      isa = PBXNativeTarget;
      name = Runner;
      buildConfigurationList = L1;
      productType = "com.apple.product-type.application";
    };
    L1 = {
      isa = XCConfigurationList;
      buildConfigurations = (A1, A2, A3);
    };
    A1 = {
      isa = XCBuildConfiguration;
      buildSettings = { PRODUCT_BUNDLE_IDENTIFIER = com.example.app; };
      name = Debug;
    };
    A2 = {
      isa = XCBuildConfiguration;
      buildSettings = { PRODUCT_BUNDLE_IDENTIFIER = com.example.store; };
      name = Release;
    };
    A3 = {
      isa = XCBuildConfiguration;
      buildSettings = {};
      name = Profile;
    };
  };
  rootObject = P0;
}
''';
        project(pbx: pbxWithUnsetProfile);
        final id = item('bundle_id');
        expect(id.value, 'com.example.store');
        expect(id.status, InspectStatus.error);
        expect(id.code, 'bundle_id.configs_differ');
        expect(id.message, contains('Debug com.example.app'));
        expect(id.message, contains('Release com.example.store'));
        expect(id.message, isNot(contains('null')));
      },
    );

    test(
      'only app extensions require the app bundle prefix; frameworks do not',
      () {
        project(
          pbx: _pbxproj(
            tests: 'com.other.tests',
            extraTargets: const [
              (
                id: 'T3',
                name: 'ShareExtension',
                productType: 'com.apple.product-type.app-extension',
                bundleId: 'com.other.share',
              ),
              (
                id: 'T4',
                name: 'WidgetExtension',
                productType: 'com.apple.product-type.app-extension',
                bundleId: 'com.example.app.widget',
              ),
              (
                id: 'T5',
                name: 'SharedKit',
                productType: 'com.apple.product-type.framework',
                bundleId: 'org.vendor.SharedKit',
              ),
              (
                id: 'T6',
                name: 'NativeLib',
                productType: 'com.apple.product-type.library.static',
                bundleId: 'org.vendor.NativeLib',
              ),
            ],
          ),
        );

        final tests = item('target_runnertests');
        expect(tests.status, InspectStatus.warning);
        expect(tests.code, 'bundle_id.target_outside');

        final badExtension = item('target_shareextension');
        expect(badExtension.status, InspectStatus.error);
        expect(badExtension.code, 'bundle_id.target_outside');

        final okExtension = item('target_widgetextension');
        expect(okExtension.status, InspectStatus.ok);
        expect(okExtension.code, isNull);

        final framework = item('target_sharedkit');
        expect(framework.status, InspectStatus.info);
        expect(framework.code, isNull);

        final library = item('target_nativelib');
        expect(library.status, InspectStatus.info);
        expect(library.code, isNull);
      },
    );

    test('Firebase for another bundle ID or another app', () {
      project();
      write(
        'ios/Runner/GoogleService-Info.plist',
        _googlePlist(bundle: 'com.example.old', app: '1:111:ios:old'),
      );
      expect(item('plist_bundle_id').code, 'firebase.bundle_mismatch');
      final app = item('firebase_app_id');
      expect(app.status, InspectStatus.error);
      expect(app.code, 'firebase.app_mismatch');
      expect(app.message, contains('1:111:ios:old'));
      expect(app.message, contains('1:111:ios:aaa'));
    });

    test('firebase.json naming another iOS app', () {
      project();
      write('firebase.json', _firebaseJson('1:111:ios:zzz'));
      expect(item('firebase_app_id').code, 'firebase.app_mismatch');
    });

    test('multi-flavor firebase.json containing the app ID does not error', () {
      project();
      write(
        'firebase.json',
        '{"flutter":{"platforms":{"ios":{"buildConfigurations":{'
            '"Debug-dev":{"projectId":"demo-dev","appId":"1:111:ios:dev"},'
            '"Release-prod":{"projectId":"demo-project","appId":"1:111:ios:aaa"}'
            '}}}}}\n',
      );
      final app = item('firebase_app_id');
      expect(app.status, InspectStatus.ok);
      expect(app.code, isNull);
    });

    test('Firebase fallback items attribute the actual source path', () {
      project();
      File(
        p.join(root.path, 'ios', 'Runner', 'GoogleService-Info.plist'),
      ).deleteSync();
      expect(item('plist').code, 'firebase.no_plist');
      expect(item('firebase_app_id').path, 'lib/firebase_options.dart');
      expect(item('sender_id').path, 'lib/firebase_options.dart');
      expect(item('storage_bucket').path, 'lib/firebase_options.dart');

      File(p.join(root.path, 'lib', 'firebase_options.dart')).deleteSync();
      expect(item('firebase_app_id').path, 'firebase.json');
    });

    test(
      'push expands CODE_SIGN_ENTITLEMENTS, skips unlinked warning when absent, '
      'and ignores commented firebase_messaging',
      () {
        project(
          pbx: _pbxproj(
            app: const {
              'CODE_SIGN_ENTITLEMENTS':
                  r'"$(TARGET_NAME)/$(CONFIGURATION).entitlements"',
            },
          ),
        );
        File(
          p.join(root.path, 'ios', 'Runner', 'Runner.entitlements'),
        ).deleteSync();
        write(
          'ios/Runner/Release.entitlements',
          _plist(
            '\t<key>aps-environment</key>\n\t<string>production</string>\n',
          ),
        );
        expect(item('aps_environment').value, 'production');
        expect(item('aps_environment').path, 'ios/Runner/Release.entitlements');

        // Commented-out firebase_messaging must not trigger the Push group.
        File(
          p.join(root.path, 'ios', 'Runner', 'Release.entitlements'),
        ).deleteSync();
        write(
          'pubspec.yaml',
          'name: app\nversion: 1.2.3+7\n# firebase_messaging: ^15.0.0\n',
        );
        expect(inspect().groups.where((g) => g.id == 'push'), isEmpty);

        // Real firebase_messaging with no entitlements file: no unlinked warning.
        write(
          'pubspec.yaml',
          'name: app\nversion: 1.2.3+7\ndependencies:\n'
              '  firebase_messaging: any\n',
        );
        write(
          'ios/Runner.xcodeproj/project.pbxproj',
          _pbxproj(app: const {'CODE_SIGN_ENTITLEMENTS': '""'}),
        );
        final report = inspect();
        expect(
          report.items.singleWhere((i) => i.id == 'aps_environment').code,
          'push.no_entitlement',
        );
        expect(
          report.items.where((i) => i.code == 'push.entitlements_not_linked'),
          isEmpty,
        );

        // When an unlinked entitlements file exists on disk, warn accurately.
        write(
          'ios/Runner/Runner.entitlements',
          _plist(
            '\t<key>aps-environment</key>\n\t<string>development</string>\n',
          ),
        );
        final unlinked = item('entitlements_linked');
        expect(unlinked.status, InspectStatus.warning);
        expect(unlinked.code, 'push.entitlements_not_linked');
        expect(unlinked.message, isNot(contains('reads it anyway')));
      },
    );

    test('hard-coded Info.plist version and missing iOS app target', () {
      project(
        info:
            '\t<key>CFBundleShortVersionString</key>\n'
            '\t<string>1.0</string>\n',
      );
      expect(item('version').code, 'version.info_plist_fixed');

      write('ios/Runner.xcodeproj/project.pbxproj', '{ objects = {}; }');
      final report = inspect();
      expect(report.items.first.code, 'project.no_ios_app');
    });
  });

  group('secret masking in both text and JSON output', () {
    test('masks short, medium, and long secrets in both modes', () async {
      expect(InspectItem.maskSecret('a'), '••••');
      expect(InspectItem.maskSecret('12345678'), '••••');
      expect(InspectItem.maskSecret('123456789'), '••••');
      expect(InspectItem.maskSecret('12345678901'), '••••');
      expect(InspectItem.maskSecret('AIzaMAPS1234'), 'AIz…234');
      expect(InspectItem.maskSecret('AIzaPLISTKEY000'), 'AIz…000');

      project(
        info:
            '$_info\t<key>FacebookAppID</key>\n\t<string>123</string>\n'
            '\t<key>FacebookClientToken</key>\n\t<string></string>\n'
            '\t<key>ShortApiKey</key>\n\t<string>tiny1234</string>\n'
            '\t<key>NineCharSecret</key>\n\t<string>123456789</string>\n',
      );
      write(
        'ios/Runner/AppDelegate.swift',
        'GMSServices.provideAPIKey("AIzaMAPS1234")\n',
      );

      final maps = item('google_maps_key');
      expect(maps.secret, isTrue);
      expect(maps.displayValue, 'AIz…234');
      expect(item('info_facebookappid').value, '123');
      final emptyToken = item('info_facebookclienttoken');
      expect(emptyToken.status, InspectStatus.warning);
      expect(emptyToken.code, 'keys.empty');

      final text = await runText();
      expect(text, isNot(contains('tiny1234')));
      expect(text, isNot(contains('123456789')));
      expect(text, isNot(contains('AIzaMAPS1234')));
      expect(text, isNot(contains('AIzaPLISTKEY000')));
      expect(text, contains('••••'));
      expect(text, contains('AIz…234'));
      expect(text, contains('AIz…000'));

      final json = await runJson();
      final encoded = jsonEncode(json);
      expect(encoded, isNot(contains('tiny1234')));
      expect(encoded, isNot(contains('123456789')));
      expect(encoded, isNot(contains('AIzaMAPS1234')));
      expect(encoded, isNot(contains('AIzaPLISTKEY000')));
      expect(encoded, contains('••••'));
      expect(encoded, contains('AIz…234'));
      expect(encoded, contains('AIz…000'));
    });
  });

  group('binary, BOM, and corrupt plists', () {
    test('parses binary plists and UTF-8 BOM XML plists', () {
      project();
      writeBytes(
        'ios/Runner/Info.plist',
        _binaryPlist({
          'CFBundleIdentifier': r'$(PRODUCT_BUNDLE_IDENTIFIER)',
          'CFBundleShortVersionString': r'$(FLUTTER_BUILD_NAME)',
          'CFBundleVersion': r'$(FLUTTER_BUILD_NUMBER)',
          'UIBackgroundModes': ['remote-notification'],
        }),
      );
      writeBytes(
        'ios/Runner/Runner.entitlements',
        _binaryPlist({'aps-environment': 'production'}),
      );
      writeBytes(
        'ios/Runner/GoogleService-Info.plist',
        _binaryPlist({
          'API_KEY': 'AIzaBINARYKEY99',
          'GCM_SENDER_ID': '111',
          'BUNDLE_ID': 'com.example.app',
          'PROJECT_ID': 'demo-project',
          'STORAGE_BUCKET': 'demo-project.appspot.com',
          'GOOGLE_APP_ID': '1:111:ios:aaa',
        }),
      );

      final report = inspect();
      expect(report.count(InspectStatus.error), 0);
      expect(item('aps_environment').value, 'production');
      expect(item('background_mode').value, 'remote-notification');
      expect(item('firebase_app_id').value, '1:111:ios:aaa');

      // UTF-8 BOM XML plist without DOCTYPE.
      writeBytes(
        'ios/Runner/Runner.entitlements',
        Uint8List.fromList([
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode(
            _plist(
              '\t<key>aps-environment</key>\n\t<string>development</string>\n',
            ),
          ),
        ]),
      );
      expect(item('aps_environment').value, 'development');
    });

    test(
      'distinguishes corrupt plists from missing files and logs verbosely',
      () async {
        project();
        write('ios/Runner/Info.plist', 'not a valid plist <<<');
        write('ios/Runner/Runner.entitlements', 'corrupt entitlements');
        write('ios/Runner/GoogleService-Info.plist', 'corrupt firebase plist');
        write('firebase.json', '{not valid json');

        final report = inspect();
        expect(
          report.items.singleWhere((i) => i.id == 'info_plist').code,
          'info_plist.unreadable',
        );
        expect(
          report.items.singleWhere((i) => i.id == 'entitlements').code,
          'entitlements.unreadable',
        );
        expect(
          report.items.singleWhere((i) => i.id == 'plist').code,
          'firebase.plist_unreadable',
        );
        expect(verboseLogs, isNotEmpty);
        expect(verboseLogs.any((line) => line.contains('Info.plist')), isTrue);
        expect(
          verboseLogs.any((line) => line.contains('firebase.json')),
          isTrue,
        );

        // In --json mode, verbose logging is suppressed so stdout stays pure JSON.
        verboseLogs.clear();
        final json = await runJson();
        expect(json['type'], 'project_inspect');
        expect(verboseLogs, isEmpty);
      },
    );
  });

  group('CLI and edge-case regressions', () {
    test('rejects unexpected positional arguments', () async {
      project();
      await expectLater(
        buildCommandRunner().run(['inspect', 'project', '/other/dir']),
        throwsA(isA<UsageException>()),
      );
    });

    test('emits pure-ASCII JSON even with masked Unicode secrets', () async {
      project(
        info: '$_info\t<key>ShortApiKey</key>\n\t<string>tiny1234</string>\n',
      );
      write(
        'ios/Runner/AppDelegate.swift',
        'GMSServices.provideAPIKey("AIzaMAPS1234")\n',
      );
      out.clear();
      await buildCommandRunner().run(['inspect', 'project', '--json']);
      final raw = out.toString();
      expect(
        raw.codeUnits.every((unit) => unit <= 0x7e || unit == 0x0a),
        isTrue,
      );
      expect(raw, isNot(contains('\r')));
      expect(raw, contains(r'\u2022\u2022\u2022\u2022'));
      expect(raw, contains(r'\u2026'));
      final decoded = jsonDecode(raw) as Map<String, Object?>;
      expect(decoded['type'], 'project_inspect');
    });

    test(
      'flags Release omitting PRODUCT_BUNDLE_IDENTIFIER or DEVELOPMENT_TEAM',
      () {
        const pbxMissingReleaseSettings = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 54;
  objects = {
    P0 = {
      isa = PBXProject;
      buildConfigurationList = PL;
      targets = (T1);
    };
    PL = {
      isa = XCConfigurationList;
      buildConfigurations = (PD, PR);
    };
    PD = {
      isa = XCBuildConfiguration;
      buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 16.0; };
      name = Debug;
    };
    PR = {
      isa = XCBuildConfiguration;
      buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 16.0; };
      name = Release;
    };
    T1 = {
      isa = PBXNativeTarget;
      name = Runner;
      buildConfigurationList = L1;
      productType = "com.apple.product-type.application";
    };
    L1 = {
      isa = XCConfigurationList;
      buildConfigurations = (A1, A2);
    };
    A1 = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
        DEVELOPMENT_TEAM = TEAM123456;
      };
      name = Debug;
    };
    A2 = {
      isa = XCBuildConfiguration;
      buildSettings = {};
      name = Release;
    };
  };
  rootObject = P0;
}
''';
        project(pbx: pbxMissingReleaseSettings);
        final bundle = item('bundle_id');
        expect(bundle.status, InspectStatus.error);
        expect(bundle.code, 'bundle_id.configs_differ');
        expect(bundle.message, contains('Release (unset)'));

        final team = item('team_id');
        expect(team.status, InspectStatus.warning);
        expect(team.code, 'team.configs_differ');
        expect(team.message, contains('Release (unset)'));
      },
    );

    test('accepts non-numeric semver build metadata in pubspec.yaml', () {
      project();
      write('pubspec.yaml', 'name: app\nversion: 1.0.0+2024.1\n');
      final report = inspect();
      expect(report.version, '1.0.0');
      expect(report.build, isNull);
      final ver = item('version');
      expect(ver.status, InspectStatus.ok);
      expect(ver.value, '1.0.0 (2024.1)');
    });

    test('firebaseIosBlock ignores parentheses in comments and strings', () {
      const source = '''
class DefaultFirebaseOptions {
  static const FirebaseOptions ios = FirebaseOptions(
    // iOS (prod)
    /* block comment with ) and ( */
    apiKey: 'key)with(parens',
    appId: '1:111:ios:aaa',
    messagingSenderId: '111',
    projectId: 'demo-project',
    iosBundleId: 'com.example.app',
  );
}
''';
      final parsed = firebaseIosOptions(source);
      expect(parsed, isNotNull);
      expect(parsed!['appId'], '1:111:ios:aaa');
      expect(parsed['iosBundleId'], 'com.example.app');
      expect(parsed['apiKey'], 'key)with(parens');
    });
  });
}
