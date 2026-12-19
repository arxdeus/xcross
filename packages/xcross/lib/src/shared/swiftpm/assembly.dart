// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/macho_dylib_rewriter.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_artifacts.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_manifest.dart';

@internal
final class SwiftPmAssembly<T extends PlatformHostInterface> {
  SwiftPmAssembly({required this.hostBuildServices, required this.fileSystem});

  final SwiftPmHostBuildServices<T> hostBuildServices;
  final SwiftPmArtifactFileSystem fileSystem;

  /// Finds and fixes every dylib emitted into SwiftPM's target output.
  ///
  /// [packageIdentities] maps the SwiftPM identity a package was staged under
  /// to the one Xcode gives it, for resource bundle identifiers (for
  /// example the versioned identities of Flutter plugins).
  Future<SwiftPmBuildResult> discoverAndRewriteDylibs(
    String targetDebugDir, {
    required String productName,
    String? staticLinkPlanProduct,
    Map<String, String> packageIdentities = const {},
    Set<String> promotedProducts = const {},
    SwiftPmBuildConfiguration? configuration,
    String manifestName = 'debug.yaml',
    bool swiftBuild = false,
  }) async {
    final extension = staticLinkPlanProduct == null ? 'dylib' : 'a';
    final aggregateName = 'lib$productName.$extension';
    final aggregateFile = fileSystem.file(
      p.join(targetDebugDir, aggregateName),
    );
    if (!aggregateFile.existsSync() || await aggregateFile.length() == 0) {
      throw SwiftPmError(
        'swift build did not produce the $productName library '
        '($aggregateName) in $targetDebugDir',
      );
    }
    final discovered = await _discoverProducts(
      targetDebugDir,
      productName: productName,
      staticLinkPlanProduct: staticLinkPlanProduct,
      promotedProducts: promotedProducts,
      packageIdentities: packageIdentities,
      swiftBuild: swiftBuild,
      manifestName: _resolveManifestName(
        configuration: configuration,
        manifestName: manifestName,
      ),
    );
    return SwiftPmBuildResult(
      libraryPath: p.absolute(
        fileSystem.processPath(p.join(targetDebugDir, aggregateName)),
      ),
      staticLinkArguments: discovered.staticLinkArguments,
      dylibPaths: discovered.dylibPaths,
      dynamicProducts: discovered.dynamicProducts,
      frameworkPaths: discovered.frameworkPaths,
      moduleMapFiles: discovered.moduleMapFiles,
      resourceBundlePaths: discovered.resourceBundlePaths,
      resourceBundles: discovered.resourceBundles,
      modulesDir: discovered.modulesPath,
    );
  }

  /// Finds the compiled Mach-O executable and all sibling dylibs, dynamic
  /// frameworks, resource bundles, Swift modules, and module maps in
  /// [targetOutputDir].
  ///
  /// Unlike [discoverAndRewriteDylibs], this does not require
  /// `lib<productName>.dylib`, and rewrites any sibling `.dylib` products plus
  /// the executable's load commands pointing to them.
  Future<SwiftPmExecutableResult> discoverExecutable(
    String targetOutputDir, {
    required String productName,
    String? executableName,
    Map<String, String> packageIdentities = const {},
    SwiftPmBuildConfiguration? configuration,
    String manifestName = 'debug.yaml',
    bool swiftBuild = false,
  }) async {
    final binaryName = executableName ?? productName;
    final binaryPath = p.join(targetOutputDir, binaryName);
    final executableFile = fileSystem.file(binaryPath);
    if (!executableFile.existsSync() || await executableFile.length() == 0) {
      throw SwiftPmError(
        'swift build did not produce the $productName executable '
        '($binaryName) in $targetOutputDir',
      );
    }
    final executablePath = p.absolute(fileSystem.processPath(binaryPath));
    final discovered = await _discoverProducts(
      targetOutputDir,
      productName: binaryName,
      packageIdentities: packageIdentities,
      swiftBuild: swiftBuild,
      manifestName: _resolveManifestName(
        configuration: configuration,
        manifestName: manifestName,
      ),
      rewriteExecutablePath: executablePath,
    );
    return SwiftPmExecutableResult(
      executablePath: executablePath,
      dylibPaths: discovered.dylibPaths,
      dynamicProducts: discovered.dynamicProducts,
      frameworkPaths: discovered.frameworkPaths,
      moduleMapFiles: discovered.moduleMapFiles,
      resourceBundlePaths: discovered.resourceBundlePaths,
      resourceBundles: discovered.resourceBundles,
      modulesPath: discovered.modulesPath,
    );
  }

