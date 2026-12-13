// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/src/host/shared/file_system_file_permissions.dart';
import 'package:apple_developer_kit/src/shared/signing/bundle_tree.dart';
import 'package:apple_developer_kit/src/shared/signing/code_resources.dart';
import 'package:apple_developer_kit/src/shared/signing/macho_format.dart';
import 'package:apple_developer_kit/src/shared/signing/macho_signer.dart';
import 'package:apple_developer_kit/src/shared/signing/plist.dart';
import 'package:cli_kit/shared/platform/file_system_inspection.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';

/// Writes ad-hoc code signatures (`codesign -s -`) that carry entitlements.
///
/// Needs no certificate or profile, so it runs at build time on Linux and
/// Windows. The result is what an unsigned `.ipa` should contain: external
/// re-signers (Sideloadly, AltStore, zsign, `fastlane resign`) take the
/// entitlements they apply from the binary's existing signature.
abstract final class AdHocSigner {
  /// Returns [bytes], a thin arm64 Mach-O, with its signature replaced.
  ///
  /// [entitlements] are embedded only for an `MH_EXECUTE`; a library gets an
  /// empty entitlement blob. [infoPlist] is hashed into special slot -1.
  /// Throws `AppleError` for a Mach-O the signer cannot lay out.
  static Uint8List sign(
    Uint8List bytes, {
    required String path,
    required String identifier,
    required Map<String, Object?> entitlements,
    Uint8List? infoPlist,
  }) => MachOSigner.adHoc().signBytes(
    path: path,
    bytes: bytes,
    identifier: identifier,
    teamIdentifier: null,
    entitlements: entitlements,
    infoPlistBytes: infoPlist,
  );

  static Future<bool> signFramework(
    PlatformHostInterface host,
    String framework,
  ) async {
    final fs = host.fileSystem;
    final paths = host.paths.context;
    final executable = paths.basenameWithoutExtension(framework);
    final binary = fs.file(paths.join(framework, executable));
    final info = fs.file(paths.join(framework, 'Info.plist'));
    final signature = paths.join(framework, '_CodeSignature');
    final resources = fs.file(paths.join(signature, 'CodeResources'));
    if (fs.typeSync(binary.path, followLinks: false) !=
            FileSystemEntityType.file ||
        fs.typeSync(info.path, followLinks: false) !=
            FileSystemEntityType.file ||
        fs.typeSync(signature, followLinks: false) ==
            FileSystemEntityType.link ||
        fs.typeSync(resources.path, followLinks: false) ==
            FileSystemEntityType.link) {
      return false;
    }
    final plist = await info.readAsBytes();
    final Object metadata;
    try {
      metadata = decodePropertyList(plist);
    } on Object {
      return false;
    }
    if (metadata is! Map ||
        metadata['CFBundleExecutable'] != executable ||
        metadata['CFBundlePackageType'] != 'FMWK') {
      return false;
    }
    final id = metadata['CFBundleIdentifier'];
    if (id is! String || id.trim().isEmpty) return false;
    const mhDylib = 0x6;
    final bytes = await binary.readAsBytes();
    try {
      if (MachOLayout.parse(bytes, binary.path).fileType != mhDylib) {
        return false;
      }
    } on AppleError {
      return false;
    }
    final services = AppleHostServices(
      host: host,
      machineIdentity: const AdHocSigningIdentity(),
      permissions: FileSystemAppleFilePermissions(fs),
    );
    final tree = BundleTree(hostServices: services);
    final entries = tree.readEntries(
      framework,
      tree.resolveDirectory(framework, framework),
    );
    final seal = CodeResourcesBuilder(hostServices: services).build(
      candidates: [
        for (final entry in entries)
          if (entry.type == FileSystemEntityType.file ||
              entry.type == FileSystemEntityType.link)
            SealCandidate(
              path: entry.path,
              relativePath: entry.relativePath,
              isSymlink: entry.type == FileSystemEntityType.link,
            ),
      ],
      executableRelativePath: executable,
      bundleRelativePath: paths.basename(framework),
      rootPath: framework,
    );
    final signed = MachOSigner.adHoc().signBytes(
      path: binary.path,
      bytes: bytes,
      identifier: id,
      teamIdentifier: null,
      entitlements: const {},
      infoPlistBytes: plist,
      codeResourcesBytes: seal,
    );
    await resources.parent.create(recursive: true);
    await resources.writeAsBytes(seal);
    await binary.writeAsBytes(signed);
    return true;
  }
}

@internal
final class AdHocSigningIdentity implements MachineIdentityProvider {
  const AdHocSigningIdentity();

  @override
  Future<String> read() =>
      throw UnsupportedError('Ad-hoc signing has no machine identity');
}
