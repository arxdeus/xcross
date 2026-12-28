// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/static_framework_stubs.dart';

import '../apple/support/native_test_file_system.dart';

const _plist = '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Kit</string>
  <key>MinimumOSVersion</key><string>12.0</string>
</dict>
</plist>
''';

void main() {
  late Directory tmp;
  late StaticFrameworkStubs stubs;
  const fs = NativeTestFileSystem();

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('static_stubs_');
    stubs = StaticFrameworkStubs(
      fileSystem: fs,
      paths: p.context,
      copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String path, Object contents) {
    final file = File(path)..parent.createSync(recursive: true);
    contents is String
        ? file.writeAsStringSync(contents)
        : file.writeAsBytesSync(contents as List<int>);
  }

  /// A products directory as `swift build` leaves it.
  String products() {
    final debug = p.join(tmp.path, 'debug');
    write(p.join(debug, 'libFlutterPluginsGenerated.dylib'), 'dylib');
    final kit = p.join(debug, 'Kit.framework');
    write(p.join(kit, 'Kit'), '!<arch>\nobjects');
    write(p.join(kit, 'Info.plist'), _plist);
    write(p.join(kit, 'PrivacyInfo.xcprivacy'), '<plist/>');
    write(p.join(kit, 'Kit.bundle', 'PrivacyInfo.xcprivacy'), '<plist/>');
    write(p.join(kit, 'Headers', 'Kit.h'), '');
    write(p.join(kit, 'PrivateHeaders', 'KitP.h'), '');
    write(p.join(kit, 'Modules', 'module.modulemap'), '');
    // A dynamic framework is embedded elsewhere.
    final cast = Uint8List(32)
      ..buffer.asByteData().setUint32(0, 0xfeedfacf, Endian.little);
    write(p.join(debug, 'Cast.framework', 'Cast'), cast);
    // A fat static framework.
    final fat = Uint8List(64);
    fat.buffer.asByteData()
      ..setUint32(0, 0xcafebabe)
      ..setUint32(4, 1)
      ..setUint32(16, 40);
    fat.setRange(40, 48, '!<arch>\n'.codeUnits);
    write(p.join(debug, 'Fat.framework', 'Fat'), fat);
    return debug;
  }

  void expectDeviceEncryptionInfo(MachOFile macho, Uint8List binary) {
    final encryption = macho.commands.singleWhere((c) => c.type == 0x2c);
    final data = ByteData.sublistView(binary);
    expect(encryption.size, 24);
    expect(data.getUint32(encryption.offset + 8, Endian.little), 0x4000);
    expect(data.getUint32(encryption.offset + 12, Endian.little), 0);
    expect(data.getUint32(encryption.offset + 16, Endian.little), 0);
    expect(data.getUint32(encryption.offset + 20, Endian.little), 0);
  }

  test('release stubs use the arm64 linker seal only on devices', () async {
    final source = products();
    final release = StaticFrameworkStubs(
      fileSystem: fs,
      paths: p.context,
      copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
      linkerSignedStubs: true,
    );
    for (final simulator in [false, true]) {
      final frameworks = p.join(
        tmp.path,
        simulator ? 'sim' : 'device',
        'Frameworks',
      );
      await release.embedLinked(
        [p.join(source, 'libFlutterPluginsGenerated.dylib')],
        frameworks,
        simulator: simulator,
        sdkVersion: '26.5',
      );
      final bytes = File(
        p.join(frameworks, 'Kit.framework', 'Kit'),
      ).readAsBytesSync();
      final header = ByteData.sublistView(bytes);
      if (simulator) {
        expect(header.getUint32(0, Endian.little), 0xfeedfacf);
        continue;
      }
      expect(header.getUint32(0), 0xcafebabe);
      expect(header.getUint32(4), 1);
      expect(header.getUint32(8), MachOConstants.cpuTypeArm64);
      expect(header.getUint32(16), 0x4000);
      final macho = MachOFile.parse(
        Uint8List.sublistView(bytes, 0x4000),
        invalid: (m) => throw StateError(m),
      );
      final signature = macho.commands.singleWhere((c) => c.type == 0x1d);
      final start = macho.data.getUint32(signature.offset + 8, Endian.little);
      final directory = start + macho.data.getUint32(start + 16);
      expect(macho.data.getUint32(directory + 12), 0x20002);
    }
  });

  test('embeds Info.plist, resources and a stub binary only', () async {
    final debug = products();
    final frameworks = p.join(tmp.path, 'App', 'Frameworks');
    final embedded = await stubs.embedLinked(
      [p.join(debug, 'libFlutterPluginsGenerated.dylib')],
      frameworks,
      simulator: false,
      sdkVersion: '26.5',
    );
    expect(embedded.map(p.basename), ['Fat.framework', 'Kit.framework']);
    final kit = Directory(p.join(frameworks, 'Kit.framework'));
    final entries =
        kit
            .listSync(recursive: true)
            .map((e) => p.relative(e.path, from: kit.path))
            .toList()
          ..sort();
    expect(entries, [
      'Info.plist',
      'Kit',
      'Kit.bundle',
      p.join('Kit.bundle', 'PrivacyInfo.xcprivacy'),
      'PrivacyInfo.xcprivacy',
    ]);
    expect(File(p.join(kit.path, 'Info.plist')).readAsStringSync(), _plist);
    final binary = File(p.join(kit.path, 'Kit')).readAsBytesSync();
    final macho = MachOFile.parse(binary, invalid: (m) => throw StateError(m));
    expect(macho.fileType, MachOConstants.mhDylib);
    expect(macho.cpuType, MachOConstants.cpuTypeArm64);
    expect(macho.commands.map((c) => c.type), contains(0x80000022));
    expectDeviceEncryptionInfo(macho, binary);
    final build = macho.commands.singleWhere((c) => c.type == 0x32);
    final data = ByteData.sublistView(binary);
    expect(data.getUint32(build.offset + 8, Endian.little), 2);
    expect(data.getUint32(build.offset + 12, Endian.little), 0x0c0000);
    expect(data.getUint32(build.offset + 16, Endian.little), 0x1a0500);
    final id = macho.commands.singleWhere((c) => c.type == 0xd);
    expect(
      macho.nullTerminatedString(id.offset + 24, id.offset + id.size, 'name'),
      '@rpath/Kit.framework/Kit',
    );
    // Signed ad-hoc.
    expect(macho.commands.where((c) => c.type == 0x1d), hasLength(1));
  });

  test('simulator builds get the simulator platform', () async {
    final debug = products();
    write(
      p.join(debug, 'Kit.framework', 'Info.plist'),
      _plist.replaceFirst('12.0', '15.0'),
    );
    final frameworks = p.join(tmp.path, 'Frameworks');
    await stubs.embed(
      [p.join(debug, 'Kit.framework')],
      frameworks,
      simulator: true,
    );
    final binary = File(
      p.join(frameworks, 'Kit.framework', 'Kit'),
    ).readAsBytesSync();
    final macho = MachOFile.parse(binary, invalid: (m) => throw StateError(m));
    final build = macho.commands.singleWhere((c) => c.type == 0x32);
    expect(
      ByteData.sublistView(binary).getUint32(build.offset + 8, Endian.little),
      StaticFrameworkStubs.platformIosSimulator,
    );
    expect(macho.commands.where((c) => c.type == 0x2c), isEmpty);
    expect(macho.commands.map((c) => c.type), contains(0x80000022));
    expect(macho.commands.map((c) => c.type), isNot(contains(0x80000034)));
  });

  test('skips library xcframework products and embedded names', () async {
    final debug = products();
    write(p.join(debug, 'libKit.a'), '!<arch>\n');
    final frameworks = p.join(tmp.path, 'Frameworks');
    Directory(p.join(frameworks, 'Kit.framework')).createSync(recursive: true);
    final embedded = await stubs.embedLinked(
      [p.join(debug, 'libFlutterPluginsGenerated.dylib')],
      frameworks,
      simulator: false,
    );
    expect(embedded.map(p.basename), ['Fat.framework']);
  });

  group('Swift Build source fallbacks', () {
    late String productsDir;
    late String library;

    String checkout(String product, {bool marker = true}) {
      final package = p.join(tmp.path, 'checkouts', product.toLowerCase());
      if (marker) {
        write(p.join(package, '.xcross', '_fallback_$product', 'stub.m'), '');
      }
      write(p.join(package, 'Sources', 'PrivacyInfo.xcprivacy'), product);
      return package;
    }

    setUp(() {
      productsDir = p.join(tmp.path, 'out', 'Products', 'Debug-iphoneos');
      library = p.join(productsDir, 'libFlutterPluginsGenerated.dylib');
      write(library, 'dylib');
    });

    test(
      'recovers checkout version and privacy from a product object',
      () async {
        final package = checkout('Kit');
        write(p.join(productsDir, '_fallback_Kit.o'), 'object');
        write(p.join(tmp.path, 'workspace-state.json'), '''
{"object": {"dependencies": [{"packageRef": {"identity": "kit", "name": "Kit"},
 "subpath": "kit", "state": {"checkoutState": {"version": "2.3.4"}}}]}}''');

        final fallback = (await stubs.discoverSourceFallbacks([
          library,
        ])).single;
        expect(fallback.name, 'Kit');
        expect(fallback.packageDir, package);
        expect(fallback.version, '2.3.4');
        final frameworks = p.join(tmp.path, 'Frameworks');
        await stubs.embedLinked([library], frameworks, simulator: false);
        final privacy = p.join(
          frameworks,
          'Kit.framework',
          'PrivacyInfo.xcprivacy',
        );
        expect(File(privacy).readAsStringSync(), 'Kit');
      },
    );

    test('requires both a synthetic object and its checkout marker', () async {
      checkout('Unbuilt');
      checkout('Unmarked', marker: false);
      write(p.join(productsDir, '_fallback_Unmarked.o'), 'object');
      checkout('Other');
      write(p.join(productsDir, 'Other.o'), 'object');
      write(p.join(productsDir, '_fallback_Other.txt'), 'unrelated');
      expect(await stubs.discoverSourceFallbacks([library]), isEmpty);
    });

    test('combines native build directories and Swift Build objects', () async {
      final native = p.join(tmp.path, 'arm64-apple-ios', 'debug');
      final nativeLibrary = p.join(native, 'libNative.dylib');
      write(nativeLibrary, 'dylib');
      checkout('Native');
      Directory(p.join(native, '_fallback_Native.build')).createSync();
      checkout('Kit');
      write(p.join(productsDir, '_fallback_Kit.o'), 'object');
      final found = await stubs.discoverSourceFallbacks([
        nativeLibrary,
        library,
      ]);
      expect(found.map((fallback) => fallback.name), ['Kit', 'Native']);
    });
  });

  test('embeds a binary product built from source', () async {
    // Setting EXPERIMENTAL_SPM_BUILDS=1 opts in to sentry-cocoa's source build:
    // `Sentry` is built from source through a synthesized `_fallback_Sentry`
    // target, so no Sentry.framework sits in the products directory.
    final scratch = p.join(tmp.path, 'scratch');
    final debug = p.join(scratch, 'arm64-apple-ios', 'debug');
    write(p.join(debug, 'libFlutterPluginsGenerated.dylib'), 'dylib');
    Directory(
      p.join(debug, '_fallback_Sentry.build'),
    ).createSync(recursive: true);
    final checkout = p.join(scratch, 'checkouts', 'sentry-cocoa');
    write(
      p.join(checkout, 'Package.swift'),
      'let package = Package(name: "Sentry", platforms: [.iOS(.v15)])',
    );
    write(
      p.join(checkout, '.xcross', '_fallback_Sentry', '_fallback_Sentry.m'),
      '',
    );
    write(
      p.join(checkout, 'Sources', 'Resources', 'PrivacyInfo.xcprivacy'),
      'P',
    );
    write(p.join(checkout, 'Tests', 'PrivacyInfo.xcprivacy'), 'test');
    write(p.join(scratch, 'workspace-state.json'), '''
{"object": {"dependencies": [{"packageRef": {"identity": "sentry-cocoa",
 "name": "Sentry"}, "subpath": "sentry-cocoa",
 "state": {"checkoutState": {"version": "8.58.4"}}}]}}''');
    final frameworks = p.join(tmp.path, 'App', 'Frameworks');
    final embedded = await stubs.embedLinked(
      [p.join(debug, 'libFlutterPluginsGenerated.dylib')],
      frameworks,
      simulator: false,
      sdkVersion: '26.5',
    );
    expect(embedded.map(p.basename), ['Sentry.framework']);
    final sentry = Directory(p.join(frameworks, 'Sentry.framework'));
    expect(sentry.listSync().map((e) => p.basename(e.path)).toList()..sort(), [
      'Info.plist',
      'PrivacyInfo.xcprivacy',
      'Sentry',
    ]);
    expect(
      File(p.join(sentry.path, 'PrivacyInfo.xcprivacy')).readAsStringSync(),
      'P',
    );
    final info = File(p.join(sentry.path, 'Info.plist')).readAsBytesSync();
    expect(StaticFrameworkStubs.minimumOsVersion(info), '15.0');
    expect(String.fromCharCodes(info), contains('8.58.4'));
    final binary = File(p.join(sentry.path, 'Sentry')).readAsBytesSync();
    final macho = MachOFile.parse(binary, invalid: (m) => throw StateError(m));
    expect(macho.fileType, MachOConstants.mhDylib);
    expectDeviceEncryptionInfo(macho, binary);
    expect(macho.commands.map((c) => c.type), [
      0x19,
      0x19,
      0xd,
      0x80000034,
      0x80000033,
      0x2,
      0xb,
      0x1b,
      0x32,
      0x2a,
      0x2c,
      0xc,
      0x26,
      0x29,
      0x1d,
    ]);
    final data = ByteData.sublistView(binary);
    int word(int offset) => data.getUint32(offset, Endian.little);
    List<int> fields(int type, int count) {
      final command = macho.commands.singleWhere((c) => c.type == type);
      return List.generate(count, (i) => word(command.offset + 8 + i * 4));
    }

    expect(word(macho.commands.first.offset + 72 + 52), 0);
    expect(fields(0xd, 4), [24, 1, 0, 0]);
    expect(fields(0x32, 4), [2, 0x0f0000, 0x1a0500, 0]);
    expect(fields(0x2a, 2), [0, 0]);
    expect(fields(0x80000034, 2), [0x4000, 48]);
    expect(List.generate(12, (i) => word(0x4000 + i * 4)), [
      0,
      32,
      44,
      44,
      0,
      1,
      0,
      0,
      2,
      0,
      0,
      0,
    ]);
    expect(fields(0x80000033, 2), [0x4030, 8]);
    expect(fields(0x26, 2), [0x4038, 8]);
    expect(binary.sublist(0x4030, 0x4040), everyElement(0));
    expect(fields(0x29, 2), [0x4040, 0]);
    expect(fields(0x2, 4), [0x4040, 0, 0x4040, 8]);
    expect(word(0x4040), 0x20);
    expect(Directory(p.join(tmp.path, 'App')).listSync(), hasLength(1));
  });

  test('stub UUID tracks encoded build metadata reproducibly', () {
    List<int> uuid(String minimum, String sdk) {
      final bytes = StaticFrameworkStubs.stubDylib(
        installName: '@rpath/Kit.framework/Kit',
        platform: StaticFrameworkStubs.platformIos,
        minimumOs: minimum,
        sdk: sdk,
      );
      final macho = MachOFile.parse(bytes, invalid: (m) => throw StateError(m));
      final command = macho.commands.singleWhere((c) => c.type == 0x1b);
      return bytes.sublist(command.offset + 8, command.offset + command.size);
    }

    final original = uuid('15.0', '26.5');
    expect(original, hasLength(16));
    expect(original[6] >> 4, 3);
    expect(original[8] >> 6, 2);
    expect(uuid('15', '26.5.0'), original);
    expect(uuid('16', '26.5'), isNot(equals(original)));
    expect(uuid('15', '26.6'), isNot(equals(original)));
  });

  test('sdkVersionOf reads the SDK name suffix', () {
    expect(StaticFrameworkStubs.sdkVersionOf('iphoneos26.5'), '26.5');
    expect(StaticFrameworkStubs.sdkVersionOf('iphonesimulator'), isNull);
  });

  for (final minimum in ['12.0', '15.0']) {
    test('codesign accepts the iOS $minimum stub', () async {
      final stub = StaticFrameworkStubs.stubDylib(
        installName: '@rpath/Kit.framework/Kit',
        platform: StaticFrameworkStubs.platformIos,
        minimumOs: minimum,
        sdk: '26.5',
      );
      final path = p.join(tmp.path, 'Kit');
      File(path).writeAsBytesSync(stub);
      for (final args in [
        ['--force', '--sign', '-', path],
        ['--verify', '--strict', path],
      ]) {
        final result = await Process.run('codesign', args);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }
      final otool = await Process.run('otool', ['-l', path]);
      expect(otool.exitCode, 0, reason: '${otool.stderr}');
      expect(otool.stdout, contains('@rpath/Kit.framework/Kit'));
      expect(otool.stdout, contains('LC_ENCRYPTION_INFO_64'));
      if (minimum == '15.0') {
        expect(otool.stdout, contains('LC_DYLD_CHAINED_FIXUPS'));
        expect(otool.stdout, contains('LC_DYLD_EXPORTS_TRIE'));
        expect(otool.stdout, contains('LC_SOURCE_VERSION'));
        expect(otool.stdout, contains('LC_FUNCTION_STARTS'));
        expect(otool.stdout, contains('LC_DATA_IN_CODE'));
      } else {
        expect(otool.stdout, contains('LC_DYLD_INFO_ONLY'));
      }
    }, testOn: 'mac-os');
  }
}
