// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/command_runner.dart';
import 'package:cli_kit/composition/native_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cli/basic/inspect_command.dart';
import 'package:xcross/src/shared/cli/basic/inspect_project_command.dart';
import 'package:xcross/src/shared/flutter/project/project_inspection.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_inspection.dart';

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

String _pbxproj({
  Map<String, String> app = const {},
  Map<String, String> release = const {},
  Map<String, String> projectSettings = const {},
  String tests = 'com.example.swiftapp.AppTests',
  List<({String id, String name, String productType, String bundleId})>
      extraTargets =
      const [],
}) {
  Map<String, String> appSettings(Map<String, String> extra) => {
    'PRODUCT_NAME': 'DemoSwiftApp',
    'PRODUCT_BUNDLE_IDENTIFIER': 'com.example.swiftapp',
    'DEVELOPMENT_TEAM': 'TEAM987654',
    'CODE_SIGN_STYLE': 'Manual',
    'IPHONEOS_DEPLOYMENT_TARGET': '17.0',
    'MARKETING_VERSION': '2.4.0',
    'CURRENT_PROJECT_VERSION': '18',
    'INFOPLIST_FILE': 'DemoSwiftApp/Info.plist',
    'CODE_SIGN_ENTITLEMENTS': 'DemoSwiftApp/DemoSwiftApp.entitlements',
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
    'IPHONEOS_DEPLOYMENT_TARGET': '16.0',
    ...projectSettings,
  };
  return '// !\$*UTF8*\$!\n{\n'
      '\tarchiveVersion = 1;\n\tobjectVersion = 56;\n\tobjects = {\n'
      '\t\tP0 = {\n\t\t\tisa = PBXProject;\n'
      '\t\t\tbuildConfigurationList = PL;\n'
      '\t\t\ttargets = (\n'
      '${targetIds.map((id) => '\t\t\t\t$id,\n').join()}'
      '\t\t\t);\n\t\t};\n'
      '\t\tPL = {\n\t\t\tisa = XCConfigurationList;\n'
      '\t\t\tbuildConfigurations = (\n\t\t\t\tPD,\n\t\t\t\tPR,\n\t\t\t);\n\t\t};\n'
      '${_config('PD', 'Debug', rootSettings)}'
      '${_config('PR', 'Release', rootSettings)}'
      '\t\tT1 = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tname = DemoSwiftApp;\n'
      '\t\t\tbuildConfigurationList = L1;\n'
      '\t\t\tproductType = "com.apple.product-type.application";\n\t\t};\n'
      '\t\tL1 = {\n\t\t\tisa = XCConfigurationList;\n'
      '\t\t\tbuildConfigurations = (\n\t\t\t\tA1,\n\t\t\t\tA2,\n'
      '\t\t\t);\n\t\t};\n'
      '${_config('A1', 'Debug', appSettings(const {}))}'
      '${_config('A2', 'Release', appSettings(release))}'
      '\t\tT2 = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tname = AppTests;\n'
      '\t\t\tbuildConfigurationList = L2;\n'
      '\t\t\tproductType = "com.apple.product-type.bundle.unit-test";\n\t\t};\n'
      '\t\tL2 = {\n\t\t\tisa = XCConfigurationList;\n'
      '\t\t\tbuildConfigurations = (\n\t\t\t\tB1,\n\t\t\t\tB2,\n'
      '\t\t\t);\n\t\t};\n'
      '${_config('B1', 'Debug', {'PRODUCT_BUNDLE_IDENTIFIER': tests})}'
      '${_config('B2', 'Release', {'PRODUCT_BUNDLE_IDENTIFIER': tests})}'
      '$extraBlocks'
      '\t};\n\trootObject = P0;\n}\n';
}

