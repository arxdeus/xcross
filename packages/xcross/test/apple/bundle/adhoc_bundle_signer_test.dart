// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/adhoc_bundle_signer.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../../host_operations_fixtures.dart';
import '../mach_o_linkedit_aligner_test.dart';
import '../support/linkable_macho_fixture.dart';
import '../support/native_test_file_system.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('xcross-adhoc-bundle-signer-');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  bool hasCodeSignature(Uint8List bytes) {
    final file = MachOFile.parse(
      bytes,
      invalid: (msg) => throw StateError(msg),
    );
    return file.commands.any((c) => c.type == 0x1d);
  }

  Uint8List dylibBytes() {
    final bytes = linkableMachO();
    ByteData.sublistView(bytes).setUint32(12, 0x6, Endian.little);
    return bytes;
  }

  test(
    'signs app, Frameworks (.framework & .dylib), PlugIns and Extensions (.appex) bottom-up',
    () async {
      final appDir = p.join(root.path, 'Sample.app');
      final fwDir = p.join(appDir, 'Frameworks', 'DynKit.framework');
      final staticFwDir = p.join(appDir, 'Frameworks', 'StaticKit.framework');
      final dylibPath = p.join(appDir, 'Frameworks', 'libHelper.dylib');
      final pluginDir = p.join(appDir, 'PlugIns', 'ShareExt.appex');
      final pluginFwDir = p.join(pluginDir, 'Frameworks', 'ExtKit.framework');
      // An ExtensionKit extension, which Xcode embeds in Extensions/.
      final extensionKitDir = p.join(appDir, 'Extensions', 'ReportExt.appex');
      Directory(extensionKitDir).createSync(recursive: true);

      Directory(fwDir).createSync(recursive: true);
      Directory(staticFwDir).createSync(recursive: true);
      Directory(pluginFwDir).createSync(recursive: true);

      void writeXmlPlist(String dir, String id, String exec) {
        final xml = PropertyListSerialization.stringWithPropertyList({
          'CFBundleIdentifier': id,
          'CFBundleExecutable': exec,
        });
        File(p.join(dir, 'Info.plist')).writeAsStringSync(xml);
      }

      writeXmlPlist(appDir, 'com.example.sample', 'Runner');
      writeXmlPlist(fwDir, 'com.example.dynkit', 'DynKit');
      writeXmlPlist(pluginDir, 'com.example.sample.share', 'ShareExt');
      writeXmlPlist(pluginFwDir, 'com.example.extkit', 'ExtKit');
      writeXmlPlist(extensionKitDir, 'com.example.sample.report', 'ReportExt');

      final appBin = p.join(appDir, 'Runner');
      final fwBin = p.join(fwDir, 'DynKit');
      final staticFwBin = p.join(staticFwDir, 'StaticKit');
      final pluginBin = p.join(pluginDir, 'ShareExt');
      final pluginFwBin = p.join(pluginFwDir, 'ExtKit');

      File(appBin).writeAsBytesSync(linkableMachO());
      File(fwBin).writeAsBytesSync(dylibBytes());
      File(staticFwBin).writeAsStringSync('!<arch>\n');
      File(dylibPath).writeAsBytesSync(dylibBytes());
      File(pluginBin).writeAsBytesSync(linkableMachO());
      File(pluginFwBin).writeAsBytesSync(dylibBytes());
      final extensionKitBin = p.join(extensionKitDir, 'ReportExt');
      File(extensionKitBin).writeAsBytesSync(linkableMachO());

      final signer = AdHocBundleSigner(
        fileSystem: const NativeTestFileSystem(),
        paths: p.context,
        log: fixtureLog(),
      );
      await signer.signAppBundle(
        appDir,
        fallbackBundleId: 'com.example.fallback',
      );

      for (final bin in [
        appBin,
        fwBin,
        dylibPath,
        pluginBin,
        pluginFwBin,
        extensionKitBin,
      ]) {
        expect(hasCodeSignature(File(bin).readAsBytesSync()), isTrue);
      }
      expect(File(staticFwBin).readAsStringSync(), '!<arch>\n');
    },
  );

  test(
    'skips non-arm64 thin Mach-O, handles BOM Info.plist, and errors when required app binary missing',
    () async {
      final appDir = p.join(root.path, 'Bom.app');
      Directory(appDir).createSync(recursive: true);
      const infoXml =
          '<?xml version="1.0" encoding="UTF-8"?>\n'
          '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
          '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
          '<plist version="1.0"><dict>\n'
          '<key>CFBundleExecutable</key><string>CustomExec</string>\n'
          '<key>CFBundleIdentifier</key><string>com.example.bom</string>\n'
          '</dict></plist>';
      File(
        p.join(appDir, 'Info.plist'),
      ).writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode(infoXml)]);

      final signer = AdHocBundleSigner(
        fileSystem: const NativeTestFileSystem(),
        paths: p.context,
        log: fixtureLog(),
      );
      await expectLater(
        signer.signAppBundle(appDir, fallbackBundleId: 'com.example.bom'),
        throwsA(isA<XcrossError>()),
      );

      final x86 = Uint8List(64);
      ByteData.sublistView(x86)
        ..setUint32(0, 0xFEEDFACF, Endian.little)
        ..setUint32(4, 0x01000007, Endian.little);
      final customBin = p.join(appDir, 'CustomExec');
      File(customBin).writeAsBytesSync(x86);

      // Misaligned string table inside an arm64 framework binary gets aligned
      // before signing when alignLinkedit is true.
      final misalignedFw = p.join(appDir, 'Frameworks', 'Odd.framework');
      Directory(misalignedFw).createSync(recursive: true);
      final oddBin = p.join(misalignedFw, 'Odd');
      File(oddBin).writeAsBytesSync(
        buildMachO(
          indirectCount: 171,
          strings: stringTable('_sym', padding: 8),
        ),
      );

      await signer.signAppBundle(appDir, fallbackBundleId: 'com.example.bom');
      expect(File(customBin).readAsBytesSync(), x86);
      expect(readSymtab(File(oddBin).readAsBytesSync()).offset % 8, 0);
    },
  );
}
