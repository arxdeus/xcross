// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/adhoc_signer.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// iOS Simulator policy for building and ad-hoc signing Swift/Xcode apps.
@internal
final class SimulatorSwiftAppTarget<T extends PlatformHostInterface>
    extends BaseSwiftAppTarget<T>
    implements SimulatorTargetInterface<T> {
  SimulatorSwiftAppTarget(SimulatorTargetInterface<T> super.iosTarget);

  static const _machoMagic64 = 0xFEEDFACF;
  static const _cpuTypeArm64 = 0x0100000C;

  @override
  String get linkerPlatform => 'ios-simulator';

  @override
  String get compilerRtName => 'libclang_rt.iossim.a';

  @override
  String get sdkConditionKey => 'iphonesimulator';

  @override
  String get xcframeworkLibraryPlatform => 'ios';

  @override
  String get swiftModuleSliceFilename =>
      'arm64-apple-ios-simulator.swiftmodule';

  @override
  bool get embedsEntitlements => false;

  @override
  bool get requiresArm64DeviceCapability => false;

  @override
  bool get embedsEmptyFrameworkStubs => true;

  @override
  bool matchesXcframeworkSlice({
    required String? supportedPlatform,
    required String? platformVariant,
    required List<String> architectures,
  }) =>
      supportedPlatform == 'ios' &&
      platformVariant == 'simulator' &&
      architectures.contains('arm64');

  @override
  bool matchesSdkCondition(String condition) =>
      matchesWildcardCondition(condition, sdkConditionKey);

  @override
  String outputDirectory(String projectRoot) =>
      host.paths.context.join(projectRoot, 'build', 'xcross-ios', 'simulator');

  @override
  void validateOutput({required bool ipa}) {
    if (ipa) {
      throw XcrossError(
        'Cannot build an .ipa archive for the iOS Simulator target.',
      );
    }
  }

  @override
  Future<void> postAssembleSign(
    String appPath, {
    required String bundleId,
    required Log log,
  }) async {
    final fs = host.fileSystem;
    final paths = host.paths.context;

    await _signFrameworksDir(
      paths.join(appPath, 'Frameworks'),
      parentBundleId: bundleId,
      log: log,
    );

    final pluginsDir = fs.directory(paths.join(appPath, 'PlugIns'));
    if (pluginsDir.existsSync()) {
      final entries = pluginsDir.listSync(followLinks: false).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final entry in entries) {
        if (entry is Directory && entry.path.endsWith('.appex')) {
          final extName = paths.basenameWithoutExtension(entry.path);
          await _signFrameworksDir(
            paths.join(entry.path, 'Frameworks'),
            parentBundleId: '$bundleId.$extName',
            log: log,
          );
          await _signBundle(
            entry.path,
            fallbackIdentifier: '$bundleId.$extName',
            log: log,
            requiredBinary: true,
          );
        }
      }
    }

    await _signBundle(
      appPath,
      fallbackIdentifier: bundleId,
      log: log,
      requiredBinary: true,
    );
  }

  Future<void> _signFrameworksDir(
    String frameworksPath, {
    required String parentBundleId,
    required Log log,
  }) async {
    final fs = host.fileSystem;
    final paths = host.paths.context;
    final dir = fs.directory(frameworksPath);
    if (!dir.existsSync()) return;

    final entries = dir.listSync(followLinks: false).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in entries) {
      if (entry is Directory && entry.path.endsWith('.framework')) {
        final fwName = paths.basenameWithoutExtension(entry.path);
        await _signBundle(
          entry.path,
          fallbackIdentifier: '$parentBundleId.framework.$fwName',
          log: log,
          requiredBinary: false,
        );
      } else if (entry is File && entry.path.endsWith('.dylib')) {
        final dylibName = paths.basename(entry.path);
        await _signMachOFile(
          entry.path,
          identifier: dylibName,
          infoPlist: null,
          log: log,
        );
      }
    }
  }

  Future<void> _signBundle(
    String bundlePath, {
    required String fallbackIdentifier,
    required Log log,
    required bool requiredBinary,
  }) async {
    final fs = host.fileSystem;
    final paths = host.paths.context;
    final infoPlistFile = fs.file(paths.join(bundlePath, 'Info.plist'));
    Uint8List? infoPlistBytes;
    var executableName = paths.basenameWithoutExtension(bundlePath);
    var identifier = fallbackIdentifier;

    if (infoPlistFile.existsSync()) {
      infoPlistBytes = await infoPlistFile.readAsBytes();
      Object? parsed;
      try {
        parsed = SwiftBuildHelpers.parsePlistBytes(infoPlistBytes);
      } on Object {
        parsed = null;
      }
      if (parsed is Map) {
        final exec = parsed['CFBundleExecutable'];
        if (exec is String && exec.isNotEmpty) {
          executableName = exec;
        }
        final id = parsed['CFBundleIdentifier'];
        if (id is String && id.isNotEmpty) {
          identifier = id;
        }
      }
    }

    final binaryPath = paths.join(bundlePath, executableName);
    if (!fs.file(binaryPath).existsSync()) {
      if (requiredBinary) {
        throw XcrossError(
          'Expected bundle executable at $binaryPath for ad-hoc simulator signing.',
        );
      }
      return;
    }

    await _signMachOFile(
      binaryPath,
      identifier: identifier,
      infoPlist: infoPlistBytes,
      log: log,
    );
  }

  Future<void> _signMachOFile(
    String binaryPath, {
    required String identifier,
    required Uint8List? infoPlist,
    required Log log,
  }) async {
    final fs = host.fileSystem;
    final file = fs.file(binaryPath);
    final bytes = await file.readAsBytes();
    if (!_isThinArm64MachO(bytes)) {
      log.logTrace(
        'Skipping ad-hoc signing for non-Mach-O or universal binary: $binaryPath',
      );
      return;
    }

    try {
      final signed = AdHocSigner.sign(
        bytes,
        path: binaryPath,
        identifier: identifier,
        entitlements: const {},
        infoPlist: infoPlist,
      );
      await file.writeAsBytes(signed, flush: true);
      fs.makeExecutable(binaryPath);
    } on AppleError catch (error) {
      log.logWarn('Skipping ad-hoc signing for $binaryPath: ${error.message}');
    }
  }

  bool _isThinArm64MachO(Uint8List bytes) {
    if (bytes.length < 32) return false;
    final data = ByteData.sublistView(bytes);
    return data.getUint32(0, Endian.little) == _machoMagic64 &&
        data.getUint32(4, Endian.little) == _cpuTypeArm64;
  }
}
