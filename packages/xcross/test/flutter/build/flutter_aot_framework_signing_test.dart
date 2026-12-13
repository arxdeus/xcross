@TestOn('!windows')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_native_assets.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_bundle_assembler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';

import '../../apple/support/adhoc_macho_fixtures.dart';
import '../../apple/support/linkable_macho_fixture.dart';
import '../flutter_test_runtime.dart';

void main() {
  for (final (mode, simulator, fake) in [
    (FlutterBuildMode.release, false, false),
    (FlutterBuildMode.profile, false, false),
    (FlutterBuildMode.debug, false, false),
    (FlutterBuildMode.release, true, false),
    (FlutterBuildMode.release, false, true),
  ]) {
    test('framework seal $mode simulator=$simulator fake=$fake', () async {
      final root = Directory.systemTemp.createTempSync('framework_');
      addTearDown(() => root.deleteSync(recursive: true));
      File file(String path) =>
          File(p.join(root.path, path))..createSync(recursive: true);
      file('pubspec.yaml').writeAsStringSync('name: fixture\n');
      final original = fake
          ? adHocSignedMachO([1])
          : (linkableMachO()..[12] = 6);
      file('App.framework/App').writeAsBytesSync(original);
      final info = file('App.framework/Info.plist')
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.example.app</string>
<key>CFBundleExecutable</key><string>App</string>
<key>CFBundlePackageType</key><string>FMWK</string>
</dict></plist>
''');
      const assets = [
        'flutter_assets/AssetManifest.bin',
        'flutter_assets/packages/sample/icons/a.png',
      ];
      for (final path in assets) {
        file('App.framework/$path').writeAsStringSync(path);
      }
      final slice = simulator ? 'ios-arm64-simulator' : 'ios-arm64';
      file(
        'Flutter.xcframework/$slice/Flutter.framework/Flutter',
      ).writeAsStringSync('engine');
      final runtime = simulator ? testSimulatorRuntime() : testIPhoneRuntime();
      final request = FlutterBuildRequest(
        runtime: runtime,
        projectRoot: root.path,
        bundleId: 'com.example.fixture',
        options: FlutterBuildOptions(
          pub: false,
          buildMode: mode,
          buildName: '1.0',
          buildNumber: '1',
        ),
      );
      final bundle =
          await FlutterBundleAssembler(
            FlutterBuildContext(request: request, flutterRoot: '/unused'),
          ).assemble(
            FlutterLinkedArtifacts(
              compiled: FlutterCompiledArtifacts(
                appFramework: p.join(root.path, 'App.framework'),
                nativeAssets: const IosNativeAssetsBuildResult(
                  manifestPath: '/unused',
                  frameworks: [],
                ),
              ),
              runner: RunnerBinary(
                xcframework: p.join(root.path, 'Flutter.xcframework'),
                runnerBinary: (file(
                  'Runner',
                )..writeAsStringSync('runner')).path,
                sdkName: runtime.target.buildPlatform.sdkName,
              ),
              extensions: const [],
            ),
          );
      final framework = p.join(bundle, 'Frameworks', 'App.framework');
      final seal = File(p.join(framework, '_CodeSignature', 'CodeResources'));
      var bytes = File(p.join(framework, 'App')).readAsBytesSync();
      if (simulator || fake || mode.isJit) {
        expect(seal.existsSync(), isFalse);
        expect(bytes, original);
        return;
      }
      if (mode == FlutterBuildMode.release) {
        final header = ByteData.sublistView(bytes);
        expect(header.getUint32(0), 0xcafebabe);
        expect(header.getUint32(4), 1);
        expect(header.getUint32(16), 16384);
        expect(header.getUint32(20), bytes.length - 16384);
        bytes = Uint8List.sublistView(bytes, 16384);
      }
      final plist =
          PropertyListSerialization.propertyListWithString(
                seal.readAsStringSync(),
              )
              as Map;
      expect(
        (plist['files'] as Map).keys,
        unorderedEquals(['Info.plist', ...assets]),
      );
      final rules = plist['rules'] as Map;
      expect(rules[r'^version.plist$'], isTrue);
      expect(rules, isNot(contains(r'^version\.plist$')));
      expect(plist['rules2'], contains(r'^version\.plist$'));
      final files = plist['files2'] as Map;
      expect(files.keys, unorderedEquals(assets));
      for (final path in assets) {
        final entry = files[path] as Map;
        expect(entry.keys, ['hash2']);
        final hash = entry['hash2'] as ByteData;
        expect(
          Uint8List.sublistView(hash),
          sha256.convert(path.codeUnits).bytes,
        );
      }
      final data = ByteData.sublistView(bytes);
      const signature = 4096;
      expect(data.getUint32(signature + 8), 3);
      expect(data.getUint32(signature + 20), 2);
      final requirements = signature + data.getUint32(signature + 24);
      expect(data.getUint32(requirements), 0xfade0c01);
      expect(data.getUint32(requirements + 4), 12);
      expect(data.getUint32(requirements + 8), 0);
      final directory = signature + data.getUint32(signature + 16);
      expect(data.getUint32(directory + 24), 3);
      expect(data.getUint8(directory + 39), 14);
      expect(data.getUint32(directory), 0xfade0c02);
      expect(data.getUint32(directory + 12) & 2, 2);
      final hashes = directory + data.getUint32(directory + 16);
      for (final (slot, content) in [
        (1, info.readAsBytesSync()),
        (2, bytes.sublist(requirements, requirements + 12)),
        (3, seal.readAsBytesSync()),
        (0, bytes.sublist(0, signature)),
      ]) {
        final start = hashes - slot * 32;
        expect(bytes.sublist(start, start + 32), sha256.convert(content).bytes);
      }
    });
  }
}
