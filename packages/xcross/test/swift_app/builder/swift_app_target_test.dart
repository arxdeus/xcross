// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';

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
}
