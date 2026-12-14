// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/bundle/apple_resource_stager.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

@internal
const reservedPodResourceNames = {
  'runner',
  'info.plist',
  'frameworks',
  'plugins',
  'watch',
  'appclips',
  '_codesignature',
  'coderesources',
  'embedded.mobileprovision',
  'pkginfo',
  'assets.car',
  'sc_info',
  'swiftsupport',
};

/// Asset catalogs must be compiled together into the application's Assets.car.
@internal
StagedIosResources withPodCatalogs(
  StagedIosResources app,
  List<SwiftPmBundleResource> resources,
) {
  final catalogs = resources.where(_catalog).map((r) => r.source);
  if (catalogs.isEmpty) return app;
  return StagedIosResources(
    assetCatalogs: [...app.assetCatalogs, ...catalogs],
    storyboards: app.storyboards,
    xcstringsFiles: app.xcstringsFiles,
    xibFiles: app.xibFiles,
    appIconName: app.appIconName,
    alternateAppIconNames: app.alternateAppIconNames,
    includeAllAppIcons: app.includeAllAppIcons,
    accentColorName: app.accentColorName,
    deviceFamily: app.deviceFamily,
    infoPlistPath: app.infoPlistPath,
  );
}

bool _catalog(SwiftPmBundleResource resource) =>
    p.extension(resource.source).toLowerCase() == '.xcassets';

/// Compile outside the app first: generated output names (e.g. string
/// catalogs) aren't always known until staging. Only merge localization dirs.
@internal
Future<void> stagePodResources(
  AppleResourceStager stager,
  String app,
  List<SwiftPmBundleResource> resources,
  String minimumOsVersion, {
  Exception Function(String) collisionError = XcrossError.new,
}) async {
  void claim(Set<String> names, String name) {
    if (!names.add(name.toLowerCase())) {
      throw collisionError('CocoaPods resource collision: $name');
    }
  }

  if (resources.isEmpty) return;
  final fs = stager.fileSystem;
  final occupied = {...reservedPodResourceNames};
  final locales = <String, String>{};
  for (final entity in fs.directory(app).listSync(followLinks: false)) {
    final key = p.basename(entity.path).toLowerCase();
    occupied.add(key);
    if (entity is Directory && key.endsWith('.lproj')) {
      locales[key] = entity.path;
    }
  }
  final localized = <String, Set<String>>{};
  for (final resource in resources.where((r) => !_catalog(r))) {
    final temp = await fs.directory(p.dirname(app)).createTemp('pod-');
    try {
      await stager.compileAndStage(
        resourcePaths: [resource.source],
        bundleDir: temp.path,
        moduleName: 'Runner',
        minimumOsVersion: minimumOsVersion,
      );
      for (final entity in temp.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        final key = name.toLowerCase();
        final target = p.join(app, name);
        if (entity is Directory && key.endsWith('.lproj')) {
          if (!locales.containsKey(key)) {
            claim(occupied, name);
            locales[key] = (await fs.directory(target).create()).path;
          }
          final dir = locales[key]!;
          final names = localized.putIfAbsent(
            key,
            () => {
              for (final e in fs.directory(dir).listSync(followLinks: false))
                p.basename(e.path).toLowerCase(),
            },
          );
          for (final child in entity.listSync(followLinks: false)) {
            final file = p.basename(child.path);
            claim(names, file);
            await child.rename(p.join(dir, file));
          }
        } else {
          claim(occupied, name);
          await entity.rename(target);
        }
      }
    } finally {
      await temp.delete(recursive: true);
    }
  }
}