  static String _resolveManifestName({
    required SwiftPmBuildConfiguration? configuration,
    required String manifestName,
  }) => manifestName != SwiftPmBuildConfiguration.debug.manifestName
      ? manifestName
      : (configuration?.manifestName ?? manifestName);

  Future<
    ({
      List<String> staticLinkArguments,
      List<String> dylibPaths,
      List<SwiftPmDynamicProduct> dynamicProducts,
      List<String> frameworkPaths,
      List<String> moduleMapFiles,
      List<String> resourceBundlePaths,
      List<SwiftPmResourceBundle> resourceBundles,
      String? modulesPath,
    })
  >
  _discoverProducts(
    String targetOutputDir, {
    required String productName,
    required Map<String, String> packageIdentities,
    required String manifestName,
    required bool swiftBuild,
    Set<String> promotedProducts = const {},
    String? rewriteExecutablePath,
    String? staticLinkPlanProduct,
  }) async {
    final dylibPaths = <String>[];
    final frameworkPaths = <String>[];
    final resourceBundlePaths = <String>[];
    final targets = <String>[];
    final artifacts = swiftBuild
        ? SwiftBuildArtifacts(targetOutputDir, fileSystem)
        : null;
    var hasSwiftModules = false;

    await for (final entity in fileSystem.directory(targetOutputDir).list()) {
      final entityName = p.basename(entity.path);
      final entityPath = p.join(targetOutputDir, entityName);
      final extension = p.extension(entityName);
      if (swiftBuild && extension == '.swiftmodule') {
        hasSwiftModules = true;
        continue;
      }
      if (entity is File && extension == '.dylib') {
        if (staticLinkPlanProduct != null &&
            entityName == 'lib$staticLinkPlanProduct.dylib') {
          continue;
        }
        dylibPaths.add(p.absolute(fileSystem.processPath(entityPath)));
        continue;
      }
      if (entity is! Directory) continue;
      if (extension == '.bundle') {
        resourceBundlePaths.add(p.absolute(fileSystem.processPath(entityPath)));
      } else if (extension == '.build') {
        targets.add(p.basenameWithoutExtension(entityName));
      } else if (extension == '.framework') {
        final binary = fileSystem.file(
          p.join(entityPath, p.basenameWithoutExtension(entityName)),
        );
        if (binary.existsSync() &&
            isDynamicLibrary(await binary.readAsBytes())) {
          frameworkPaths.add(p.absolute(fileSystem.processPath(entityPath)));
        }
      }
    }
    dylibPaths.sort();
    frameworkPaths.sort();

    final modulesPath = swiftBuild
        ? (hasSwiftModules ? targetOutputDir : null)
        : p.join(targetOutputDir, 'Modules');

    final scratchPath =
        artifacts?.scratch ?? p.dirname(p.dirname(targetOutputDir));
    late final manifest = fileSystem.file(p.join(scratchPath, manifestName));
    var copies = const <String, List<SwiftPmBundleResource>>{};
    var versions = const <String, String>{};
    List<String>? staticLinkArguments;
    var linkCommands = const <String, Set<String>>{};
    var moduleMapFiles = const <String>[];
    String? rootPackageManifest;
    if (artifacts != null) {
      final metadata = await readSwiftBuildManifest(
        fileSystem,
        targetOutputDir,
        productName: productName,
        staticLinkPlanProduct: staticLinkPlanProduct,
        promotedProducts: promotedProducts,
      );
      moduleMapFiles = metadata.moduleMapFiles;
      staticLinkArguments = metadata.staticLinkArguments;
    } else if (manifest.existsSync()) {
      try {
        final text = await manifest.readAsString();
        if (staticLinkPlanProduct != null) {
          staticLinkArguments = parseSwiftPmStaticLinkArguments(
            text,
            staticLinkPlanProduct,
            p.context,
          );
        }
        copies = parseSwiftPmResourceCopies(text, p.context);
        versions = parseSwiftPmTargetDeploymentVersions(text);
        linkCommands = parseSwiftPmLinkedTargets(text, p.context);
        moduleMapFiles = parseSwiftPmModuleMapFiles(text);
        rootPackageManifest = parseSwiftPmRootPackageManifest(text, p.context);
      } on FileSystemException {
        // Unreadable: fall back to copying the built bundles as they are.
      }
    }
    if (staticLinkPlanProduct != null && staticLinkArguments == null) {
      if (artifacts != null) {
        throw MissingSwiftBuildLinkPlan(
          staticLinkPlanProduct,
          artifacts.output,
        );
      }
      throw SwiftPmError(
        'Missing SwiftPM link plan for $staticLinkPlanProduct in ${manifest.path}',
      );
    }
    final state = fileSystem.file(p.join(scratchPath, 'workspace-state.json'));
    var locations = const <String, String>{};
    var packages = const <SwiftPmPackageReference>[];
    if (state.existsSync()) {
      try {
        final text = await state.readAsString();
        locations = parseSwiftPmPackageLocations(text, scratchPath, p.context);
        packages = parseSwiftPmPackageReferences(text, scratchPath, p.context);
      } on FileSystemException {
        // Unreadable: bundle identifiers fall back to the package name.
      }
    }

    if (artifacts != null && resourceBundlePaths.isNotEmpty) {
      packages = [...packages, ...await artifacts.packages()];
    }

    // A bundle whose every `copy-tool` output is a dangling link (SDWebImage
    // copies a git symlink pointing outside its target) is never recreated
    // once the products directory is wiped: llbuild recorded the dangling
    // output as missing, so a missing output looks up to date. Its resources
    // are copied from source anyway, as Xcode does, so a manifest bundle of
    // a target linked into a binary this build left (and the app embeds) is
    // kept without a directory.
    final linked = {
      for (final MapEntry(key: binary, value: targets) in linkCommands.entries)
        if (fileSystem.file(binary).existsSync() ||
            (staticLinkPlanProduct != null &&
                p.basename(binary) == 'lib$staticLinkPlanProduct.dylib'))
          ...targets,
    };
    final listed = {for (final path in resourceBundlePaths) p.basename(path)};
    for (final name in missingSwiftPmResourceBundles(
      copies,
      listed,
      targets,
      linked,
    )) {
      resourceBundlePaths.add(
        p.absolute(fileSystem.processPath(p.join(targetOutputDir, name))),
      );
    }
    resourceBundlePaths.sort();

    final packageMinimums = <String, String?>{};
    String? manifestMinimum(String manifestPath) =>
        packageMinimums.putIfAbsent(manifestPath, () {
          final manifest = fileSystem.file(manifestPath);
          try {
            return manifest.existsSync()
                ? swiftPmPackageMinimumOsVersion(manifest.readAsStringSync())
                : null;
          } on FileSystemException {
            return null;
          }
        });
    String? packageMinimum(SwiftPmPackageReference package) =>
        manifestMinimum(p.join(package.directory, 'Package.swift'));

    final packageCopyRules = <String, List<String>?>{};
    List<String>? manifestCopyRules(String manifestPath, String target) =>
        packageCopyRules.putIfAbsent('$manifestPath\u0000$target', () {
          final manifest = fileSystem.file(manifestPath);
          try {
            return manifest.existsSync()
                ? swiftPmTargetCopyRules(manifest.readAsStringSync(), target)
                : null;
          } on FileSystemException {
            return null;
          }
        });

    SwiftPmResourceBundle describe(String path) {
      final name = p.basename(path);
      // An empty list preserves the processed bundle without recompiling it.
      final resources = swiftBuild
          ? const <SwiftPmBundleResource>[]
          : copies[name];
      final declared = packageOfBundle(name, packages);
      final target = declared?.target ?? targetOfBundle(name, targets);
      final stem = p.basenameWithoutExtension(name);
      final source = resources?.firstOrNull?.source;
      final identity =
          declared?.package.identity ??
          (source == null
              ? null
              : packageIdentityOf(source, locations, p.context)) ??
          (target == null
                  ? null
                  : stem.substring(0, stem.length - target.length - 1))
              ?.toLowerCase();
      final minimumOs =
          (declared == null ? null : packageMinimum(declared.package)) ??
          (target == null ? null : versions[target]) ??
          (rootPackageManifest == null
              ? null
              : manifestMinimum(rootPackageManifest));
      final rules = declared != null && target != null
          ? manifestCopyRules(
              p.join(declared.package.directory, 'Package.swift'),
              target,
            )
          : rootPackageManifest != null && target != null
          ? manifestCopyRules(rootPackageManifest, target)
          : null;
      return SwiftPmResourceBundle(
        bundlePath: path,
        resources: resources,
        packageIdentity: packageIdentities[identity] ?? identity,
        targetName: target,
        minimumOsVersion: minimumOs,
        copyRules: rules,
      );
    }

    SwiftPmDynamicProduct product(String path) {
      final basename = p.basename(path);
      final name = swiftPmDynamicProductName(basename);
      final identity = name.toLowerCase();
      final promoted =
          promotedProducts.contains(name) &&
          basename == 'lib$name.dylib' &&
          packageIdentities.containsKey(identity);
      for (final package in packages) {
        final manifest = fileSystem.file(
          p.join(package.directory, 'Package.swift'),
        );
        try {
          if (!manifest.existsSync() ||
              !swiftPmDeclaresDynamicLibrary(
                manifest.readAsStringSync(),
                name,
              )) {
            continue;
          }
        } on FileSystemException {
          continue;
        }
        return SwiftPmDynamicProduct(
          libraryPath: path,
          promoted: promoted,
          packageIdentity: promoted
              ? packageIdentities[identity]
              : packageIdentities[package.identity] ?? package.identity,
          minimumOsVersion: packageMinimum(package),
        );
      }
      return SwiftPmDynamicProduct(
        libraryPath: path,
        promoted: promoted,
        packageIdentity: promoted ? packageIdentities[identity] : null,
      );
    }

    final dynamicProducts = List<SwiftPmDynamicProduct>.unmodifiable(
      dylibPaths.map(product),
    );
    if (dylibPaths.isNotEmpty) {
      final dylibNames = dylibPaths.map(p.basename).toSet();
      for (final path in dylibPaths) {
        await hostBuildServices.rewriteDylib(path, dylibNames);
      }
      final productInstallNames = {
        for (final product in dynamicProducts)
          p.basename(product.libraryPath): product.installName,
      };
      for (final path in dylibPaths) {
        await _adoptFrameworkInstallName(path, productInstallNames);
      }
      if (rewriteExecutablePath != null) {
        await _rewriteExecutableDylibLoads(
          rewriteExecutablePath,
          productInstallNames,
        );
      }
    }

    return (
      staticLinkArguments: staticLinkArguments ?? const <String>[],
      dylibPaths: List<String>.unmodifiable(dylibPaths),
      dynamicProducts: dynamicProducts,
      frameworkPaths: List<String>.unmodifiable(frameworkPaths),
      moduleMapFiles: List<String>.unmodifiable(moduleMapFiles),
      resourceBundlePaths: List<String>.unmodifiable(resourceBundlePaths),
      resourceBundles: List<SwiftPmResourceBundle>.unmodifiable([
        for (final path in resourceBundlePaths) describe(path),
      ]),
      modulesPath:
          modulesPath != null && fileSystem.directory(modulesPath).existsSync()
          ? p.absolute(fileSystem.processPath(modulesPath))
          : null,
    );
  }