void main() {
  late Directory root;
  late StringBuffer out;
  late List<String> verboseLogs;

  setUp(() {
    root = Directory.systemTemp.createTempSync('swift-project-inspect-');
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

  ProjectInspection inspectSwift() {
    final host = detectPlatformHost();
    return SwiftProjectInspector(
      fileSystem: host.fileSystem,
      paths: host.paths.context,
      projectRoot: root.path,
      pbxReader: PbxProjectReader(host.fileSystem, host.paths.context),
      logVerbose: verboseLogs.add,
    ).inspect();
  }

  InspectItem item(String id) =>
      inspectSwift().items.singleWhere((i) => i.id == id);

  CommandRunner<void> buildCommandRunner() {
    final host = detectPlatformHost();
    return CommandRunner<void>('xcross', 'test')..addCommand(
      InspectCommand(
        fileSystem: host.fileSystem,
        write: out.write,
        subcommands: [
          InspectProjectCommand(
            fileSystem: host.fileSystem,
            paths: host.paths.context,
            pbxReader: PbxProjectReader(host.fileSystem, host.paths.context),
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

  group('SwiftProjectInspector.hasSwiftProject', () {
    test(
      'detects SwiftPM, xcross_project.yaml swift:, xcodeproj, and xcworkspace only',
      () {
        final host = detectPlatformHost();
        final fs = host.fileSystem;
        final paths = host.paths.context;
        expect(
          SwiftProjectInspector.hasSwiftProject(fs, paths, root.path),
          isFalse,
        );

        write('Package@swift-6.0.swift', '// swift-tools-version: 6.0\n');
        expect(
          SwiftProjectInspector.hasSwiftProject(fs, paths, root.path),
          isTrue,
        );
        File(p.join(root.path, 'Package@swift-6.0.swift')).deleteSync();

        // Non-swift xcross_project.yaml is ignored.
        write('xcross_project.yaml', 'bundle_id: original\n');
        expect(
          SwiftProjectInspector.hasSwiftProject(fs, paths, root.path),
          isFalse,
        );

        write('xcross_project.yaml', 'swift:\n  org_id: com.example\n');
        expect(
          SwiftProjectInspector.hasSwiftProject(fs, paths, root.path),
          isTrue,
        );
        File(p.join(root.path, 'xcross_project.yaml')).deleteSync();

        Directory(p.join(root.path, 'Demo.xcodeproj')).createSync();
        expect(
          SwiftProjectInspector.hasSwiftProject(fs, paths, root.path),
          isTrue,
        );
        Directory(p.join(root.path, 'Demo.xcodeproj')).deleteSync();

        Directory(p.join(root.path, 'Demo.xcworkspace')).createSync();
        expect(
          SwiftProjectInspector.hasSwiftProject(fs, paths, root.path),
          isTrue,
        );
      },
    );
  });

  group('SwiftPM inspection', () {
    test(
      'reads healthy SwiftPM + xcross_project.yaml + Info.plist + entitlements',
      () async {
        write('Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MySwiftApp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "MySwiftApp", targets: ["MySwiftApp"])],
    targets: [.target(name: "MySwiftApp")]
)
''');
        write('xcross_project.yaml', '''
swift:
  org_id: com.example
  product: MySwiftApp
  info_path: Support/Info.plist
  entitlements_path: Support/App.entitlements
''');
        write(
          'Support/Info.plist',
          _plist(
            '\t<key>CFBundleIdentifier</key>\n\t<string>\$(PRODUCT_BUNDLE_IDENTIFIER)</string>\n'
            '\t<key>CFBundleShortVersionString</key>\n\t<string>1.4.2</string>\n'
            '\t<key>CFBundleVersion</key>\n\t<string>9</string>\n'
            '\t<key>UIBackgroundModes</key>\n\t<array><string>remote-notification</string></array>\n'
            '\t<key>ServiceAPIKey</key>\n\t<string>AIzaSWIFTSECRET99</string>\n',
          ),
        );
        write(
          'Support/App.entitlements',
          _plist(
            '\t<key>aps-environment</key>\n\t<string>development</string>\n',
          ),
        );

        final json = await runJson();
        expect(json['v'], 1);
        expect(json['type'], 'project_inspect');
        expect(json['bundleId'], 'com.example.MySwiftApp');
        expect(json['teamId'], isNull);
        expect(json['version'], '1.4.2');
        expect(json['build'], 9);
        expect(json['errors'], 0);
        expect(json['warnings'], 0);
        expect(item('swift_project').value, 'SwiftPM (MySwiftApp)');
        expect(item('product').value, 'MySwiftApp');
        expect(item('deployment_target').value, '17.0');
        expect(item('aps_environment').value, 'development');
        expect(item('background_mode').value, 'remote-notification');

        final secret = item('info_serviceapikey');
        expect(secret.secret, isTrue);
        expect(secret.displayValue, 'AIz…T99');

        final text = await runText();
        expect(text, contains('com.example.MySwiftApp'));
        expect(text, isNot(contains('AIzaSWIFTSECRET99')));
        expect(text, endsWith('Ready.\n'));
      },
    );

    test('flags missing bundleId, ambiguous products, and bad extensions', () {
      write('Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MultiPkg",
    products: [
        .library(name: "AppOne", targets: ["AppOne"]),
        .library(name: "AppTwo", targets: ["AppTwo"]),
    ],
    targets: [
        .target(name: "AppOne"),
        .target(name: "AppTwo"),
    ]
)
''');
      write('xcross_project.yaml', '''
swift:
  bundle_id: com.example.multi
  extensions:
    - product: WidgetExt
      bundle_id: com.other.widget
      info_path: Support/MissingWidget-Info.plist
''');

      final report = inspectSwift();
      expect(
        report.items.singleWhere((i) => i.id == 'product').code,
        'product.ambiguous',
      );
      expect(
        report.items.singleWhere((i) => i.id == 'target_widgetext').code,
        'bundle_id.target_outside',
      );
      expect(
        report.items.singleWhere((i) => i.id == 'ext_info_widgetext').code,
        'info_plist.missing',
      );
    });
  });

  group('Xcode project and workspace inspection', () {
    test(
      'reads healthy .xcodeproj + .xcworkspace including team and version',
      () async {
        write('DemoSwiftApp.xcodeproj/project.pbxproj', _pbxproj());
        write('DemoSwiftApp.xcworkspace/contents.xcworkspacedata', '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
  <FileRef location="group:DemoSwiftApp.xcodeproj"></FileRef>
</Workspace>
''');
        write(
          'DemoSwiftApp/Info.plist',
          _plist(
            '\t<key>CFBundleIdentifier</key>\n\t<string>\$(PRODUCT_BUNDLE_IDENTIFIER)</string>\n'
            '\t<key>CFBundleShortVersionString</key>\n\t<string>\$(MARKETING_VERSION)</string>\n'
            '\t<key>CFBundleVersion</key>\n\t<string>\$(CURRENT_PROJECT_VERSION)</string>\n',
          ),
        );
        writeBytes(
          'DemoSwiftApp/DemoSwiftApp.entitlements',
          _binaryPlist({'aps-environment': 'production'}),
        );

        final json = await runJson();
        expect(json['type'], 'project_inspect');
        expect(json['bundleId'], 'com.example.swiftapp');
        expect(json['teamId'], 'TEAM987654');
        expect(json['version'], '2.4.0');
        expect(json['build'], 18);
        expect(json['errors'], 0);
        expect(json['warnings'], 0);
        expect(
          item('swift_project').value,
          'Xcode workspace (DemoSwiftApp.xcworkspace)',
        );
        expect(item('signing').value, 'Manual');
        expect(item('deployment_target').value, '17.0');
        expect(item('aps_environment').value, 'production');
      },
    );

    test(
      'preserves project build settings when target uses a baseConfigurationReference xcconfig',
      () async {
        write('DemoSwiftApp.xcodeproj/project.pbxproj', _xcconfigPbxproj);
        write('Config.xcconfig', 'MARKETING_VERSION = 1.2.3\n');
        write(
          'DemoSwiftApp/Info.plist',
          _plist(
            '\t<key>CFBundleIdentifier</key>\n\t<string>\$(PRODUCT_BUNDLE_IDENTIFIER)</string>\n'
            '\t<key>CFBundleShortVersionString</key>\n\t<string>\$(MARKETING_VERSION)</string>\n'
            '\t<key>CFBundleVersion</key>\n\t<string>\$(CURRENT_PROJECT_VERSION)</string>\n',
          ),
        );
        writeBytes(
          'DemoSwiftApp/DemoSwiftApp.entitlements',
          _binaryPlist({'aps-environment': 'production'}),
        );

        final json = await runJson();
        expect(json['bundleId'], 'com.example.swiftapp');
        expect(json['teamId'], 'TEAM987654');
        expect(json['version'], '1.2.3');
        expect(json['build'], 18);
        expect(json['errors'], 0);
        expect(json['warnings'], 0);
        expect(item('deployment_target').value, '17.0');
        expect(item('deployment_target').status, InspectStatus.ok);
      },
    );

    test(
      'detects differing configs, invalid xcross_project.yaml swift:, and missing app target',
      () {
        write(
          'DemoSwiftApp.xcodeproj/project.pbxproj',
          _pbxproj(
            release: const {'PRODUCT_BUNDLE_IDENTIFIER': 'com.example.store'},
            extraTargets: const [
              (
                id: 'T3',
                name: 'ShareExt',
                productType: 'com.apple.product-type.app-extension',
                bundleId: 'com.other.share',
              ),
            ],
          ),
        );
        write(
          'DemoSwiftApp/Info.plist',
          _plist(
            '\t<key>CFBundleIdentifier</key>\n\t<string>com.hardcoded.id</string>\n',
          ),
        );
        write(
          'DemoSwiftApp/DemoSwiftApp.entitlements',
          'corrupt plist bytes <<<',
        );

        final report = inspectSwift();
        expect(
          report.items.singleWhere((i) => i.id == 'bundle_id').code,
          'bundle_id.configs_differ',
        );
        expect(
          report.items.singleWhere((i) => i.id == 'target_shareext').code,
          'bundle_id.target_outside',
        );
        expect(
          report.items.singleWhere((i) => i.id == 'info_bundle_id').code,
          'bundle_id.info_plist',
        );
        expect(
          report.items.singleWhere((i) => i.id == 'entitlements').code,
          'entitlements.unreadable',
        );

        write('xcross_project.yaml', 'swift:\n  unknown_key: bad\n');
        final brokenConfig = inspectSwift();
        expect(brokenConfig.items.single.code, 'project.invalid_swift_project');

        File(p.join(root.path, 'xcross_project.yaml')).deleteSync();
        write('DemoSwiftApp.xcodeproj/project.pbxproj', '{ objects = {}; }');
        final noApp = inspectSwift();
        expect(
          noApp.items.singleWhere((i) => i.id == 'ios_project').code,
          'project.no_ios_app',
        );
      },
    );

    test(
      'reads GENERATE_INFOPLIST_FILE and CODE_SIGN_ENTITLEMENTS from xcconfig and [sdk=iphoneos*] settings',
      () {
        write('DemoSwiftApp.xcodeproj/project.pbxproj', r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    P0 = {
      isa = PBXProject;
      mainGroup = G0;
      buildConfigurationList = PL;
      targets = (T1);
    };
    G0 = {
      isa = PBXGroup;
      children = (F_CFG);
      sourceTree = "<group>";
    };
    F_CFG = {
      isa = PBXFileReference;
      path = Settings.xcconfig;
      sourceTree = "<group>";
    };
    PL = {
      isa = XCConfigurationList;
      buildConfigurations = (PR);
    };
    PR = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 17.0;
      };
    };
    T1 = {
      isa = PBXNativeTarget;
      name = DemoSwiftApp;
      buildConfigurationList = L1;
      productType = "com.apple.product-type.application";
    };
    L1 = {
      isa = XCConfigurationList;
      buildConfigurations = (A1);
    };
    A1 = {
      isa = XCBuildConfiguration;
      name = Release;
      baseConfigurationReference = F_CFG;
      buildSettings = {
        PRODUCT_NAME = DemoSwiftApp;
        PRODUCT_BUNDLE_IDENTIFIER = com.example.swiftapp;
        INFOPLIST_FILE = DemoSwiftApp/Generated-Info.plist;
        "CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]" = Config/iOS.entitlements;
      };
    };
  };
  rootObject = P0;
}
''');
        write('Settings.xcconfig', 'GENERATE_INFOPLIST_FILE = YES\n');
        write(
          'Config/iOS.entitlements',
          _plist(
            '\t<key>aps-environment</key>\n\t<string>production</string>\n',
          ),
        );

        final report = inspectSwift();
        expect(
          report.items.where((i) => i.code == 'info_plist.missing'),
          isEmpty,
        );
        expect(
          report.items.singleWhere((i) => i.id == 'aps_environment').value,
          'production',
        );
      },
    );

    test(
      'selects workspace project from scheme BuildableReference and deduplicates scheme names',
      () {
        write('First.xcodeproj/project.pbxproj', _pbxproj());
        write('Second.xcodeproj/project.pbxproj', r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    P0 = { isa = PBXProject; buildConfigurationList = PL; targets = (TS); };
    PL = { isa = XCConfigurationList; buildConfigurations = (PS); };
    PS = {
      isa = XCBuildConfiguration;
      name = Staging;
      buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 18.1; };
    };
    TS = {
      isa = PBXNativeTarget;
      name = SecondApp;
      buildConfigurationList = LS;
      productType = "com.apple.product-type.application";
    };
    LS = { isa = XCConfigurationList; buildConfigurations = (CS); };
    CS = {
      isa = XCBuildConfiguration;
      name = Staging;
      buildSettings = {
        PRODUCT_NAME = SecondApp;
        PRODUCT_BUNDLE_IDENTIFIER = com.example.second.staging;
        GENERATE_INFOPLIST_FILE = YES;
      };
    };
  };
  rootObject = P0;
}
''');
        write('Suite.xcworkspace/contents.xcworkspacedata', '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
  <FileRef location="group:First.xcodeproj"></FileRef>
  <FileRef location="group:Second.xcodeproj"></FileRef>
</Workspace>
''');
        const schemeXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForRunning="YES">
        <BuildableReference
          BuildableIdentifier="primary"
          BlueprintIdentifier="TS"
          BuildableName="SecondApp.app"
          BlueprintName="SecondApp"
          ReferencedContainer="container:Second.xcodeproj">
        </BuildableReference>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <LaunchAction buildConfiguration="Debug">
    <BuildableProductRunnable>
      <BuildableReference
        BuildableIdentifier="primary"
        BlueprintIdentifier="TS"
        BuildableName="SecondApp.app"
        BlueprintName="SecondApp"
        ReferencedContainer="container:Second.xcodeproj">
      </BuildableReference>
    </BuildableProductRunnable>
  </LaunchAction>
  <ArchiveAction buildConfiguration="Staging" />
</Scheme>
''';
        write(
          'Suite.xcworkspace/xcshareddata/xcschemes/OnlyScheme.xcscheme',
          schemeXml,
        );
        // Duplicate scheme in project container should not hide the archive configuration.
        write(
          'Second.xcodeproj/xcshareddata/xcschemes/OnlyScheme.xcscheme',
          schemeXml,
        );

        final report = inspectSwift();
        expect(report.bundleId, 'com.example.second.staging');
        expect(
          report.items.singleWhere((i) => i.id == 'deployment_target').value,
          '18.1',
        );
      },
    );
  });

  group('InspectProjectCommand dispatch preserves Flutter behavior', () {
    test(
      'uses Flutter ProjectInspector when pubspec.yaml exists or directory is empty',
      () async {
        // Empty directory -> Flutter ProjectInspector no_ios_app behavior.
        final emptyJson = await runJson();
        expect(emptyJson['errors'], 1);
        final emptyItems =
            ((emptyJson['groups']! as List).single
                    as Map<String, Object?>)['items']!
                as List;
        expect(
          (emptyItems.first as Map<String, Object?>)['code'],
          'project.no_ios_app',
        );

        // Even if Package.swift exists alongside pubspec.yaml, pubspec.yaml wins.
        write('pubspec.yaml', 'name: flutter_app\nversion: 1.0.0+1\n');
        write('Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "IgnoredSwiftPkg",
    products: [.library(name: "IgnoredSwiftPkg", targets: ["IgnoredSwiftPkg"])],
    targets: [.target(name: "IgnoredSwiftPkg")]
)
''');
        final flutterJson = await runJson();
        final flutterItems =
            ((flutterJson['groups']! as List).single
                    as Map<String, Object?>)['items']!
                as List;
        expect(
          (flutterItems.first as Map<String, Object?>)['code'],
          'project.no_ios_app',
        );
      },
    );
  });
}

const _xcconfigPbxproj = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    P0 = {
      isa = PBXProject;
      mainGroup = G0;
      buildConfigurationList = PL;
      targets = (
        T1,
      );
    };
    G0 = {
      isa = PBXGroup;
      children = (
        F_CFG,
      );
      sourceTree = "<group>";
    };
    F_CFG = {
      isa = PBXFileReference;
      path = Config.xcconfig;
      sourceTree = "<group>";
    };
    PL = {
      isa = XCConfigurationList;
      buildConfigurations = (
        PD,
        PR,
      );
    };
    PD = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 17.0;
        DEVELOPMENT_TEAM = TEAM987654;
      };
    };
    PR = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 17.0;
        DEVELOPMENT_TEAM = TEAM987654;
      };
    };
    T1 = {
      isa = PBXNativeTarget;
      name = DemoSwiftApp;
      buildConfigurationList = L1;
      productType = "com.apple.product-type.application";
    };
    L1 = {
      isa = XCConfigurationList;
      buildConfigurations = (
        A1,
        A2,
      );
    };
    A1 = {
      isa = XCBuildConfiguration;
      name = Debug;
      baseConfigurationReference = F_CFG;
      buildSettings = {
        PRODUCT_NAME = DemoSwiftApp;
        PRODUCT_BUNDLE_IDENTIFIER = com.example.swiftapp;
        CODE_SIGN_STYLE = Manual;
        CURRENT_PROJECT_VERSION = 18;
        INFOPLIST_FILE = DemoSwiftApp/Info.plist;
        CODE_SIGN_ENTITLEMENTS = DemoSwiftApp/DemoSwiftApp.entitlements;
      };
    };
    A2 = {
      isa = XCBuildConfiguration;
      name = Release;
      baseConfigurationReference = F_CFG;
      buildSettings = {
        PRODUCT_NAME = DemoSwiftApp;
        PRODUCT_BUNDLE_IDENTIFIER = com.example.swiftapp;
        CODE_SIGN_STYLE = Manual;
        CURRENT_PROJECT_VERSION = 18;
        INFOPLIST_FILE = DemoSwiftApp/Info.plist;
        CODE_SIGN_ENTITLEMENTS = DemoSwiftApp/DemoSwiftApp.entitlements;
      };
    };
  };
  rootObject = P0;
}
''';
