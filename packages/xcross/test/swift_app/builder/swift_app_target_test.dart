// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/static_framework_stubs.dart';

import '../../apple/support/linkable_macho_fixture.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  test('IPhoneSwiftAppTarget exposes device settings and accepts ipa', () {
    final target = harness.iphoneTarget();
    final ctx = harness.paths;
    final projectRoot = ctx.join(harness.rootDir.path, 'MyApp');

    expect(target.linkerPlatform, 'ios');
    expect(target.compilerRtName, 'libclang_rt.ios.a');
    expect(target.sdkConditionKey, 'iphoneos');
    expect(target.xcframeworkLibraryPlatform, 'ios');
    expect(target.swiftModuleSliceFilename, 'arm64-apple-ios.swiftmodule');
    expect(target.embedsEntitlements, isTrue);
    expect(target.requiresArm64DeviceCapability, isTrue);
    expect(target.embedsEmptyFrameworkStubs, isFalse);

    expect(
      target.outputDirectory(projectRoot),
      ctx.join(projectRoot, 'build', 'xcross-ios'),
    );
    expect(
      target.intermediatesDirectory(projectRoot),
      ctx.join(projectRoot, 'build', 'xcross-ios', 'intermediates'),
    );
    expect(() => target.validateOutput(ipa: true), returnsNormally);
    expect(() => target.validateOutput(ipa: false), returnsNormally);

    expect(
      target.matchesXcframeworkSlice(
        supportedPlatform: 'ios',
        platformVariant: null,
        architectures: ['arm64'],
      ),
      isTrue,
    );
    expect(
      target.matchesXcframeworkSlice(
        supportedPlatform: 'ios',
        platformVariant: 'simulator',
        architectures: ['arm64'],
      ),
      isFalse,
    );

    expect(target.matchesSdkCondition('iphoneos'), isTrue);
    expect(target.matchesSdkCondition('iphoneos*'), isTrue);
    expect(target.matchesSdkCondition('iphone*'), isTrue);
    expect(target.matchesSdkCondition('iphonesimulator*'), isFalse);
  });

  test('SimulatorSwiftAppTarget exposes simulator policy and rejects ipa', () {
    final target = harness.simulatorTarget();
    final ctx = harness.paths;
    final projectRoot = ctx.join(harness.rootDir.path, 'MyApp');

    expect(target.linkerPlatform, 'ios-simulator');
    expect(target.compilerRtName, 'libclang_rt.iossim.a');
    expect(target.sdkConditionKey, 'iphonesimulator');
    expect(target.xcframeworkLibraryPlatform, 'ios');
    expect(
      target.swiftModuleSliceFilename,
      'arm64-apple-ios-simulator.swiftmodule',
    );
    expect(target.embedsEntitlements, isFalse);
    expect(target.requiresArm64DeviceCapability, isFalse);
    expect(target.embedsEmptyFrameworkStubs, isTrue);

    expect(
      target.outputDirectory(projectRoot),
      ctx.join(projectRoot, 'build', 'xcross-ios', 'simulator'),
    );
    expect(
      target.intermediatesDirectory(projectRoot),
      ctx.join(
        projectRoot,
        'build',
        'xcross-ios',
        'simulator',
        'intermediates',
      ),
    );
    expect(() => target.validateOutput(ipa: false), returnsNormally);
    expect(() => target.validateOutput(ipa: true), throwsA(isA<XcrossError>()));

    expect(
      target.matchesXcframeworkSlice(
        supportedPlatform: 'ios',
        platformVariant: 'simulator',
        architectures: ['arm64', 'x86_64'],
      ),
      isTrue,
    );
    expect(
      target.matchesXcframeworkSlice(
        supportedPlatform: 'ios',
        platformVariant: null,
        architectures: ['arm64'],
      ),
      isFalse,
    );

    expect(target.matchesSdkCondition('iphonesimulator*'), isTrue);
    expect(target.matchesSdkCondition('iphoneos*'), isFalse);
  });

  test(
    'SimulatorSwiftAppTarget postAssembleSign signs app, dynamic frameworks, '
    'dylibs, and plugins with pure-Dart AdHocSigner without codesign',
    () async {
      final target = harness.simulatorTarget();
      final ctx = harness.paths;
      final appDir = ctx.join(harness.rootDir.path, 'Sample.app');
      final fwDir = ctx.join(appDir, 'Frameworks', 'DynKit.framework');
      final staticFwDir = ctx.join(appDir, 'Frameworks', 'StaticKit.framework');
      final dylibPath = ctx.join(appDir, 'Frameworks', 'libSwiftHelper.dylib');
      final pluginDir = ctx.join(appDir, 'PlugIns', 'WidgetExt.appex');

      Directory(appDir).createSync(recursive: true);
      Directory(fwDir).createSync(recursive: true);
      Directory(staticFwDir).createSync(recursive: true);
      Directory(pluginDir).createSync(recursive: true);

      void writeInfoPlist(String bundleDir, String id, String exec) {
        final data = PropertyListSerialization.dataWithPropertyList({
          'CFBundleIdentifier': id,
          'CFBundleExecutable': exec,
        });
        File(ctx.join(bundleDir, 'Info.plist')).writeAsBytesSync(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      }

      writeInfoPlist(appDir, 'com.example.sample', 'Sample');
      writeInfoPlist(fwDir, 'com.example.dynkit', 'DynKit');
      writeInfoPlist(pluginDir, 'com.example.sample.widget', 'WidgetExt');

      final appBin = ctx.join(appDir, 'Sample');
      final fwBin = ctx.join(fwDir, 'DynKit');
      final staticFwBin = ctx.join(staticFwDir, 'StaticKit');
      final pluginBin = ctx.join(pluginDir, 'WidgetExt');

      File(appBin).writeAsBytesSync(Uint8List.fromList(linkableMachODylib()));
      File(fwBin).writeAsBytesSync(Uint8List.fromList(linkableMachODylib()));
      File(staticFwBin).writeAsStringSync('!<arch>\n');
      File(
        dylibPath,
      ).writeAsBytesSync(Uint8List.fromList(linkableMachODylib()));
      File(
        pluginBin,
      ).writeAsBytesSync(Uint8List.fromList(linkableMachODylib()));

      await target.postAssembleSign(
        appDir,
        bundleId: 'com.example.sample',
        log: harness.log,
      );

      for (final signedMachO in [appBin, fwBin, dylibPath, pluginBin]) {
        final bytes = File(signedMachO).readAsBytesSync();
        expect(
          hasMachOCodeSignature(bytes),
          isTrue,
          reason: 'Expected LC_CODE_SIGNATURE on $signedMachO',
        );
      }
      // Static archive inside .framework must be left untouched.
      expect(File(staticFwBin).readAsStringSync(), '!<arch>\n');
      // Never invokes external /usr/bin/codesign.
      expect(
        harness.processHandler.invocations.where(
          (call) => call.executable.contains('codesign'),
        ),
        isEmpty,
      );
    },
  );

  test(
    'SimulatorSwiftAppTarget ignores thin x86_64 Mach-O, handles AppleError on low-slack Mach-O, and parses UTF-8 BOM Info.plist',
    () async {
      final target = harness.simulatorTarget();
      final ctx = harness.paths;
      final appDir = ctx.join(harness.rootDir.path, 'X86Bom.app');
      final zeroSlackDir = ctx.join(
        appDir,
        'Frameworks',
        'ZeroSlack.framework',
      );
      final pluginDir = ctx.join(appDir, 'PlugIns', 'Widget.appex');
      Directory(zeroSlackDir).createSync(recursive: true);
      Directory(pluginDir).createSync(recursive: true);

      // UTF-8 BOM + XML Info.plist must parse CFBundleExecutable without error.
      const infoXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>CustomSimExe</string>
  <key>CFBundleIdentifier</key>
  <string>com.example.x86bom</string>
</dict>
</plist>
''';
      File(
        ctx.join(appDir, 'Info.plist'),
      ).writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode(infoXml)]);

      // Thin x86_64 Mach-O (magic 0xFEEDFACF, cputype 0x01000007).
      final x86MachO = Uint8List(64);
      ByteData.sublistView(x86MachO)
        ..setUint32(0, 0xFEEDFACF, Endian.little)
        ..setUint32(4, 0x01000007, Endian.little);
      final appBin = ctx.join(appDir, 'CustomSimExe');
      File(appBin).writeAsBytesSync(x86MachO);

      // Minimal 32-byte arm64 Mach-O lacking slack triggers AppleError handled gracefully.
      final zeroSlackArm64 = Uint8List(32);
      ByteData.sublistView(zeroSlackArm64)
        ..setUint32(0, 0xFEEDFACF, Endian.little)
        ..setUint32(4, 0x0100000C, Endian.little);
      File(
        ctx.join(zeroSlackDir, 'ZeroSlack'),
      ).writeAsBytesSync(zeroSlackArm64);

      final pluginBin = ctx.join(pluginDir, 'Widget');
      File(
        pluginBin,
      ).writeAsBytesSync(Uint8List.fromList(linkableMachODylib()));

      await target.postAssembleSign(
        appDir,
        bundleId: 'com.example.x86bom',
        log: harness.log,
      );

      expect(File(appBin).readAsBytesSync(), x86MachO);
      expect(hasMachOCodeSignature(File(pluginBin).readAsBytesSync()), isTrue);
      expect(
        harness.logOutput.stderrLines.join('\n'),
        contains('Skipping ad-hoc signing for'),
      );
    },
  );

  test(
    'IphoneSwiftAppTarget embeds StaticFrameworkStubs for static frameworks with device platform',
    () async {
      final iphone = harness.iphoneTarget();
      final ctx = harness.paths;
      final sdkPath = harness.resolveSyncFixtureToolchain(iphone).sdkPath;
      final productsDir = ctx.join(harness.rootDir.path, 'device-products');
      final staticFwDir = ctx.join(productsDir, 'StaticKit.framework');
      final appDir = ctx.join(harness.rootDir.path, 'DeviceStub.app');
      Directory(staticFwDir).createSync(recursive: true);
      Directory(appDir).createSync(recursive: true);

      final exePath = ctx.join(productsDir, 'DeviceApp');
      File(exePath).writeAsBytesSync(linkableMachO());
      File(ctx.join(staticFwDir, 'StaticKit')).writeAsStringSync('!<arch>\n');
      File(ctx.join(staticFwDir, 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>StaticKit</string>
  <key>MinimumOSVersion</key><string>15.0</string>
</dict>
</plist>
''');

      final assembler = SwiftBundleAssembler(
        target: iphone,
        resources: SwiftBundleResources(
          fileSystem: harness.host.fileSystem,
          paths: ctx,
          log: harness.log,
        ),
        log: harness.log,
      );
      await assembler.embedSwiftPmExecutableResult(
        SwiftPmExecutableResult(
          executablePath: exePath,
          dylibPaths: const [],
          modulesPath: productsDir,
        ),
        appPath: appDir,
        moduleName: 'DeviceApp',
        minimumOsVersion: '16.0',
        sdkVersion: '26.5',
      );
      await assembler.finalizeAppBundle(
        appPath: appDir,
        executableName: 'DeviceApp',
        bundleId: 'com.example.devicestub',
        sdkPath: sdkPath,
      );

      final stubBin = File(
        ctx.join(appDir, 'Frameworks', 'StaticKit.framework', 'StaticKit'),
      );
      expect(stubBin.existsSync(), isTrue);
      final stubBytes = stubBin.readAsBytesSync();
      final macho = MachOFile.parse(
        stubBytes,
        invalid: (msg) => throw StateError(msg),
      );
      expect(macho.fileType, MachOConstants.mhDylib);
      final buildCmd = macho.commands.singleWhere((c) => c.type == 0x32);
      final platform = ByteData.sublistView(
        stubBytes,
      ).getUint32(buildCmd.offset + 8, Endian.little);
      expect(platform, StaticFrameworkStubs.platformIos);
    },
  );
}