  Future<void> _rewriteExecutableDylibLoads(
    String path,
    Map<String, String> productInstallNames,
  ) async {
    final file = fileSystem.file(path);
    final bytes = await file.readAsBytes();
    if (bytes.length < MachOConstants.headerSize64) return;
    if (ByteData.sublistView(bytes).getUint32(0, Endian.little) !=
        MachOConstants.magic64) {
      return;
    }
    if (MachODylibRewriter.rewriteBytes(
      bytes,
      dylibName: p.basename(path),
      producedDylibNames: const {},
      producedInstallNames: productInstallNames,
      source: path,
    )) {
      await file.writeAsBytes(bytes, flush: true);
    }
  }

  /// Gives the dylib at [path] the install name of the framework the app
  /// embeds it as (see [SwiftPmDynamicProduct]), and points its
  /// dependencies on the other products at their frameworks too. Runs
  /// before Runner and app extensions link it, so their load commands name
  /// the framework, and before anything is signed. Idempotent, so a reused
  /// build passes through it again unchanged.
  Future<void> _adoptFrameworkInstallName(
    String path,
    Map<String, String> productInstallNames,
  ) async {
    final file = fileSystem.file(path);
    final bytes = await file.readAsBytes();
    if (MachODylibRewriter.rewriteBytes(
      bytes,
      dylibName: p.basename(path),
      producedDylibNames: const {},
      installName: productInstallNames[p.basename(path)],
      producedInstallNames: productInstallNames,
      replaceRelocatableId: true,
      omitUnusedSwiftRpath: true,
      source: path,
    )) {
      await file.writeAsBytes(bytes, flush: true);
    }
  }

  static bool isDynamicLibrary(Uint8List bytes) {
    if (bytes.length < MachOConstants.headerSize64) return false;
    final data = ByteData.sublistView(bytes);
    if (data.getUint32(0, Endian.little) == MachOConstants.magic64) {
      return data.getUint32(12, Endian.little) == MachOConstants.mhDylib;
    }
    if (data.getUint32(0) != _fatMagic) return false;
    final count = data.getUint32(4);
    for (var index = 0; index < count; index++) {
      final entry = 8 + index * 20;
      if (entry + 20 > bytes.length) return false;
      final offset = data.getUint32(entry + 8);
      if (offset + MachOConstants.headerSize64 > bytes.length) continue;
      if (data.getUint32(offset, Endian.little) == MachOConstants.magic64 &&
          data.getUint32(offset + 12, Endian.little) ==
              MachOConstants.mhDylib) {
        return true;
      }
    }
    return false;
  }

  static const _fatMagic = 0xcafebabe;
}
