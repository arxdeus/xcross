// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/inspect/plist_reader.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';

/// Prepares a workspace SDK without modifying the installed SDK.
@internal
Future<String> prepareSwiftBuildSdk<T extends PlatformHostInterface>({
  required T host,
  required SwiftPmArtifactFileSystem artifactFileSystem,
  required String iosSdk,
  required String outputDir,
  required Map<String, Object> settings,
}) async {
  final fs = artifactFileSystem;
  final p = host.paths.context;
  final source = fs.processPath(
    await fs.directory(iosSdk).resolveSymbolicLinks(),
  );
  final json = fs.file(p.join(source, 'SDKSettings.json'));
  final plist = fs.file(p.join(source, 'SDKSettings.plist'));
  if (!json.existsSync() && !plist.existsSync()) {
    throw _missingSdkMetadata(source, 'SDKSettings.json or SDKSettings.plist');
  }
  final metadata = json.existsSync()
      ? jsonDecode(await json.readAsString()) as Map<String, Object?>
      : readPlist(await plist.readAsBytes())?.dictionary;
  if (metadata == null) throw FormatException('Invalid SDK settings: $source');
  for (final key in ['DefaultProperties', 'CustomProperties']) {
    metadata[key] = <String, Object?>{
      ...?(metadata[key] as Map?)?.cast<String, Object?>(),
      ...settings,
    };
  }
  final files = <String, List<int>>{
    'SDKSettings.json': utf8.encode(jsonEncode(metadata)),
    'SDKSettings.plist': utf8.encode(
      PropertyListSerialization.stringWithPropertyList(metadata),
    ),
  };
  final directories = <String, String>{};
  await for (final entry in fs.directory(source).list(followLinks: false)) {
    final name = p.basename(entry.path);
    if (files.containsKey(name)) continue;
    final path = p.join(source, name);
    final type = fs.typeSync(path);
    if (type == FileSystemEntityType.directory) {
      directories[name] = path;
    } else if (type == FileSystemEntityType.file) {
      files[name] = await fs.file(path).readAsBytes();
    }
  }

  final installed = p.dirname(p.dirname(p.dirname(source)));
  if (!installed.endsWith('.platform')) {
    throw FileSystemException(
      'Expected an SDK inside an Apple platform',
      source,
    );
  }
  final platformInfo = fs.file(p.join(installed, 'Info.plist'));
  if (!platformInfo.existsSync()) {
    throw _missingSdkMetadata(installed, 'Info.plist');
  }
  final info = await platformInfo.readAsBytes();
  final output = p.normalize(p.absolute(outputDir));
  var ancestor = output;
  while (fs.typeSync(ancestor, followLinks: false) ==
      FileSystemEntityType.notFound) {
    final parent = p.dirname(ancestor);
    if (parent == ancestor) {
      throw FileSystemException('Missing output root', output);
    }
    ancestor = parent;
  }
  final resolved = fs.processPath(
    await fs.directory(ancestor).resolveSymbolicLinks(),
  );
  if (p.equals(installed, resolved) || p.isWithin(installed, resolved)) {
    throw FileSystemException('Cannot stage inside installed SDK', output);
  }
  final root = p.join(output, 'Platforms');
  final platform = p.join(root, p.basename(installed));
  final developer = p.join(platform, 'Developer');
  final sdks = p.join(developer, 'SDKs');
  final sdk = p.join(sdks, p.basename(source));
  for (final path in [output, root, platform, developer, sdks, sdk]) {
    await fs.directory(path).create(recursive: true);
    if (await fs.isLinkOrReparsePoint(path) ||
        p.equals(
          installed,
          fs.processPath(await fs.directory(path).resolveSymbolicLinks()),
        )) {
      throw FileSystemException('Refusing unsafe SDK output', path);
    }
  }
  final usr = p.join(installed, 'Developer', 'usr');
  final aliases = {
    if (fs.directory(usr).existsSync()) p.join(developer, 'usr'): usr,
    for (final entry in directories.entries)
      p.join(sdk, entry.key): entry.value,
  };
  for (final entry in aliases.entries) {
    final alias = entry.key;
    if (fs.typeSync(alias, followLinks: false) ==
        FileSystemEntityType.notFound) {
      await fs.createAlias(alias, entry.value);
    } else if (!await fs.isAliasTo(alias, entry.value)) {
      throw FileSystemException('Unexpected SDK directory alias', alias);
    }
  }
  final projected = {
    p.join(platform, 'Info.plist'): info,
    for (final entry in files.entries) p.join(sdk, entry.key): entry.value,
  };
  for (final entry in projected.entries) {
    final path = entry.key;
    final file = fs.file(path);
    if (fs.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      if (await fs.isLinkOrReparsePoint(path)) {
        throw FileSystemException('Unexpected SDK projection file', path);
      }
      if (sha256.convert(await file.readAsBytes()) ==
          sha256.convert(entry.value)) {
        continue;
      }
    }
    final staging = await fs.directory(root).createTemp();
    try {
      final temp = fs.file(p.join(staging.path, 'contents'));
      await temp.writeAsBytes(entry.value);
      await temp.rename(file.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }
  return sdk;
}

SwiftPmError _missingSdkMetadata(String directory, String metadata) =>
    SwiftPmError(
      'Swift Build requires $metadata in $directory. '
      'Reinstall the Darwin SDK with `xcross sdk install <Xcode.xip>`.',
    );
