// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/compose/gradle_kmp_metadata.dart';
import 'package:xcross/src/shared/compose/kmp_entry_discovery.dart';
import 'package:xcross/src/shared/compose/models/compose_build_options.dart';
import 'package:xcross/src/shared/compose/project/ios_app_config.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swift/swift_host_paths.dart';
import 'package:xcross/src/shared/errors/errors.dart';

@internal
final class KmpProjectDetector {
  KmpProjectDetector({
    required this.files,
    required this.log,
    required this.root,
    this.bundleIdOverride,
    this.appNameOverride,
    this.gradleTarget = 'iosArm64',
    this.entry = ComposeEntryPreference.auto,
    this.iosAppDirOverride,
    this.configuration = ComposeConfiguration.debug,
  }) : metadata = GradleKmpMetadataParser(log),
       entries = KmpEntryDiscovery(files);

  final HostFileSystemInterface files;
  final Log log;
  final ComposeConfiguration configuration;
  final GradleKmpMetadataParser metadata;
  final KmpEntryDiscovery entries;
  final String root;
  final String? bundleIdOverride;
  final String? appNameOverride;
  final String gradleTarget;
  final ComposeEntryPreference entry;

  /// `--ios-app-dir`: the iOS app directory, absolute or relative to [root].
  final String? iosAppDirOverride;

  KmpProject detect() {
    final rootDir = files.directory(root);
    if (!rootDir.existsSync()) {
      throw XcrossError('KMP project root not found: $root');
    }
    final modules = _includedModules();
    final candidates = _composeCandidates(modules);
    final iosApp = IosAppConfigLoader(files);
    final iosAppDir = iosApp.resolve(root, explicit: iosAppDirOverride);
    final host = iosAppDir == null || !files.directory(iosAppDir).existsSync()
        ? null
        : resolveSwiftHostSources(files, iosAppDir);
    final chosen = candidates.length == 1
        ? candidates.first
        : entries.pickBySwiftImport(candidates, host: host);
    final found = entries.classifyEntry(
      chosen.modulePath,
      root,
      host: host,
      entry: entry,
    );
    for (final w in {...?host?.warnings, ...found.warnings}) {
      log.logWarn(w);
    }
    final iosConfig = iosAppDir == null
        ? null
        : iosApp.loadFrom(
            iosAppDir,
            configuration: configuration == ComposeConfiguration.release
                ? 'Release'
                : 'Debug',
          );
    final undefined = iosConfig?.undefinedBundleIdSettings ?? const [];
    if (bundleIdOverride == null && undefined.isNotEmpty) {
      log.logWarn(
        'PRODUCT_BUNDLE_IDENTIFIER of the iOS app references undefined '
        'settings: ${undefined.join(', ')}. Pass --bundle-id or define them.',
      );
    }
    final defaults = _defaultIdentity(root);
    // A blank `--app-name` is no override: it must not become the name.
    final explicitAppName = _nonEmpty(appNameOverride?.trim());
    return KmpProject(
      root: root,
      modulePath: chosen.modulePath,
      moduleName: chosen.moduleName,
      baseName: chosen.baseName,
      entryKind: found.kind,
      isStaticFramework: chosen.isStaticFramework,
      // An xcconfig that sets only some keys (the bundle id often lives in
      // the Xcode project instead) must not produce an empty identity.
      bundleId:
          bundleIdOverride ??
          _nonEmpty(iosConfig?.bundleId) ??
          defaults.bundleId,
      appName:
          explicitAppName ??
          _nonEmpty(iosConfig?.productName) ??
          defaults.appName,
      appNameOverridden: explicitAppName != null,
      entryClass: found.entryClass,
      entrySelector: found.entrySelector,
      swiftAppDir: found.swiftAppDir,
      iosAppDir: iosAppDir,
      swiftSources: found.swiftSources,
      swiftImports: found.swiftImports,
      iosConfig: iosConfig,
    );
  }

  List<ComposeModuleSpec> _includedModules() {
    final settings = findFile(root, ['settings.gradle.kts', 'settings.gradle']);
    if (settings == null) {
      throw XcrossError(
        'No settings.gradle.kts found in $root. Is this a Gradle KMP project?',
      );
    }
    final modules = metadata.parseIncludedModules(
      settings.readAsStringSync(),
      root,
    );
    if (modules.isEmpty) {
      throw XcrossError('No included modules found in ${settings.path}.');
    }
    return modules;
  }

  List<ComposeCandidate> _composeCandidates(List<ComposeModuleSpec> modules) {
    final candidates = <ComposeCandidate>[];
    for (final module in modules) {
      final candidate = _composeCandidate(module);
      if (candidate != null) candidates.add(candidate);
    }
    if (candidates.isEmpty) {
      final target = gradleTarget;
      throw XcrossError(
        'No KMP module with $target() + binaries.framework found in $root. '
        'Declare $target in your build.gradle.kts files or select '
        'another --target-platform supported by the project.',
      );
    }
    return candidates;
  }

  ComposeCandidate? _composeCandidate(ComposeModuleSpec module) {
    final target = gradleTarget;
    final buildFile = findFile(module.diskPath, [
      'build.gradle.kts',
      'build.gradle',
    ]);
    if (buildFile == null) return null;
    final content = metadata.stripComments(buildFile.readAsStringSync());
    if (!metadata.hasIosTarget(content, target) ||
        !metadata.hasFrameworkBlock(content)) {
      return null;
    }
    final framework = metadata.frameworkMetadata(
      content,
      defaultBaseName: _capitalize(module.leaf),
      buildFile: buildFile.path,
      target: target,
    );
    return ComposeCandidate(
      module.gradleId,
      module.diskPath,
      framework.baseName,
      isStaticFramework: framework.isStatic,
    );
  }

  File? findFile(String dir, List<String> names) {
    for (final name in names) {
      final file = files.file(p.join(dir, name));
      if (file.existsSync()) return file;
    }
    return null;
  }
}

String _capitalize(String value) =>
    value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);

@internal
final class ComposeIdentity {
  const ComposeIdentity(this.bundleId, this.appName);
  final String bundleId;
  final String appName;
}

ComposeIdentity _defaultIdentity(String root) {
  final rawName = p.basename(root);
  final words = RegExp(
    '[A-Za-z0-9]+',
  ).allMatches(rawName).map((m) => m.group(0)!).toList();
  final appName = words.isEmpty ? 'Kmp App' : words.join(' ');
  final bundleLeaf = words.join().toLowerCase();
  return ComposeIdentity(
    'com.example.${bundleLeaf.isEmpty ? 'kmpapp' : bundleLeaf}',
    appName,
  );
}

String? _nonEmpty(String? value) =>
    value == null || value.isEmpty ? null : value;
