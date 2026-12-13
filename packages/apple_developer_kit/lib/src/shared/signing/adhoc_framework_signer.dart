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
import 'package:apple_developer_kit/src/shared/signing/internal/single_arm64_image.dart';
import 'package:apple_developer_kit/src/shared/signing/macho_format.dart';
import 'package:apple_developer_kit/src/shared/signing/macho_signer.dart';
import 'package:apple_developer_kit/src/shared/signing/plist.dart';
import 'package:cli_kit/shared/platform/file_system_inspection.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';

@internal
abstract final class AdHocFrameworkSigner {
  static Future<bool> signFramework(
    PlatformHostInterface host,
    String framework, {
    bool universal = false,
    Uint8List Function(Uint8List)? prepareForSigning,
  }) async {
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
      adHocIosFramework: true,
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
    final signed = MachOSigner.adHocIosFramework().signBytes(
      path: binary.path,
      bytes: prepareForSigning?.call(bytes) ?? bytes,
      identifier: id,
      teamIdentifier: null,
      entitlements: const {},
      infoPlistBytes: plist,
      codeResourcesBytes: seal,
    );
    final image = universal
        ? SingleArm64Image.wrap(signed, binary.path)
        : signed;
    await resources.parent.create(recursive: true);
    await resources.writeAsBytes(seal);
    await binary.writeAsBytes(image);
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
