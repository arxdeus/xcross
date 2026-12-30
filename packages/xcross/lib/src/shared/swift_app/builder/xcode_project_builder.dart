// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/build/release_symbol_stripper.dart';
import 'package:xcross/src/shared/apple/bundle/apple_app_bundle_assembler.dart';
import 'package:xcross/src/shared/apple/bundle/apple_bundle_embedder.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcscheme_reader.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcworkspace_reader.dart';
import 'package:xcross/src/shared/cocoapods/pod_aggregate.dart';
import 'package:xcross/src/shared/cocoapods/pod_install.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_pods.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_toolchain.dart';
import 'package:xcross/src/shared/swift_app/builder/xcframework_resolver.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_build_settings.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_package_plan.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_swift_settings.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Node in a workspace/project cross-container topological target graph.
@internal
final class XcodeTargetNode {
  const XcodeTargetNode({
    required this.projectPath,
    required this.project,
    required this.target,
  });

  final String projectPath;
  final PbxProject project;
  final PbxObject target;

  String get key => '$projectPath#${target.id}';
}

extension on Set<SwiftPods> {
  List<String> get linkFlags {
    final seen = <(String, String?)>{};
    final result = <String>[];
    for (final host in this) {
      final flags = host.products.linkFlags;
      for (var i = 0; i < flags.length; i++) {
        final flag = flags[i];
        if ((flag == '-framework' || flag == '-weak_framework') &&
            i + 1 < flags.length) {
          final name = flags[++i];
          if (seen.add((flag, name))) result.addAll([flag, name]);
        } else if (flag.startsWith('-l') || flag == '-ObjC') {
          if (seen.add((flag, null))) result.add(flag);
        } else {
          // Unknown flags may take operands or require repeated prefixes.
          result.add(flag);
        }
      }
    }
    return result;
  }

  List<String> get resourceSources => {
    for (final host in this)
      for (final resource in host.resources) resource.source,
  }.toList();

  List<SwiftPmResourceBundle> get bundles => {
    for (final host in this)
      for (final bundle in host.bundles) bundle.bundlePath: bundle,
  }.values.toList();
}

/// Product artifacts recorded after building a dependency or root Xcode target.
@internal
final class XcodeBuiltTarget {
  const XcodeBuiltTarget({
    required this.node,
    required this.productType,
    required this.productName,
    required this.moduleName,
    required this.bundleId,
    required this.builtProductsDir,
    this.binaryPath,
    this.bundlePath,
    this.moduleDir,
    this.generatedHeadersDir,
    this.publicHeadersDir,
    this.isDynamicBinary = false,
    this.podHosts = const {},
    this.transitiveStaticLibs = const [],
    this.transitiveSystemLibs = const [],
    this.transitiveFrameworks = const [],
    this.transitiveWeakFrameworks = const [],
    this.transitiveDynamicFrameworks = const [],
    this.transitiveDynamicLibraries = const [],
    this.transitiveBundles = const [],
    this.usesSwiftPm = false,
    this.usesSwift = false,
    this.entitlements = const {},
    this.executableName = '',
    this.marketingVersion = '1.0',
    this.bundleVersion = '1',
    this.developmentRegion = 'en',
    this.rawResources = const [],
    this.copyResources = const [],
  });

  final XcodeTargetNode node;
  final PbxProductType productType;
  final String productName;
  final String moduleName;
  final String bundleId;
  final String builtProductsDir;
  final String? binaryPath;
  final String? bundlePath;
  final String? moduleDir;
  final String? generatedHeadersDir;
  final String? publicHeadersDir;
  final bool isDynamicBinary;
  final Set<SwiftPods> podHosts;
  final List<String> transitiveStaticLibs;
  final List<String> transitiveSystemLibs;
  final List<String> transitiveFrameworks;
  final List<String> transitiveWeakFrameworks;
  final List<String> transitiveDynamicFrameworks;
  final List<String> transitiveDynamicLibraries;
  final List<String> transitiveBundles;
  final bool usesSwiftPm;
  final bool usesSwift;
  final Map<String, Object?> entitlements;
  final String executableName;
  final String marketingVersion;
  final String bundleVersion;
  final String developmentRegion;
  final List<String> rawResources;
  final List<({String source, String destinationSubdir})> copyResources;
}

/// First-class builder for native `.xcodeproj` and `.xcworkspace` + `.xcscheme`
/// iOS projects (honoring optional `xcross_project.yaml` `swift:` overrides).
@internal
final class XcodeProjectBuilder<T extends PlatformHostInterface> {
  const XcodeProjectBuilder({
    required this.runner,
    required this.target,
    required this.toolchain,
    required this.swiftPmBuilder,
    required this.compiler,
    required this.resources,
    required this.infoPlist,
    required this.assembler,
    this.symbolStripper,
  });

  final ProcessRunner<T> runner;
  final SwiftAppTarget<T> target;
  final SwiftToolchain<T> toolchain;
  final SwiftPmPackageBuilder<T> swiftPmBuilder;
  final NativeTargetCompiler<T> compiler;
  final SwiftBundleResources resources;
  final SwiftInfoPlist<T> infoPlist;
  final SwiftBundleAssembler<T> assembler;
  final ReleaseSymbolStripper<T>? symbolStripper;

  /// Builds [project] according to [options] and returns the packaged `.app`
  /// [PackResult].
  Future<PackResult> build(
    SwiftProject project, {
    required SwiftBuildOptions options,
    String? installedPodsDirectory,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;

    final containerDir = paths.dirname(project.containerPath);
    var podDirectory =
        installedPodsDirectory ??
        (await installPods(runner: runner, directory: containerDir)
            ? containerDir
            : null);
    var projectsByPath = _loadContainers(project);
    final schemes = _discoverSchemes(project, projectsByPath);
    final selectedScheme = _selectScheme(
      schemes,
      requestedName:
          options.scheme ?? project.projectConfig?.scheme ?? project.scheme,
    );
    final configName = _resolveConfigurationName(
      selectedScheme,
      configuration: options.configuration,
    );

    var rootNode = _selectRootTarget(
      projectsByPath,
      project: project,
      options: options,
      scheme: selectedScheme,
    );

    // A workspace can reference an app in a subdirectory with its own Podfile.
    final appDir = rootNode.project.projectDirectory;
    if (!paths.equals(appDir, containerDir) &&
        await installPods(runner: runner, directory: appDir)) {
      podDirectory = appDir;
      projectsByPath = _loadContainers(project);
      rootNode = _selectRootTarget(
        projectsByPath,
        project: project,
        options: options,
        scheme: selectedScheme,
      );
    }
    final buildOrder = _computeCrossProjectTopologicalOrder(
      rootNode,
      projectsByPath: projectsByPath,
      scheme: selectedScheme,
      configuration: options.configuration,
    );

    final outputDir = target.outputDirectory(project.root);
    final intermediatesDir = target.intermediatesDirectory(project.root);
    final builtProductsDir = paths.join(
      intermediatesDir,
      'products',
      configName,
    );
    final carCacheDir = paths.join(intermediatesDir, 'car-cache');
    fs.directory(outputDir).createSync(recursive: true);
    fs.directory(builtProductsDir).createSync(recursive: true);
    fs.directory(carCacheDir).createSync(recursive: true);

    final podHosts = <String>{};
    if (podDirectory != null) {
      final file = paths.join(
        podDirectory,
        'Pods',
        'Pods.xcodeproj',
        'project.pbxproj',
      );
      final podProject = PbxProjectReader(fs, paths).parseFile(file);
      if (podProject == null) {
        throw XcrossError('Cannot read CocoaPods project: $file');
      }
      for (final node in buildOrder) {
        final name = node.target.string('name');
        if (name != null &&
            podAggregate(podProject, name)?.string('name') == 'Pods-$name') {
          podHosts.add(node.key);
        }
      }
      // Preserve the single-aggregate app fallback only when no target owns it.
      if (podHosts.isEmpty) podHosts.add(rootNode.key);
    }

    final settingsEvaluator = XcodeBuildSettingsEvaluator(
      fileSystem: fs,
      paths: paths,
    );
    final targetSettings = <String, ResolvedTargetSettings>{};
    for (final node in buildOrder) {
      final isRoot = node.key == rootNode.key;
      final extraOverrides = <String, String>{
        if (isRoot && options.bundleId != null)
          'PRODUCT_BUNDLE_IDENTIFIER': options.bundleId!,
        if (isRoot &&
            options.bundleId == null &&
            project.projectConfig?.bundleId != null)
          'PRODUCT_BUNDLE_IDENTIFIER': project.projectConfig!.bundleId!,
        if (isRoot && options.appName != null) 'PRODUCT_NAME': options.appName!,
      };
      targetSettings[node.key] = await settingsEvaluator.evaluate(
        project: node.project,
        target: node.target,
        targetPolicy: target,
        configurationName: configName,
        builtProductsDir: builtProductsDir,
        derivedDir: paths.join(intermediatesDir, 'derived', node.target.id),
        sdkPath: toolchain.sdkPath,
        nativePods: podHosts.contains(node.key),
        extraOverrides: extraOverrides,
      );
    }

    final rootSettings = targetSettings[rootNode.key]!;
    final rootMinimumOs =
        rootSettings.string('IPHONEOS_DEPLOYMENT_TARGET') ??
        project.iosDeploymentTarget ??
        '16.0';
    final rootProductName =
        options.appName ??
        project.appName ??
        rootSettings.string('PRODUCT_NAME') ??
        rootNode.target.string('productName') ??
        rootNode.target.string('name') ??
        'App';
    final rootExecutableName =
        rootSettings.string('EXECUTABLE_NAME') ?? rootProductName;
    final rootBundleId =
        options.bundleId ??
        project.projectConfig?.tryResolveBundleId(rootProductName) ??
        rootSettings.string('PRODUCT_BUNDLE_IDENTIFIER') ??
        project.bundleId ??
        _fallbackBundleId(rootProductName);

    final packages = await _buildXcodeSwiftPmDependencies(
      buildOrder,
      targetSettings: targetSettings,
      project: project,
      rootNode: rootNode,
      projectsByPath: projectsByPath,
      projectRoot: project.root,
      intermediatesDir: intermediatesDir,
      minimumOsVersion: rootMinimumOs,
      configuration: options.configuration,
    );

    final needsMacroServer = buildOrder.any(
      (node) => node.project
          .sourcesForTarget(
            node.target.id,
            fileSystem: fs,
            sdkRoot: toolchain.sdkPath,
            builtProductsDir: builtProductsDir,
            paths: paths,
          )
          .any((file) => paths.extension(file).toLowerCase() == '.swift'),
    );
    final macroArgs = needsMacroServer
        ? (await swiftPmBuilder.macroServer(
            projectRoot: project.root,
            swiftc: toolchain.swiftc,
            sdkPath: toolchain.sdkPath,
            environment: runner.effectiveEnvironment,
          )).swiftcArguments
        : const <String>[];

    final builtByKey = <String, XcodeBuiltTarget>{};
    final builtAppExtensions = <AppleEmbeddedBundle>[];
    final bundleEntitlements = <String, Map<String, Object?>>{};
    final builtBundles = <XcodeBuiltTarget>[];
    final embeddedDynamicFrameworks = <String>{};
    final embeddedDynamicLibraries = <String>{};

    for (final node in buildOrder) {
      final isRoot = node.key == rootNode.key;
      final settings = targetSettings[node.key]!;
      final pods = podDirectory == null || !podHosts.contains(node.key)
          ? null
          : await SwiftPods.build(
              platform: target,
              runner: runner,
              compiler: compiler,
              swiftPmBuilder: swiftPmBuilder,
              directory: podDirectory,
              appTarget: node.target.string('name') ?? rootProductName,
              configuration: configName,
              minimumOs:
                  settings.string('IPHONEOS_DEPLOYMENT_TARGET') ??
                  rootMinimumOs,
              intermediatesDir: paths.join(
                intermediatesDir,
                'targets',
                '${node.target.id}_${SwiftBuildHelpers.sanitizeModuleName(node.target.string('name') ?? 'Target')}',
              ),
              macroArgs: needsMacroServer ? macroArgs : null,
              frameworkSearchPaths: SwiftBuildHelpers.expandSearchPaths(
                settings.list('FRAMEWORK_SEARCH_PATHS'),
                fileSystem: fs,
                paths: paths,
                baseDir: node.project.projectDirectory,
              ),
            );
      if (pods != null) {
        embeddedDynamicFrameworks.addAll(pods.products.dynamicFrameworks);
        embeddedDynamicLibraries.addAll(pods.products.dynamicLibraries);
      }
      final built = await _buildSingleTarget(
        node,
        isRoot: isRoot,
        rootProject: project,
        rootAppName: rootProductName,
        rootBundleId: rootBundleId,
        rootMinimumOs: rootMinimumOs,
        configuration: options.configuration,
        settings: settings,
        projectsByPath: projectsByPath,
        builtByKey: builtByKey,
        outputDir: outputDir,
        builtProductsDir: builtProductsDir,
        intermediatesDir: intermediatesDir,
        carCacheDir: carCacheDir,
        swiftPods: pods,
        packages: packages[node.key],
        macroArgs: macroArgs,
        onDynamicFramework: embeddedDynamicFrameworks.add,
        onDynamicLibrary: embeddedDynamicLibraries.add,
      );
      builtByKey[node.key] = built;
      if (!isRoot) {
        if (built.bundlePath case final bundlePath?) {
          if (built.isDynamicBinary && built.podHosts.isNotEmpty) {
            await assembler.embedPodBundles(
              built.podHosts.bundles,
              appPath: bundlePath,
              minimumOsVersion:
                  settings.string('IPHONEOS_DEPLOYMENT_TARGET') ??
                  rootMinimumOs,
              sdkVersion: toolchain.sdkVersion,
              carCacheDirectory: carCacheDir,
            );
          }
          final linked = packages[node.key];
          if (built.isDynamicBinary &&
              built.usesSwiftPm &&
              linked != null &&
              linked.ownBundles.isNotEmpty) {
            await assembler.embedPodBundles(
              linked.ownBundles,
              appPath: bundlePath,
              minimumOsVersion:
                  settings.string('IPHONEOS_DEPLOYMENT_TARGET') ??
                  rootMinimumOs,
              sdkVersion: toolchain.sdkVersion,
              carCacheDirectory: carCacheDir,
            );
          }
          if (built.productType == PbxProductType.appExtension) {
            final directory = AppleExtensionDirectory.forProductType(
              node.target.string('productType'),
            );
            final name = paths.basename(bundlePath);
            builtAppExtensions.add(
              AppleEmbeddedBundle(
                sourcePath: bundlePath,
                bundleName: name,
                extensionDirectory: directory,
              ),
            );
            if (built.entitlements.isNotEmpty) {
              bundleEntitlements[paths.join(directory.folder, name)] =
                  built.entitlements;
            }
          } else if (built.productType == PbxProductType.bundle) {
            builtBundles.add(built);
          } else if (built.productType == PbxProductType.framework &&
              built.isDynamicBinary) {
            embeddedDynamicFrameworks.add(bundlePath);
          }
        }
        if (built.productType == PbxProductType.dynamicLibrary) {
          if (built.binaryPath case final binaryPath?) {
            embeddedDynamicLibraries.add(binaryPath);
          }
        }
      }
    }

    final rootBuilt = builtByKey[rootNode.key]!;
    final appPath = paths.join(outputDir, '$rootProductName.app');

    final appAssembler = AppleAppBundleAssembler(
      fileSystem: fs,
      paths: paths,
      copier: RecursiveDirectoryCopier(fileSystem: fs, paths: paths),
      log: runner.log,
    );
    await appAssembler.assemble(
      AppleBundleSpec(
        destinationAppPath: appPath,
        executableSourcePath: rootBuilt.binaryPath!,
        executableName: rootExecutableName,
        sdkName: target.buildPlatform.sdkName,
        sdkPath: toolchain.sdkPath,
        dynamicFrameworks: embeddedDynamicFrameworks.toList(),
        dynamicLibraries: embeddedDynamicLibraries.toList(),
        extensions: builtAppExtensions,
        resourceBundles: [
          for (final bundle in builtBundles)
            AppleEmbeddedBundle(
              sourcePath: bundle.bundlePath!,
              bundleName: paths.basename(bundle.bundlePath!),
            ),
        ],
        makeExecutable: runner.makeExecutable,
        onWarning: runner.log.logWarn,
        embedsEntitlements: target.embedsEntitlements,
        stripSymbols: options.configuration == SwiftConfiguration.release
            ? (staging) async {
                await symbolStripper?.strip(staging, appPath: appPath);
              }
            : null,
        relativeEntitlements: bundleEntitlements,
        stageCustomContents: (stagingPath) async {
          if (rootBuilt.podHosts.isNotEmpty) {
            await assembler.embedPodBundles(
              rootBuilt.podHosts.bundles,
              appPath: stagingPath,
              minimumOsVersion: rootMinimumOs,
              sdkVersion: toolchain.sdkVersion,
              carCacheDirectory: carCacheDir,
            );
          }
          if (XcodePackageLink.appContents(
                packages.values,
                packages[rootNode.key],
              )
              case final contents?) {
            await assembler.embedSwiftPmBuildResult(
              contents,
              appPath: stagingPath,
              moduleName: rootBuilt.moduleName,
              minimumOsVersion: rootMinimumOs,
              sdkVersion: toolchain.sdkVersion,
              carCacheDirectory: carCacheDir,
            );
          }
        },
        stageResourcesAndInfoPlist: (stagingPath) async {
          final rootEntitlements = await _stageTargetBundleContents(
            project: rootNode.project,
            targetObj: rootNode.target,
            isRoot: true,
            rootProject: project,
            productType: rootBuilt.productType,
            productName: rootBuilt.productName,
            moduleName: rootBuilt.moduleName,
            bundleId: rootBundleId,
            executableName: rootExecutableName,
            minOs: rootMinimumOs,
            marketingVersion: rootBuilt.marketingVersion,
            bundleVersion: rootBuilt.bundleVersion,
            devRegion: rootBuilt.developmentRegion,
            settings: rootSettings,
            rawResources: [
              ...rootBuilt.rawResources,
              ...rootBuilt.podHosts.resourceSources,
            ],
            targetCopyResources: rootBuilt.copyResources,
            bundleDir: stagingPath,
            carCacheDir: carCacheDir,
          );
          if (rootEntitlements.isNotEmpty) {
            return {'': rootEntitlements};
          }
          return const {};
        },
        postAssemble: (stagingPath) => target.postAssembleSign(
          stagingPath,
          bundleId: rootBundleId,
          log: runner.log,
        ),
      ),
    );

    return PackResult(
      outputPath: appPath,
      bundleId: rootBundleId,
      projectRoot: project.root,
    );
  }

  Map<String, PbxProject> _loadContainers(SwiftProject project) {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final reader = PbxProjectReader(fs, paths);
    final result = <String, PbxProject>{};

    if (project.kind == SwiftProjectKind.xcodeWorkspace) {
      final wsReader = XcworkspaceReader(fs, paths);
      final ws = wsReader.read(project.containerPath);
      for (final unsupported in ws.unsupportedItems) {
        runner.log.logWarn(
          'Workspace ${paths.basename(project.containerPath)}: '
          '${unsupported.message}',
        );
      }
      for (final projPath in ws.xcodeprojPaths) {
        if (paths.basename(projPath) == 'Pods.xcodeproj' &&
            paths.basename(paths.dirname(projPath)) == 'Pods') {
          continue;
        }
        final parsed = reader.parseFile(_pbxprojPath(projPath, paths));
        if (parsed != null) {
          result[paths.normalize(projPath)] = parsed;
        }
      }
    } else {
      final parsed = reader.parseFile(
        _pbxprojPath(project.containerPath, paths),
      );
      if (parsed != null) {
        result[paths.normalize(project.containerPath)] = parsed;
      }
    }

    if (result.isEmpty) {
      throw XcrossError(
        'No readable .xcodeproj found at ${project.containerPath}',
      );
    }
    return result;
  }

  String _pbxprojPath(String containerPath, p.Context paths) =>
      paths.basename(containerPath) == 'project.pbxproj'
      ? containerPath
      : paths.join(containerPath, 'project.pbxproj');

  List<Xcscheme> _discoverSchemes(
    SwiftProject project,
    Map<String, PbxProject> projectsByPath,
  ) {
    final schemeReader = XcschemeReader(
      runner.host.fileSystem,
      runner.host.paths.context,
    );
    return schemeReader.discoverSchemes([
      project.containerPath,
      ...projectsByPath.keys,
    ]);
  }

  Xcscheme? _selectScheme(
    List<Xcscheme> schemes, {
    required String? requestedName,
  }) {
    if (schemes.isEmpty) {
      if (requestedName != null && requestedName.isNotEmpty) {
        throw XcrossError(
          'Scheme "$requestedName" was requested, but no .xcscheme files were found.',
        );
      }
      return null;
    }
    if (requestedName != null && requestedName.trim().isNotEmpty) {
      final needle = requestedName.trim();
      for (final scheme in schemes) {
        if (scheme.name == needle) return scheme;
      }
      for (final scheme in schemes) {
        if (scheme.name.toLowerCase() == needle.toLowerCase()) return scheme;
      }
      final available = [for (final s in schemes) s.name]..sort();
      throw XcrossError(
        'Scheme "$needle" not found. Available schemes: ${available.join(', ')}',
      );
    }
    if (schemes.length == 1) return schemes.single;
    return schemes.first;
  }

  String _resolveConfigurationName(
    Xcscheme? scheme, {
    required SwiftConfiguration configuration,
  }) {
    if (scheme != null) {
      final fromScheme = configuration == SwiftConfiguration.release
          ? scheme.archiveAction?.buildConfiguration
          : scheme.launchAction?.buildConfiguration;
      if (fromScheme != null && fromScheme.trim().isNotEmpty) {
        return fromScheme.trim();
      }
    }
    return configuration.xcodeName;
  }

  XcodeTargetNode _selectRootTarget(
    Map<String, PbxProject> projectsByPath, {
    required SwiftProject project,
    required SwiftBuildOptions options,
    required Xcscheme? scheme,
  }) {
    final paths = runner.host.paths.context;
    final explicitProduct =
        options.product ?? project.projectConfig?.product ?? project.product;

    if (explicitProduct != null && explicitProduct.trim().isNotEmpty) {
      final needle = explicitProduct.trim();
      for (final entry in projectsByPath.entries) {
        for (final candidate in entry.value.allNativeTargets) {
          if (candidate.string('productName') == needle ||
              candidate.string('name') == needle) {
            return XcodeTargetNode(
              projectPath: entry.key,
              project: entry.value,
              target: candidate,
            );
          }
        }
      }
      throw XcrossError('Target/product "$needle" not found in project.');
    }

    if (scheme != null) {
      final refs = <XcschemeBuildableReference>[
        ?scheme.launchAction?.runnable,
        for (final entry in scheme.buildAction.entries)
          if (entry.buildForRunning && entry.buildableReference != null)
            entry.buildableReference!,
      ];
      for (final ref in refs) {
        final node = _resolveBuildableReference(
          ref,
          schemeContainer: scheme.containerPath,
          projectsByPath: projectsByPath,
          paths: paths,
        );
        if (node != null &&
            node.project.productTypeOf(node.target) ==
                PbxProductType.application) {
          return node;
        }
      }
    }

    for (final entry in projectsByPath.entries) {
      final appTarget = entry.value.applicationTarget;
      if (appTarget != null) {
        return XcodeTargetNode(
          projectPath: entry.key,
          project: entry.value,
          target: appTarget,
        );
      }
    }

    throw XcrossError(
      'No iOS application target found in ${project.containerPath}',
    );
  }

  XcodeTargetNode? _resolveBuildableReference(
    XcschemeBuildableReference ref, {
    required String schemeContainer,
    required Map<String, PbxProject> projectsByPath,
    required p.Context paths,
  }) {
    final resolvedContainer = ref.resolveContainerProjectPath(
      paths.dirname(schemeContainer),
      paths,
    );
    if (resolvedContainer != null) {
      final proj = _lookupProjectByPath(
        projectsByPath,
        resolvedContainer,
        paths,
      );
      if (proj != null) {
        final target =
            (ref.blueprintIdentifier != null
                ? proj.value.targetById(ref.blueprintIdentifier!)
                : null) ??
            (ref.blueprintName != null
                ? proj.value.targetByName(ref.blueprintName!)
                : null);
        if (target != null) {
          return XcodeTargetNode(
            projectPath: proj.key,
            project: proj.value,
            target: target,
          );
        }
      }
    }
    for (final entry in projectsByPath.entries) {
      final target =
          (ref.blueprintIdentifier != null
              ? entry.value.targetById(ref.blueprintIdentifier!)
              : null) ??
          (ref.blueprintName != null
              ? entry.value.targetByName(ref.blueprintName!)
              : null);
      if (target != null) {
        return XcodeTargetNode(
          projectPath: entry.key,
          project: entry.value,
          target: target,
        );
      }
    }
    return null;
  }

  List<XcodeTargetNode> _computeCrossProjectTopologicalOrder(
    XcodeTargetNode root, {
    required Map<String, PbxProject> projectsByPath,
    required Xcscheme? scheme,
    required SwiftConfiguration configuration,
  }) {
    final paths = runner.host.paths.context;
    final ordered = <XcodeTargetNode>[];
    final visited = <String>{};
    final visiting = <String>{};

    void visit(XcodeTargetNode node) {
      if (visited.contains(node.key)) return;
      if (!visiting.add(node.key)) {
        throw XcrossError(
          'Cyclic target dependency involving "${node.target.string('name')}"',
        );
      }

      final deps = <XcodeTargetNode>[];

      for (final dep in node.project.targetDependencies(
        node.target.id,
        paths: paths,
      )) {
        final resolved = _resolveDependency(
          dep,
          currentProjectPath: node.projectPath,
          currentProject: node.project,
          projectsByPath: projectsByPath,
          paths: paths,
        );
        if (resolved != null) deps.add(resolved);
      }

      for (final fw in node.project.frameworksForTarget(
        node.target.id,
        paths: paths,
      )) {
        final resolved = _resolveFrameworkDependency(
          fw,
          currentProjectPath: node.projectPath,
          currentProject: node.project,
          projectsByPath: projectsByPath,
          paths: paths,
        );
        if (resolved != null) deps.add(resolved);
      }

      for (final phase in node.project.copyFilesPhasesForTarget(
        node.target.id,
        paths: paths,
      )) {
        for (final entry in phase.files) {
          if (entry.linkedTargetId case final tid?) {
            final target = node.project.targetById(tid);
            if (target != null) {
              deps.add(
                XcodeTargetNode(
                  projectPath: node.projectPath,
                  project: node.project,
                  target: target,
                ),
              );
            }
          }
        }
      }

      for (final dep in deps) {
        final type = dep.project.productTypeOf(dep.target);
        if (type == PbxProductType.unitTest || type == PbxProductType.uiTest) {
          continue;
        }
        visit(dep);
      }

      visiting.remove(node.key);
      if (visited.add(node.key)) {
        ordered.add(node);
      }
    }

    if (scheme != null) {
      for (final entry in scheme.buildAction.entries) {
        final active = configuration == SwiftConfiguration.release
            ? entry.buildForArchiving
            : entry.buildForRunning;
        if (!active || entry.buildableReference == null) continue;
        final node = _resolveBuildableReference(
          entry.buildableReference!,
          schemeContainer: scheme.containerPath,
          projectsByPath: projectsByPath,
          paths: paths,
        );
        if (node != null && node.key != root.key) {
          final type = node.project.productTypeOf(node.target);
          if (type != PbxProductType.unitTest &&
              type != PbxProductType.uiTest &&
              type != PbxProductType.application) {
            visit(node);
          }
        }
      }
    }

    visit(root);
    return ordered;
  }

  XcodeTargetNode? _resolveDependency(
    PbxTargetDependency dep, {
    required String currentProjectPath,
    required PbxProject currentProject,
    required Map<String, PbxProject> projectsByPath,
    required p.Context paths,
  }) {
    if (dep.targetId case final tid?) {
      final target = currentProject.targetById(tid);
      if (target != null) {
        return XcodeTargetNode(
          projectPath: currentProjectPath,
          project: currentProject,
          target: target,
        );
      }
    }
    if (dep.proxy case final proxy?) {
      return _resolveContainerProxy(
        proxy,
        currentProjectPath: currentProjectPath,
        currentProject: currentProject,
        projectsByPath: projectsByPath,
        paths: paths,
      );
    }
    if (dep.name case final name?) {
      final local = currentProject.targetByName(name);
      if (local != null) {
        return XcodeTargetNode(
          projectPath: currentProjectPath,
          project: currentProject,
          target: local,
        );
      }
    }
    return null;
  }

  XcodeTargetNode? _resolveFrameworkDependency(
    PbxFrameworkReference fw, {
    required String currentProjectPath,
    required PbxProject currentProject,
    required Map<String, PbxProject> projectsByPath,
    required p.Context paths,
  }) {
    if (fw.kind == PbxFrameworkKind.projectTarget &&
        fw.linkedTargetId != null) {
      final target = currentProject.targetById(fw.linkedTargetId!);
      if (target != null) {
        return XcodeTargetNode(
          projectPath: currentProjectPath,
          project: currentProject,
          target: target,
        );
      }
    }
    if (fw.kind == PbxFrameworkKind.crossProjectTarget &&
        fw.crossProjectProxy != null) {
      return _resolveContainerProxy(
        fw.crossProjectProxy!,
        currentProjectPath: currentProjectPath,
        currentProject: currentProject,
        projectsByPath: projectsByPath,
        paths: paths,
      );
    }
    return null;
  }

  XcodeTargetNode? _resolveContainerProxy(
    PbxContainerItemProxy proxy, {
    required String currentProjectPath,
    required PbxProject currentProject,
    required Map<String, PbxProject> projectsByPath,
    required p.Context paths,
  }) {
    if (proxy.isLocal && proxy.remoteGlobalId != null) {
      final local = currentProject.targetById(proxy.remoteGlobalId!);
      if (local != null) {
        return XcodeTargetNode(
          projectPath: currentProjectPath,
          project: currentProject,
          target: local,
        );
      }
    }

    if (proxy.containerProjectPath case final rawContainer?) {
      final entry = _lookupProjectByPath(projectsByPath, rawContainer, paths);
      if (entry != null) {
        final target =
            (proxy.remoteGlobalId != null
                ? entry.value.targetById(proxy.remoteGlobalId!)
                : null) ??
            (proxy.remoteInfo != null
                ? entry.value.targetByName(proxy.remoteInfo!)
                : null);
        if (target != null) {
          return XcodeTargetNode(
            projectPath: entry.key,
            project: entry.value,
            target: target,
          );
        }
      }
    }

    for (final entry in projectsByPath.entries) {
      final target =
          (proxy.remoteGlobalId != null
              ? entry.value.targetById(proxy.remoteGlobalId!)
              : null) ??
          (proxy.remoteInfo != null
              ? entry.value.targetByName(proxy.remoteInfo!)
              : null);
      if (target != null) {
        return XcodeTargetNode(
          projectPath: entry.key,
          project: entry.value,
          target: target,
        );
      }
    }
    return null;
  }

  MapEntry<String, PbxProject>? _lookupProjectByPath(
    Map<String, PbxProject> projectsByPath,
    String candidatePath,
    p.Context paths,
  ) {
    final normalized = paths.normalize(candidatePath);
    if (projectsByPath.containsKey(normalized)) {
      return MapEntry(normalized, projectsByPath[normalized]!);
    }
    final targetBasename = paths.basename(normalized);
    for (final entry in projectsByPath.entries) {
      if (paths.basename(entry.key) == targetBasename) {
        return entry;
      }
    }
    return null;
  }

  static bool _isStaticFramework(
    PbxProductType type,
    ResolvedTargetSettings settings,
  ) =>
      type == PbxProductType.framework &&
      settings.string('MACH_O_TYPE') == 'staticlib';

  /// Builds the Swift packages [buildOrder] uses and returns what each target
  /// links, by target key.
  Future<Map<String, XcodePackageLink>> _buildXcodeSwiftPmDependencies(
    List<XcodeTargetNode> buildOrder, {
    required Map<String, ResolvedTargetSettings> targetSettings,
    required SwiftProject project,
    required XcodeTargetNode rootNode,
    required Map<String, PbxProject> projectsByPath,
    required String projectRoot,
    required String intermediatesDir,
    required String minimumOsVersion,
    required SwiftConfiguration configuration,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;

    final packageDecls = <String, String>{};
    final productDependencies =
        <String, ({String productName, String identity})>{};

    final workspacePackages = _collectWorkspaceSwiftPackages(
      project: project,
      projectsByPath: projectsByPath,
      fs: fs,
      paths: paths,
    );

    final productsByTarget = <String, Set<String>>{};
    for (final node in buildOrder) {
      final deps = _collectTargetSwiftPmDeps(node, paths: paths);
      final products = productsByTarget[node.key] = <String>{};
      for (final dep in deps) {
        if (dep.localPackage case final local?) {
          final identity = _packageIdentityFromPath(local.resolvedPath, paths);
          packageDecls.putIfAbsent(
            identity,
            () => '.package(path: "${_escapeSwift(local.resolvedPath)}")',
          );
          products.add('${dep.productName}@$identity');
          productDependencies.putIfAbsent(
            '${dep.productName}@$identity',
            () => (productName: dep.productName, identity: identity),
          );
        } else if (dep.remotePackage case final remote?) {
          final identity = _packageIdentityFromUrl(remote.repositoryUrl);
          packageDecls.putIfAbsent(
            identity,
            () => _remotePackageDeclaration(remote),
          );
          products.add('${dep.productName}@$identity');
          productDependencies.putIfAbsent(
            '${dep.productName}@$identity',
            () => (productName: dep.productName, identity: identity),
          );
        } else {
          final fallback = _resolveWorkspacePackageForProduct(
            dep,
            projectsByPath: projectsByPath,
            workspacePackages: workspacePackages,
            paths: paths,
          );
          if (fallback != null) {
            packageDecls.putIfAbsent(
              fallback.identity,
              () => fallback.declaration,
            );
            products.add('${dep.productName}@${fallback.identity}');
            productDependencies.putIfAbsent(
              '${dep.productName}@${fallback.identity}',
              () => (productName: dep.productName, identity: fallback.identity),
            );
          } else {
            runner.log.logWarn(
              'Could not resolve SwiftPM package reference for product '
              '"${dep.productName}" in target '
              '"${node.target.string('name') ?? node.target.id}".',
            );
          }
        }
      }
    }

    if (productDependencies.isEmpty) return const {};

    // A static library cannot link packages. The image that links it does.
    bool isArchive(XcodeTargetNode node) {
      final type = node.project.productTypeOf(node.target);
      return type == PbxProductType.staticLibrary ||
          _isStaticFramework(type, targetSettings[node.key]!);
    }

    for (final node in buildOrder) {
      final linked = [
        for (final dep in node.project.targetDependencies(
          node.target.id,
          paths: paths,
        ))
          _resolveDependency(
            dep,
            currentProjectPath: node.projectPath,
            currentProject: node.project,
            projectsByPath: projectsByPath,
            paths: paths,
          ),
        for (final framework in node.project.frameworksForTarget(
          node.target.id,
          paths: paths,
        ))
          _resolveFrameworkDependency(
            framework,
            currentProjectPath: node.projectPath,
            currentProject: node.project,
            projectsByPath: projectsByPath,
            paths: paths,
          ),
      ];
      for (final dependency in linked.nonNulls) {
        final products = productsByTarget[dependency.key];
        if (products != null && isArchive(dependency)) {
          productsByTarget[node.key]!.addAll(products);
        }
      }
    }
    final plan = XcodePackagePlan.of([
      for (final node in buildOrder)
        if (productsByTarget[node.key]!.isNotEmpty)
          (
            key: node.key,
            products: productsByTarget[node.key]!,
            isArchive: isArchive(node),
            sharesProcess: const {
              PbxProductType.framework,
              PbxProductType.dynamicLibrary,
            }.contains(node.project.productTypeOf(node.target)),
          ),
    ]);

    final wrapperDir = paths.join(intermediatesDir, 'xcode-swiftpm-deps');
    final products = StringBuffer();
    final targets = StringBuffer();
    for (final (index, group) in plan.groups.indexed) {
      final name = XcodePackagePlan.productName(index);
      final type = plan.isStatic ? '.static' : '.dynamic';
      products.writeln(
        '        .library(name: "$name", type: $type, targets: ["$name"]),',
      );
      if (plan.isStatic) {
        // Its link command lists what an image linking the archive needs.
        products.writeln(
          '        .library(name: "${name}LinkPlan", type: .dynamic, '
          'targets: ["$name"]),',
        );
      }
      targets
        ..writeln('        .target(')
        ..writeln('            name: "$name",')
        ..writeln('            dependencies: [');
      for (final key in productDependencies.keys.where(group.contains)) {
        final dep = productDependencies[key]!;
        targets.writeln(
          '                .product(name: "${_escapeSwift(dep.productName)}", '
          'package: "${_escapeSwift(dep.identity)}"),',
        );
      }
      targets
        ..writeln('            ],')
        ..writeln('            path: "Sources/$name"')
        ..writeln('        ),');

      // SwiftPM requires a public headers directory even for a C stub.
      final sources = paths.join(wrapperDir, 'Sources', name);
      await fs
          .directory(paths.join(sources, 'include'))
          .create(recursive: true);
      await fs
          .file(paths.join(sources, 'stub.c'))
          .writeAsString(
            '// Generated bridge for Xcode SwiftPM dependencies.\n',
            flush: true,
          );
    }

    final manifest =
        '''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppPackageDependencies",
    platforms: [.iOS("${_escapeSwift(minimumOsVersion)}")],
    products: [
$products    ],
    dependencies: [
${packageDecls.values.map((d) => '        $d,').join('\n')}
    ],
    targets: [
$targets    ]
)
''';

    await fs
        .file(paths.join(wrapperDir, 'Package.swift'))
        .writeAsString(manifest, flush: true);
    await _syncXcodePackageResolved(
      project: project,
      rootNode: rootNode,
      projectsByPath: projectsByPath,
      wrapperDir: wrapperDir,
      fs: fs,
      paths: paths,
    );
    final workspace = swiftPmBuilder.workspaceFor(
      projectRoot,
      environment: runner.effectiveEnvironment,
    );
    final deploymentTarget = IosDeploymentTarget(
      minimumOsVersion,
      platform: target.buildPlatform,
    );
    final buildConfiguration = configuration == SwiftConfiguration.release
        ? SwiftPmBuildConfiguration.release
        : SwiftPmBuildConfiguration.debug;
    await _removeStalePackageBuild(
      await swiftPmBuilder.targetOutputDirectory(
        workspace,
        deploymentTarget,
        configuration: buildConfiguration,
      ),
      manifest: manifest,
    );
    final links = <XcodePackageLink>[];
    for (var index = 0; index < plan.groups.length; index++) {
      final name = XcodePackagePlan.productName(index);
      links.add(
        XcodePackageLink(
          isStatic: plan.isStatic,
          result: await swiftPmBuilder.build(
            workspace: workspace,
            packageDir: wrapperDir,
            productName: name,
            staticLinkPlanProduct: plan.isStatic ? '${name}LinkPlan' : null,
            allowModuleWarmup: false,
            deploymentTarget: deploymentTarget,
            configuration: buildConfiguration,
          ),
        ),
      );
    }
    return {
      for (final MapEntry(:key, value: index) in plan.groupOf.entries)
        key: links[index],
    };
  }

  /// Keeps link flags and embedded products from describing other packages.
  ///
  /// Swift Build reuses the cached plan of an earlier identical graph without
  /// touching it, so the newest plan on disk may belong to a different one.
  /// The products directory also keeps the libraries of removed packages.
  Future<void> _removeStalePackageBuild(
    String productsDirectory, {
    required String manifest,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final plans = fs.directory(
      paths.join(
        paths.dirname(paths.dirname(productsDirectory)),
        'Intermediates.noindex',
        'XCBuildData',
      ),
    );
    if (plans.existsSync()) {
      for (final entry in plans.listSync(followLinks: false)) {
        if (entry is Directory && entry.path.endsWith('.xcbuilddata')) {
          await entry.delete(recursive: true);
        }
      }
    }

    final record = fs.file(paths.join(productsDirectory, '.package-graph'));
    if (record.existsSync() && await record.readAsString() == manifest) return;
    final products = fs.directory(productsDirectory);
    if (products.existsSync()) await products.delete(recursive: true);
    await products.create(recursive: true);
    await record.writeAsString(manifest, flush: true);
  }

  List<PbxSwiftPackageProductDependency> _collectTargetSwiftPmDeps(
    XcodeTargetNode node, {
    required p.Context paths,
  }) {
    final deps = node.project.swiftPackageProductDependencies(
      node.target.id,
      paths: paths,
    );
    final seenIds = <String>{for (final d in deps) d.id};
    final result = <PbxSwiftPackageProductDependency>[...deps];
    for (final fw in node.project.frameworksForTarget(
      node.target.id,
      paths: paths,
    )) {
      if (fw.kind != PbxFrameworkKind.swiftPackageProduct) continue;
      final prodRefId = fw.productRefId;
      if (prodRefId == null || !seenIds.add(prodRefId)) continue;
      final obj = node.project.object(prodRefId);
      if (obj?.isa != 'XCSwiftPackageProductDependency') continue;
      final productName = obj!.string('productName') ?? fw.name;
      result.add(
        PbxSwiftPackageProductDependency(
          id: obj.id,
          productName: productName,
          packageReferenceId: obj.string('package'),
        ),
      );
    }
    return result;
  }

  ({
    List<({String path, String identity, SwiftPmManifestInfo? manifest})>
    locals,
    List<({String identity, String declaration})> remotes,
  })
  _collectWorkspaceSwiftPackages({
    required SwiftProject project,
    required Map<String, PbxProject> projectsByPath,
    required HostFileSystemInterface fs,
    required p.Context paths,
  }) {
    final locals =
        <({String path, String identity, SwiftPmManifestInfo? manifest})>[];
    final seenLocalKeys = <String>{};
    final remotes = <({String identity, String declaration})>[];
    final seenRemoteIdentities = <String>{};

    void addLocalPath(String pkgPath) {
      final normalized = paths.normalize(pkgPath);
      if (!seenLocalKeys.add(paths.canonicalize(normalized))) return;
      final manifestFile = fs.file(paths.join(normalized, 'Package.swift'));
      if (!manifestFile.existsSync()) return;
      final manifest = SwiftPmManifestInfo.tryParseManifestFallback(
        manifestFile.readAsStringSync(),
      );
      locals.add((
        path: normalized,
        identity: _packageIdentityFromPath(normalized, paths),
        manifest: manifest,
      ));
    }

    if (project.kind == SwiftProjectKind.xcodeWorkspace) {
      final ws = XcworkspaceReader(fs, paths).tryRead(project.containerPath);
      if (ws != null) {
        for (final ref in ws.fileReferences) {
          if (!ref.isXcodeProject) {
            addLocalPath(ref.resolvedPath);
          }
        }
      }
    }

    for (final pbx in projectsByPath.values) {
      for (final local in pbx.localSwiftPackagesWith(paths: paths)) {
        addLocalPath(local.resolvedPath);
      }
      for (final remote in pbx.remoteSwiftPackages) {
        final identity = _packageIdentityFromUrl(remote.repositoryUrl);
        if (seenRemoteIdentities.add(identity)) {
          remotes.add((
            identity: identity,
            declaration: _remotePackageDeclaration(remote),
          ));
        }
      }
    }
    return (locals: locals, remotes: remotes);
  }

  ({String identity, String declaration})? _resolveWorkspacePackageForProduct(
    PbxSwiftPackageProductDependency dep, {
    required Map<String, PbxProject> projectsByPath,
    required ({
      List<({String path, String identity, SwiftPmManifestInfo? manifest})>
      locals,
      List<({String identity, String declaration})> remotes,
    })
    workspacePackages,
    required p.Context paths,
  }) {
    if (dep.packageReferenceId case final pkgId?) {
      for (final pbx in projectsByPath.values) {
        final obj = pbx.object(pkgId);
        if (obj == null) continue;
        if (obj.isa == 'XCLocalSwiftPackageReference') {
          final rel = obj.string('relativePath') ?? obj.string('path');
          if (rel != null && rel.isNotEmpty) {
            final resolved = pbx.localPackagePath(rel, paths);
            return (
              identity: _packageIdentityFromPath(resolved, paths),
              declaration: '.package(path: "${_escapeSwift(resolved)}")',
            );
          }
        } else if (obj.isa == 'XCRemoteSwiftPackageReference') {
          for (final remote in pbx.remoteSwiftPackages) {
            if (remote.id == pkgId) {
              return (
                identity: _packageIdentityFromUrl(remote.repositoryUrl),
                declaration: _remotePackageDeclaration(remote),
              );
            }
          }
        }
      }
    }

    for (final local in workspacePackages.locals) {
      final manifest = local.manifest;
      if (manifest != null &&
          manifest.products.any((p) => p.name == dep.productName)) {
        return (
          identity: local.identity,
          declaration: '.package(path: "${_escapeSwift(local.path)}")',
        );
      }
    }

    final lowerProduct = dep.productName.toLowerCase();
    for (final local in workspacePackages.locals) {
      if (local.identity == lowerProduct ||
          local.manifest?.name.toLowerCase() == lowerProduct) {
        return (
          identity: local.identity,
          declaration: '.package(path: "${_escapeSwift(local.path)}")',
        );
      }
    }
    for (final remote in workspacePackages.remotes) {
      if (remote.identity == lowerProduct) {
        return remote;
      }
    }
    if (workspacePackages.locals.length == 1 &&
        workspacePackages.remotes.isEmpty) {
      final sole = workspacePackages.locals.single;
      return (
        identity: sole.identity,
        declaration: '.package(path: "${_escapeSwift(sole.path)}")',
      );
    }
    if (workspacePackages.remotes.length == 1 &&
        workspacePackages.locals.isEmpty) {
      return workspacePackages.remotes.single;
    }
    return null;
  }

  Future<void> _syncXcodePackageResolved({
    required SwiftProject project,
    required XcodeTargetNode rootNode,
    required Map<String, PbxProject> projectsByPath,
    required String wrapperDir,
    required HostFileSystemInterface fs,
    required p.Context paths,
  }) async {
    final candidates = <String>[
      if (project.kind == SwiftProjectKind.xcodeWorkspace) ...[
        paths.join(
          project.containerPath,
          'xcshareddata',
          'swiftpm',
          'Package.resolved',
        ),
      ],
      paths.join(
        rootNode.projectPath,
        'project.xcworkspace',
        'xcshareddata',
        'swiftpm',
        'Package.resolved',
      ),
      paths.join(
        rootNode.projectPath,
        'xcshareddata',
        'swiftpm',
        'Package.resolved',
      ),
      for (final projPath in projectsByPath.keys) ...[
        paths.join(
          projPath,
          'project.xcworkspace',
          'xcshareddata',
          'swiftpm',
          'Package.resolved',
        ),
        paths.join(projPath, 'xcshareddata', 'swiftpm', 'Package.resolved'),
      ],
    ];

    final dest = paths.join(wrapperDir, 'Package.resolved');
    for (final candidate in candidates) {
      if (fs.file(candidate).existsSync()) {
        await SwiftBuildHelpers.copyFileMaterialized(
          candidate,
          dest,
          fileSystem: fs,
          paths: paths,
          log: runner.log,
        );
        return;
      }
    }
    if (fs.file(dest).existsSync()) {
      fs.file(dest).deleteSync();
    }
  }

  Future<XcodeBuiltTarget> _buildSingleTarget(
    XcodeTargetNode node, {
    required bool isRoot,
    required SwiftProject rootProject,
    required String rootAppName,
    required String rootBundleId,
    required String rootMinimumOs,
    required SwiftConfiguration configuration,
    required ResolvedTargetSettings settings,
    required Map<String, PbxProject> projectsByPath,
    required Map<String, XcodeBuiltTarget> builtByKey,
    required String outputDir,
    required String builtProductsDir,
    required String intermediatesDir,
    required String carCacheDir,
    required SwiftPods? swiftPods,
    required XcodePackageLink? packages,
    required List<String> macroArgs,
    required void Function(String) onDynamicFramework,
    required void Function(String) onDynamicLibrary,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final project = node.project;
    final pods = swiftPods?.products;
    final targetObj = node.target;
    final productType = project.productTypeOf(targetObj);
    final targetName = targetObj.string('name') ?? 'Target';

    for (final script in project.shellScriptPhasesForTarget(targetObj.id)) {
      final phaseName = script.name ?? 'Run Script';
      if (const {
        '[CP] Check Pods Manifest.lock',
        '[CP] Embed Pods Frameworks',
        '[CP] Copy Pods Resources',
        '[CP] Prepare Artifacts',
      }.contains(phaseName)) {
        continue;
      }
      runner.log.logWarn(
        'Target "$targetName" has custom PBXShellScriptBuildPhase '
        '"$phaseName" which is not executed automatically off Xcode.',
      );
    }

    final productName = isRoot
        ? rootAppName
        : (settings.string('PRODUCT_NAME') ??
              targetObj.string('productName') ??
              targetName);
    final moduleName =
        settings.string('PRODUCT_MODULE_NAME') ??
        SwiftBuildHelpers.sanitizeModuleName(productName);
    final bundleId = isRoot
        ? rootBundleId
        : _resolveSubTargetBundleId(
            settings: settings,
            productType: productType,
            productName: productName,
            rootBundleId: rootBundleId,
          );
    final executableName = settings.string('EXECUTABLE_NAME') ?? productName;
    final minOs =
        settings.string('IPHONEOS_DEPLOYMENT_TARGET') ?? rootMinimumOs;
    final marketingVersion = settings.string('MARKETING_VERSION') ?? '1.0';
    final bundleVersion = settings.string('CURRENT_PROJECT_VERSION') ?? '1';
    final devRegion = settings.string('DEVELOPMENT_LANGUAGE') ?? 'en';

    final targetIntermediates = paths.join(
      intermediatesDir,
      'targets',
      '${targetObj.id}_${SwiftBuildHelpers.sanitizeModuleName(targetName)}',
    );
    final moduleOutputDir = paths.join(targetIntermediates, 'modules');
    fs.directory(moduleOutputDir).createSync(recursive: true);

    final rawSources = project.sourcesForTarget(
      targetObj.id,
      fileSystem: fs,
      sdkRoot: toolchain.sdkPath,
      builtProductsDir: builtProductsDir,
      paths: paths,
    );
    final swiftFiles = <String>[];
    final objcFiles = <String>[];
    final objcxxFiles = <String>[];
    final cFiles = <String>[];
    final cxxFiles = <String>[];
    for (final src in rawSources) {
      switch (paths.extension(src).toLowerCase()) {
        case '.swift':
          swiftFiles.add(src);
        case '.m':
          objcFiles.add(src);
        case '.mm':
          objcxxFiles.add(src);
        case '.c':
          cFiles.add(src);
        case '.cpp' || '.cc' || '.cxx':
          cxxFiles.add(src);
      }
    }

    final rawResources = project.resourcesForTarget(
      targetObj.id,
      fileSystem: fs,
      sdkRoot: toolchain.sdkPath,
      builtProductsDir: builtProductsDir,
      paths: paths,
    );

    final headerSearchPaths = SwiftBuildHelpers.expandSearchPaths(
      settings.list('HEADER_SEARCH_PATHS'),
      fileSystem: fs,
      paths: paths,
      baseDir: project.projectDirectory,
    );
    final userHeaderSearchPaths = SwiftBuildHelpers.expandSearchPaths(
      settings.list('USER_HEADER_SEARCH_PATHS'),
      fileSystem: fs,
      paths: paths,
      baseDir: project.projectDirectory,
    );
    final frameworkSearchPaths = [
      ...SwiftBuildHelpers.expandSearchPaths(
        settings.list('FRAMEWORK_SEARCH_PATHS'),
        fileSystem: fs,
        paths: paths,
        baseDir: project.projectDirectory,
      ),
      builtProductsDir,
    ];
    final swiftIncludePaths = [
      ...SwiftBuildHelpers.expandSearchPaths(
        settings.list('SWIFT_INCLUDE_PATHS'),
        fileSystem: fs,
        paths: paths,
        baseDir: project.projectDirectory,
      ),
      moduleOutputDir,
    ];
    final librarySearchPaths = [
      ...SwiftBuildHelpers.expandSearchPaths(
        settings.list('LIBRARY_SEARCH_PATHS'),
        fileSystem: fs,
        paths: paths,
        baseDir: project.projectDirectory,
      ),
      builtProductsDir,
    ];

    final linkedFrameworks = <String>[];
    final weakFrameworks = <String>[];
    final linkedLibraries = <String>[];
    final linkOrder = <String>[];
    final targetCopyResources = <({String source, String destinationSubdir})>[];
    final xcframeworkResolver = XcframeworkResolver(
      fileSystem: fs,
      paths: paths,
    );
    var linksSwift = false;
    var usesSwiftPm = false;

    // llvm-ar cannot consume linker flags or package resources. Carry each
    // aggregate once across static edges, stopping at the first linked image.
    final podHosts = <SwiftPods>{?swiftPods};
    void absorbDependency(XcodeBuiltTarget built) {
      if (built.moduleDir case final modDir?) {
        swiftIncludePaths.add(modDir);
        headerSearchPaths.add(modDir);
        linksSwift = true;
      }
      if (built.generatedHeadersDir case final genDir?) {
        headerSearchPaths.add(genDir);
      }
      if (built.publicHeadersDir case final pubDir?) {
        headerSearchPaths.add(pubDir);
      }
      final isStaticDependency =
          built.productType == PbxProductType.staticLibrary ||
          (built.productType == PbxProductType.framework &&
              !built.isDynamicBinary);
      if (isStaticDependency) podHosts.addAll(built.podHosts);
      if (isStaticDependency && built.usesSwift) {
        linksSwift = true;
      }
      if (isStaticDependency && built.usesSwiftPm) {
        usesSwiftPm = true;
      }

      switch (built.productType) {
        case PbxProductType.staticLibrary:
          if (built.binaryPath case final bin?) {
            linkedLibraries.add(bin);
          }
          linkedLibraries.addAll(built.transitiveStaticLibs);
          linkedLibraries.addAll(built.transitiveSystemLibs);
          linkedFrameworks.addAll(built.transitiveFrameworks);
          weakFrameworks.addAll(built.transitiveWeakFrameworks);
        case PbxProductType.dynamicLibrary:
          if (built.binaryPath case final bin?) {
            linkedLibraries.add(bin);
            onDynamicLibrary(bin);
          }
        case PbxProductType.framework:
          frameworkSearchPaths.add(built.builtProductsDir);
          linkedFrameworks.add(built.productName);
          if (built.isDynamicBinary && built.bundlePath != null) {
            onDynamicFramework(built.bundlePath!);
          } else if (!built.isDynamicBinary) {
            linkedLibraries.addAll(built.transitiveStaticLibs);
            linkedLibraries.addAll(built.transitiveSystemLibs);
            linkedFrameworks.addAll(built.transitiveFrameworks);
            weakFrameworks.addAll(built.transitiveWeakFrameworks);
          }
        case PbxProductType.bundle:
        case PbxProductType.appExtension:
        case PbxProductType.application:
        case PbxProductType.unitTest:
        case PbxProductType.uiTest:
        case PbxProductType.other:
          break;
      }
    }

    for (final dep in project.targetDependencies(targetObj.id, paths: paths)) {
      final resolved = _resolveDependency(
        dep,
        currentProjectPath: node.projectPath,
        currentProject: project,
        projectsByPath: projectsByPath,
        paths: paths,
      );
      if (resolved != null && builtByKey.containsKey(resolved.key)) {
        absorbDependency(builtByKey[resolved.key]!);
      }
    }

    final extraSwiftFlags = [
      ...XcodeSwiftSettings.flags(settings),
      ...settings.list('OTHER_SWIFT_FLAGS'),
    ];
    final extraCFlags = List<String>.of(settings.list('OTHER_CFLAGS'));
    final targetSwiftPmDeps = project.swiftPackageProductDependencies(
      targetObj.id,
      paths: paths,
    );
    if (targetSwiftPmDeps.isNotEmpty) {
      usesSwiftPm = true;
    }

    for (final fw in project.frameworksForTarget(
      targetObj.id,
      sdkRoot: toolchain.sdkPath,
      builtProductsDir: builtProductsDir,
      paths: paths,
    )) {
      // CocoaPods adds an aggregate stub. The individual archives are linked below.
      if (pods != null &&
          (fw.linkName.startsWith('Pods-') ||
              fw.linkName.startsWith('Pods_'))) {
        continue;
      }
      switch (fw.kind) {
        case PbxFrameworkKind.systemFramework:
          (fw.isWeak ? weakFrameworks : linkedFrameworks).add(fw.linkName);
          linkOrder.addAll(['-framework', fw.linkName]);
        case PbxFrameworkKind.systemLibrary:
          linkedLibraries.add(fw.linkName);
          linkOrder.add('-l${fw.linkName}');
        case PbxFrameworkKind.projectTarget ||
            PbxFrameworkKind.crossProjectTarget:
          final resolved = _resolveFrameworkDependency(
            fw,
            currentProjectPath: node.projectPath,
            currentProject: project,
            projectsByPath: projectsByPath,
            paths: paths,
          );
          if (resolved != null && builtByKey.containsKey(resolved.key)) {
            absorbDependency(builtByKey[resolved.key]!);
          }
        case PbxFrameworkKind.swiftPackageProduct:
          usesSwiftPm = true;
        case PbxFrameworkKind.xcframework:
          if (fw.resolvedPath case final xcfwPath?) {
            final slice = xcframeworkResolver.resolve(xcfwPath, target: target);
            if (slice.headersPath case final headers?) {
              headerSearchPaths.add(headers);
            }
            if (slice.kind == XcframeworkSliceKind.framework) {
              frameworkSearchPaths.add(paths.dirname(slice.libraryPath));
              swiftIncludePaths.add(paths.join(slice.libraryPath, 'Modules'));
              (fw.isWeak ? weakFrameworks : linkedFrameworks).add(
                paths.basenameWithoutExtension(slice.libraryPath),
              );
              if (_hasSwiftModuleInFramework(slice.libraryPath, fs, paths)) {
                linksSwift = true;
              }
              if (slice.isDynamicBinary) {
                onDynamicFramework(slice.libraryPath);
              }
            } else {
              linkedLibraries.add(slice.binaryPath);
              if (slice.isDynamicBinary) {
                onDynamicLibrary(slice.binaryPath);
              }
            }
          }
        case PbxFrameworkKind.framework:
          if (fw.resolvedPath case final fwPath?) {
            frameworkSearchPaths.add(paths.dirname(fwPath));
            swiftIncludePaths.add(paths.join(fwPath, 'Modules'));
            headerSearchPaths.add(paths.join(fwPath, 'Headers'));
            (fw.isWeak ? weakFrameworks : linkedFrameworks).add(
              paths.basenameWithoutExtension(fwPath),
            );
            if (_hasSwiftModuleInFramework(fwPath, fs, paths)) {
              linksSwift = true;
            }
            if (xcframeworkResolver.isDynamicFrameworkBinary(fwPath)) {
              onDynamicFramework(fwPath);
            }
          }
        case PbxFrameworkKind.staticLibrary:
          if (fw.resolvedPath case final libPath?) {
            linkedLibraries.add(libPath);
          }
        case PbxFrameworkKind.dynamicLibrary:
          if (fw.resolvedPath case final dylibPath?) {
            linkedLibraries.add(dylibPath);
            onDynamicLibrary(dylibPath);
          }
        case PbxFrameworkKind.other:
          break;
      }
    }

    frameworkSearchPaths.addAll(
      podHosts
          .expand((host) => host.products.frameworkPaths)
          .where((path) => !frameworkSearchPaths.contains(path)),
    );
    if (pods != null) {
      linkedLibraries.addAll(pods.libraries);
      swiftIncludePaths.add(pods.modulesDir);
      headerSearchPaths.addAll(pods.headerPaths);
      for (final map in pods.moduleMaps) {
        extraSwiftFlags.addAll(['-Xcc', '-fmodule-map-file=$map']);
        extraCFlags.add('-fmodule-map-file=$map');
      }
    }
    final packageLinkFlags = <String>[];
    if (usesSwiftPm && packages != null) {
      final swiftPmResult = packages.result;
      linksSwift = true;
      if (swiftPmResult.modulesDir case final modDir?) {
        swiftIncludePaths.add(modDir);
        headerSearchPaths.add(modDir);
      }
      for (final fw in swiftPmResult.frameworkPaths) {
        frameworkSearchPaths.add(paths.dirname(fw));
      }
      for (final map in swiftPmResult.moduleMapFiles) {
        extraSwiftFlags.addAll(['-Xcc', '-fmodule-map-file=$map']);
        extraCFlags.add('-fmodule-map-file=$map');
      }
      librarySearchPaths.add(paths.dirname(swiftPmResult.libraryPath));
      final isArchive =
          productType == PbxProductType.staticLibrary ||
          _isStaticFramework(productType, settings);
      if (!packages.isStatic) {
        linkedLibraries.add(swiftPmResult.libraryPath);
      } else if (!isArchive) {
        // Xcode links a package's objects directly, so none may be skipped.
        packageLinkFlags.addAll([
          '-force_load',
          swiftPmResult.libraryPath,
          ...swiftPmOrderedLinkFlags(swiftPmResult.staticLinkArguments),
        ]);
      }
    }

    for (final phase in project.copyFilesPhasesForTarget(
      targetObj.id,
      sdkRoot: toolchain.sdkPath,
      builtProductsDir: builtProductsDir,
      paths: paths,
    )) {
      for (final entry in phase.files) {
        final resolved = entry.resolvedPath;
        if (resolved == null) continue;
        switch (phase.destination) {
          case PbxCopyDestination.frameworks ||
              PbxCopyDestination.sharedFrameworks:
            if (paths.extension(resolved).toLowerCase() == '.framework') {
              if (fs.directory(resolved).existsSync() &&
                  xcframeworkResolver.isDynamicFrameworkBinary(resolved)) {
                onDynamicFramework(resolved);
              }
            } else if (paths.extension(resolved).toLowerCase() == '.dylib') {
              if (fs.file(resolved).existsSync()) {
                onDynamicLibrary(resolved);
              }
            }
          case PbxCopyDestination.resources:
            targetCopyResources.add((
              source: resolved,
              destinationSubdir: settings.expand(phase.dstPath),
            ));
          default:
            break;
        }
      }
    }

    // Handle pure resource bundle targets.
    if (productType == PbxProductType.bundle) {
      final bundleDir = paths.join(builtProductsDir, '$productName.bundle');
      if (fs.directory(bundleDir).existsSync()) {
        fs.directory(bundleDir).deleteSync(recursive: true);
      }
      await resources.compileAndStage(
        resourcePaths: rawResources,
        bundleDir: bundleDir,
        moduleName: moduleName,
        minimumOsVersion: minOs,
        deviceFamilies: SwiftInfoPlist.assetIdiomsFromSettings(
          settings.string('TARGETED_DEVICE_FAMILY'),
        ),
        carCacheDirectory: carCacheDir,
      );
      await _stageCopyResources(
        targetCopyResources,
        bundleDir: bundleDir,
        fs: fs,
        paths: paths,
      );
      final sourcePlist = _readTargetSourcePlist(project, targetObj, settings);
      await infoPlist.writeAuxiliaryBundlePlist(
        bundleDir: bundleDir,
        packageType: 'BNDL',
        bundleId: bundleId,
        executableName: executableName,
        productName: productName,
        minimumOsVersion: minOs,
        sdkPath: toolchain.sdkPath,
        buildSettings: settings.values,
        sourcePlist: sourcePlist,
        generatedKeys: infoPlist.synthesizeGeneratedKeys(settings.values),
        marketingVersion: marketingVersion,
        bundleVersion: bundleVersion,
        developmentRegion: devRegion,
      );
      return XcodeBuiltTarget(
        node: node,
        productType: productType,
        productName: productName,
        moduleName: moduleName,
        bundleId: bundleId,
        builtProductsDir: builtProductsDir,
        bundlePath: bundleDir,
      );
    }

    // Prepare framework bundle directories and headers before compiling.
    String? bundleDir;
    String? binaryPath;
    String? frameworkPublicHeadersDir;
    var isDynamicBinary = true;

    switch (productType) {
      case PbxProductType.application:
        if (isRoot) {
          binaryPath = paths.join(builtProductsDir, executableName);
        } else {
          bundleDir = paths.join(outputDir, '$productName.app');
          if (fs.directory(bundleDir).existsSync()) {
            fs.directory(bundleDir).deleteSync(recursive: true);
          }
          fs.directory(bundleDir).createSync(recursive: true);
          binaryPath = paths.join(bundleDir, executableName);
        }
      case PbxProductType.appExtension:
        bundleDir = paths.join(builtProductsDir, '$productName.appex');
        if (fs.directory(bundleDir).existsSync()) {
          fs.directory(bundleDir).deleteSync(recursive: true);
        }
        fs.directory(bundleDir).createSync(recursive: true);
        binaryPath = paths.join(bundleDir, executableName);
      case PbxProductType.framework:
        bundleDir = paths.join(builtProductsDir, '$productName.framework');
        if (fs.directory(bundleDir).existsSync()) {
          fs.directory(bundleDir).deleteSync(recursive: true);
        }
        fs.directory(bundleDir).createSync(recursive: true);
        binaryPath = paths.join(bundleDir, executableName);
        isDynamicBinary = !_isStaticFramework(productType, settings);
        frameworkPublicHeadersDir = paths.join(bundleDir, 'Headers');
        await _stageFrameworkHeadersAndModuleMap(
          project: project,
          targetObj: targetObj,
          frameworkDir: bundleDir,
          moduleName: moduleName,
          settings: settings,
        );
        if (swiftFiles.isNotEmpty &&
            fs
                .file(paths.join(bundleDir, 'Modules', 'module.modulemap'))
                .existsSync()) {
          extraSwiftFlags.add('-import-underlying-module');
        }
      case PbxProductType.staticLibrary:
        binaryPath = paths.join(builtProductsDir, 'lib$productName.a');
        isDynamicBinary = false;
      case PbxProductType.dynamicLibrary:
        binaryPath = paths.join(builtProductsDir, 'lib$productName.dylib');
      case PbxProductType.bundle ||
          PbxProductType.unitTest ||
          PbxProductType.uiTest ||
          PbxProductType.other:
        throw XcrossError(
          'Unsupported Xcode product type $productType for target "$targetName".',
        );
    }

    final nativeKind = _mapNativeProductKind(
      productType,
      isStaticFramework:
          productType == PbxProductType.framework && !isDynamicBinary,
    );

    final predefs = _sanitizePreprocessorDefs(
      settings.list('GCC_PREPROCESSOR_DEFINITIONS'),
    );
    final swiftConds = [
      ...settings.list('SWIFT_ACTIVE_COMPILATION_CONDITIONS'),
    ];
    if (pods != null) {
      if (!predefs.contains('COCOAPODS=1')) predefs.add('COCOAPODS=1');
      if (!swiftConds.contains('COCOAPODS')) swiftConds.add('COCOAPODS');
    }

    final bridgingHeader = _resolvePathSetting(
      settings.string('SWIFT_OBJC_BRIDGING_HEADER'),
      baseDir: project.projectDirectory,
      paths: paths,
    );

    final compileOutput = await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: targetName,
        productName: productName,
        moduleName: moduleName,
        productKind: nativeKind,
        minimumOsVersion: minOs,
        configuration: configuration == SwiftConfiguration.debug
            ? NativeBuildConfiguration.debug
            : NativeBuildConfiguration.release,
        intermediatesDir: targetIntermediates,
        outputBinaryPath: binaryPath,
        moduleOutputDir: moduleOutputDir,
        swiftFiles: swiftFiles,
        objcFiles: objcFiles,
        objcxxFiles: objcxxFiles,
        cFiles: cFiles,
        cxxFiles: cxxFiles,
        bridgingHeader: bridgingHeader,
        swiftVersion: settings.string('SWIFT_VERSION'),
        objcArcEnabled: settings.flag(
          'CLANG_ENABLE_OBJC_ARC',
          defaultValue: true,
        ),
        modulesEnabled: settings.flag(
          'CLANG_ENABLE_MODULES',
          defaultValue: true,
        ),
        alwaysSearchUserPaths: settings.flag('ALWAYS_SEARCH_USER_PATHS'),
        deadStrip: settings.flag('DEAD_CODE_STRIPPING', defaultValue: true),
        headerSearchPaths: headerSearchPaths,
        userHeaderSearchPaths: userHeaderSearchPaths,
        frameworkSearchPaths: frameworkSearchPaths,
        swiftIncludePaths: swiftIncludePaths,
        librarySearchPaths: librarySearchPaths,
        preprocessorDefinitions: predefs,
        swiftConditions: swiftConds,
        otherCFlags: extraCFlags,
        otherCxxFlags: settings.list('OTHER_CPLUSPLUSFLAGS'),
        otherSwiftFlags: extraSwiftFlags,
        otherLdFlags: [
          ...settings.list('OTHER_LDFLAGS'),
          ...podHosts.linkFlags,
          ...packageLinkFlags,
        ],
        linkedLibraries: linkedLibraries.toSet().toList(),
        linkedFrameworks: linkedFrameworks,
        weakFrameworks: weakFrameworks,
        linkOrder: linkOrder,
        matchAppleDylibList: configuration == SwiftConfiguration.release,
        runtimeSearchPaths: settings.list('LD_RUNPATH_SEARCH_PATHS'),
        macroServerArguments: macroArgs,
        cLanguageStandard: settings.string('GCC_C_LANGUAGE_STANDARD'),
        cxxLanguageStandard: settings.string('CLANG_CXX_LANGUAGE_STANDARD'),
        workingDirectory: project.projectDirectory,
        linksSwift: linksSwift,
      ),
    );

    if (productType == PbxProductType.framework && bundleDir != null) {
      await _finalizeFrameworkModules(
        frameworkDir: bundleDir,
        moduleName: moduleName,
        swiftModulePath: compileOutput.swiftModulePath,
        generatedObjcHeaderPath: compileOutput.generatedObjcHeaderPath,
      );
    }

    var targetEntitlements = const <String, Object?>{};
    if (bundleDir != null) {
      targetEntitlements = await _stageTargetBundleContents(
        project: project,
        targetObj: targetObj,
        isRoot: isRoot,
        rootProject: rootProject,
        productType: productType,
        productName: productName,
        moduleName: moduleName,
        bundleId: bundleId,
        executableName: executableName,
        minOs: minOs,
        marketingVersion: marketingVersion,
        bundleVersion: bundleVersion,
        devRegion: devRegion,
        settings: settings,
        rawResources: [
          ...rawResources,
          if (isDynamicBinary) ...podHosts.resourceSources,
        ],
        targetCopyResources: targetCopyResources,
        bundleDir: bundleDir,
        carCacheDir: carCacheDir,
      );
    }

    final isStaticTarget =
        productType == PbxProductType.staticLibrary ||
        (productType == PbxProductType.framework && !isDynamicBinary);

    return XcodeBuiltTarget(
      node: node,
      productType: productType,
      productName: productName,
      moduleName: moduleName,
      bundleId: bundleId,
      builtProductsDir: builtProductsDir,
      binaryPath: binaryPath,
      bundlePath: bundleDir,
      moduleDir: compileOutput.swiftModulePath == null
          ? null
          : paths.dirname(compileOutput.swiftModulePath!),
      generatedHeadersDir: compileOutput.generatedObjcHeaderPath == null
          ? null
          : paths.dirname(compileOutput.generatedObjcHeaderPath!),
      publicHeadersDir: frameworkPublicHeadersDir,
      isDynamicBinary: isDynamicBinary,
      podHosts: podHosts,
      transitiveStaticLibs: [
        if (isStaticTarget) ...linkedLibraries.where((l) => l.endsWith('.a')),
      ],
      transitiveSystemLibs: [
        if (isStaticTarget) ...linkedLibraries.where((l) => !l.endsWith('.a')),
      ],
      transitiveFrameworks: [if (isStaticTarget) ...linkedFrameworks],
      transitiveWeakFrameworks: [if (isStaticTarget) ...weakFrameworks],
      usesSwiftPm: usesSwiftPm,
      usesSwift: swiftFiles.isNotEmpty || linksSwift || usesSwiftPm,
      entitlements: targetEntitlements,
      executableName: executableName,
      marketingVersion: marketingVersion,
      bundleVersion: bundleVersion,
      developmentRegion: devRegion,
      rawResources: rawResources,
      copyResources: targetCopyResources,
    );
  }

  Future<Map<String, Object?>> _stageTargetBundleContents({
    required PbxProject project,
    required PbxObject targetObj,
    required bool isRoot,
    required SwiftProject rootProject,
    required PbxProductType productType,
    required String productName,
    required String moduleName,
    required String bundleId,
    required String executableName,
    required String minOs,
    required String marketingVersion,
    required String bundleVersion,
    required String devRegion,
    required ResolvedTargetSettings settings,
    required List<String> rawResources,
    required List<({String source, String destinationSubdir})>
    targetCopyResources,
    required String bundleDir,
    required String carCacheDir,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final sourcePlist = _readTargetSourcePlist(
      project,
      targetObj,
      settings,
      configInfoOverridePath:
          isRoot && rootProject.projectConfig?.infoPath != null
          ? paths.joinAll([
              rootProject.root,
              ...SwiftBuildHelpers.splitMixedPath(
                rootProject.projectConfig!.infoPath!,
              ),
            ])
          : null,
    );
    final generatedKeys = infoPlist.synthesizeGeneratedKeys(settings.values);
    final rawLaunchStoryboard = AppResourceCompiler.launchStoryboardNameOfDict({
      ...generatedKeys,
      ...?sourcePlist,
    });
    final launchStoryboardName = rawLaunchStoryboard == null
        ? null
        : settings.expand(rawLaunchStoryboard);
    final verbatimResources = isRoot
        ? (rootProject.projectConfig?.resources ?? const <String>[])
        : const <String>[];

    final compiledResources = await resources.compileAndStage(
      resourcePaths: rawResources,
      bundleDir: bundleDir,
      moduleName: moduleName,
      minimumOsVersion: minOs,
      appIconName: settings.string('ASSETCATALOG_COMPILER_APPICON_NAME'),
      alternateAppIconNames: settings.list(
        'ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES',
      ),
      includeAllAppIcons: settings.flag(
        'ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS',
      ),
      accentColorName: settings.string(
        'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME',
      ),
      launchStoryboardName: launchStoryboardName,
      deviceFamilies: SwiftInfoPlist.assetIdiomsFromSettings(
        settings.string('TARGETED_DEVICE_FAMILY'),
      ),
      carCacheDirectory: carCacheDir,
      projectRoot: rootProject.root,
      verbatimResources: verbatimResources,
    );
    await _stageCopyResources(
      targetCopyResources,
      bundleDir: bundleDir,
      fs: fs,
      paths: paths,
    );

    final entitlementVariables = <String, String>{
      ...settings.values,
      'PRODUCT_BUNDLE_IDENTIFIER': bundleId,
      'PRODUCT_NAME': productName,
    };
    if (productType == PbxProductType.application) {
      final explicitEntitlementsPath =
          rootProject.projectConfig?.entitlementsPath == null
          ? null
          : paths.joinAll([
              rootProject.root,
              ...SwiftBuildHelpers.splitMixedPath(
                rootProject.projectConfig!.entitlementsPath!,
              ),
            ]);
      final resolvedEntitlements = assembler.resolveEntitlements(
        project: project,
        pbxTarget: targetObj,
        configuration: settings.configurationName,
        expand: settings.expand,
        explicitEntitlementsPath: explicitEntitlementsPath,
        declaredSetting: settings.string('CODE_SIGN_ENTITLEMENTS'),
        projectRoot: rootProject.root,
        appName: productName,
        searchFirst: [project.projectDirectory, rootProject.root],
        variables: entitlementVariables,
        subject: productName,
      );
      final plistBuildSettings = resolvedEntitlements.appGroups.isEmpty
          ? settings.values
          : <String, String>{
              'CUSTOM_GROUP_ID': resolvedEntitlements.appGroups.first,
              ...settings.values,
            };

      final iconPath = rootProject.projectConfig?.iconPath == null
          ? null
          : paths.joinAll([
              rootProject.root,
              ...SwiftBuildHelpers.splitMixedPath(
                rootProject.projectConfig!.iconPath!,
              ),
            ]);

      await infoPlist.writeAppInfoPlist(
        bundleDir: bundleDir,
        bundleId: bundleId,
        executableName: executableName,
        productName: productName,
        minimumOsVersion: minOs,
        sdkPath: toolchain.sdkPath,
        buildSettings: plistBuildSettings,
        sourcePlist: sourcePlist,
        generatedKeys: generatedKeys,
        compiledResources: compiledResources.assetCatalogResult,
        marketingVersion: marketingVersion,
        bundleVersion: bundleVersion,
        developmentRegion: devRegion,
        iconPath: iconPath,
      );
      return resolvedEntitlements.entitlements;
    }

    final pkgType = productType == PbxProductType.appExtension
        ? 'XPC!'
        : 'FMWK';
    final resolvedEntitlements = productType == PbxProductType.appExtension
        ? assembler.resolveEntitlements(
            project: project,
            pbxTarget: targetObj,
            configuration: settings.configurationName,
            expand: settings.expand,
            declaredSetting: settings.string('CODE_SIGN_ENTITLEMENTS'),
            allowSearchFallback: false,
            projectRoot: rootProject.root,
            appName: productName,
            variables: entitlementVariables,
            subject: productName,
          )
        : SwiftResolvedEntitlements.empty;
    final auxSettings = resolvedEntitlements.appGroups.isEmpty
        ? settings.values
        : <String, String>{
            'CUSTOM_GROUP_ID': resolvedEntitlements.appGroups.first,
            ...settings.values,
          };

    await infoPlist.writeAuxiliaryBundlePlist(
      bundleDir: bundleDir,
      packageType: pkgType,
      bundleId: bundleId,
      executableName: executableName,
      productName: productName,
      minimumOsVersion: minOs,
      sdkPath: toolchain.sdkPath,
      buildSettings: auxSettings,
      sourcePlist: sourcePlist,
      generatedKeys: generatedKeys,
      marketingVersion: marketingVersion,
      bundleVersion: bundleVersion,
      developmentRegion: devRegion,
    );
    return resolvedEntitlements.entitlements;
  }

  Future<void> _stageCopyResources(
    List<({String source, String destinationSubdir})> copyItems, {
    required String bundleDir,
    required HostFileSystemInterface fs,
    required p.Context paths,
  }) async {
    for (final copyItem in copyItems) {
      final destDir = copyItem.destinationSubdir.isEmpty
          ? bundleDir
          : paths.normalize(
              paths.joinAll([
                bundleDir,
                ...SwiftBuildHelpers.splitMixedPath(copyItem.destinationSubdir),
              ]),
            );
      final destPath = paths.join(destDir, paths.basename(copyItem.source));
      if (fs.directory(copyItem.source).existsSync()) {
        await SwiftBuildHelpers.copyDirectoryMaterialized(
          copyItem.source,
          destPath,
          fileSystem: fs,
          paths: paths,
          log: runner.log,
        );
      } else if (fs.file(copyItem.source).existsSync()) {
        await SwiftBuildHelpers.copyFileMaterialized(
          copyItem.source,
          destPath,
          fileSystem: fs,
          paths: paths,
          log: runner.log,
        );
      }
    }
  }

  bool _hasSwiftModuleInFramework(
    String frameworkPath,
    HostFileSystemInterface fs,
    p.Context paths,
  ) {
    final modulesDir = fs.directory(paths.join(frameworkPath, 'Modules'));
    if (!modulesDir.existsSync()) return false;
    for (final entry in modulesDir.listSync(followLinks: false)) {
      if (paths.extension(entry.path).toLowerCase() == '.swiftmodule') {
        return true;
      }
    }
    return false;
  }

  Map<String, Object?>? _readTargetSourcePlist(
    PbxProject project,
    PbxObject targetObj,
    ResolvedTargetSettings settings, {
    String? configInfoOverridePath,
  }) {
    final paths = runner.host.paths.context;
    final infoPath =
        configInfoOverridePath ??
        _resolvePathSetting(
          settings.string('INFOPLIST_FILE'),
          baseDir: project.projectDirectory,
          paths: paths,
        );
    if (infoPath == null) return null;
    return infoPlist.readPlistIfExists(infoPath);
  }

  Future<void> _stageFrameworkHeadersAndModuleMap({
    required PbxProject project,
    required PbxObject targetObj,
    required String frameworkDir,
    required String moduleName,
    required ResolvedTargetSettings settings,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final headersDir = paths.join(frameworkDir, 'Headers');
    final privateHeadersDir = paths.join(frameworkDir, 'PrivateHeaders');
    final modulesDir = paths.join(frameworkDir, 'Modules');

    final publicHeaderBasenames = <String>[];
    for (final header in project.headersForTarget(targetObj.id, paths: paths)) {
      if (header.role == PbxHeaderRole.project) continue;
      final destRoot = header.role == PbxHeaderRole.public
          ? headersDir
          : privateHeadersDir;
      final basename = paths.basename(header.resolvedPath);
      await SwiftBuildHelpers.copyFileMaterialized(
        header.resolvedPath,
        paths.join(destRoot, basename),
        fileSystem: fs,
        paths: paths,
        log: runner.log,
      );
      if (header.role == PbxHeaderRole.public) {
        publicHeaderBasenames.add(basename);
      }
    }

    final customMap = _resolvePathSetting(
      settings.string('MODULEMAP_FILE'),
      baseDir: project.projectDirectory,
      paths: paths,
    );
    if (customMap != null && fs.file(customMap).existsSync()) {
      await SwiftBuildHelpers.copyFileMaterialized(
        customMap,
        paths.join(modulesDir, 'module.modulemap'),
        fileSystem: fs,
        paths: paths,
        log: runner.log,
      );
      return;
    }

    final definesModule = settings.flag('DEFINES_MODULE', defaultValue: true);
    if (!definesModule || publicHeaderBasenames.isEmpty) return;

    final umbrellaName = publicHeaderBasenames.contains('$moduleName.h')
        ? '$moduleName.h'
        : publicHeaderBasenames.first;
    fs.directory(modulesDir).createSync(recursive: true);
    await fs.file(paths.join(modulesDir, 'module.modulemap')).writeAsString('''
framework module $moduleName {
  umbrella header "$umbrellaName"
  export *
  module * { export * }
}
''', flush: true);
  }

  Future<void> _finalizeFrameworkModules({
    required String frameworkDir,
    required String moduleName,
    required String? swiftModulePath,
    required String? generatedObjcHeaderPath,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final modulesDir = paths.join(frameworkDir, 'Modules');
    final headersDir = paths.join(frameworkDir, 'Headers');

    if (swiftModulePath != null && fs.file(swiftModulePath).existsSync()) {
      final swiftModuleBundle = paths.join(
        modulesDir,
        '$moduleName.swiftmodule',
      );
      fs.directory(swiftModuleBundle).createSync(recursive: true);
      await SwiftBuildHelpers.copyFileMaterialized(
        swiftModulePath,
        paths.join(swiftModuleBundle, target.swiftModuleSliceFilename),
        fileSystem: fs,
        paths: paths,
        log: runner.log,
      );
    }

    if (generatedObjcHeaderPath != null &&
        fs.file(generatedObjcHeaderPath).existsSync()) {
      final headerName = '$moduleName-Swift.h';
      await SwiftBuildHelpers.copyFileMaterialized(
        generatedObjcHeaderPath,
        paths.join(headersDir, headerName),
        fileSystem: fs,
        paths: paths,
        log: runner.log,
      );
      final mapFile = fs.file(paths.join(modulesDir, 'module.modulemap'));
      if (mapFile.existsSync()) {
        final existing = await mapFile.readAsString();
        if (!existing.contains(headerName)) {
          await mapFile.writeAsString('''
$existing
module $moduleName.Swift {
  header "$headerName"
  requires objc
}
''', flush: true);
        }
      } else {
        fs.directory(modulesDir).createSync(recursive: true);
        await mapFile.writeAsString('''
framework module $moduleName {
  header "$headerName"
  requires objc
}
''', flush: true);
      }
    }
  }

  NativeTargetProductKind _mapNativeProductKind(
    PbxProductType type, {
    required bool isStaticFramework,
  }) => switch (type) {
    PbxProductType.application => NativeTargetProductKind.application,
    PbxProductType.framework =>
      isStaticFramework
          ? NativeTargetProductKind.staticLibrary
          : NativeTargetProductKind.framework,
    PbxProductType.staticLibrary => NativeTargetProductKind.staticLibrary,
    PbxProductType.dynamicLibrary => NativeTargetProductKind.dynamicLibrary,
    PbxProductType.appExtension => NativeTargetProductKind.appExtension,
    _ => NativeTargetProductKind.application,
  };

  String _resolveSubTargetBundleId({
    required ResolvedTargetSettings settings,
    required PbxProductType productType,
    required String productName,
    required String rootBundleId,
  }) {
    final explicit = settings.string('PRODUCT_BUNDLE_IDENTIFIER');
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final sanitized = productName.toLowerCase().replaceAll(
      RegExp('[^a-z0-9-]+'),
      '-',
    );
    return '$rootBundleId.$sanitized';
  }

  List<String> _sanitizePreprocessorDefs(List<String> raw) => [
    for (final entry in raw)
      if (entry.isNotEmpty && entry != r'$(inherited)')
        if (entry.startsWith('-D')) entry.substring(2) else entry,
  ];

  String? _resolvePathSetting(
    String? raw, {
    required String baseDir,
    required p.Context paths,
  }) {
    if (raw == null || raw.trim().isEmpty) return null;
    final cleaned = raw.trim();
    if (paths.isAbsolute(cleaned)) return paths.normalize(cleaned);
    return paths.normalize(
      paths.joinAll([baseDir, ...SwiftBuildHelpers.splitMixedPath(cleaned)]),
    );
  }

  String _packageIdentityFromPath(String pkgPath, p.Context paths) =>
      paths.basename(paths.normalize(pkgPath)).toLowerCase();

  String _packageIdentityFromUrl(String url) {
    final trimmed = url.trim().replaceAll(RegExp(r'/+$'), '');
    final last = trimmed.split('/').last;
    return (last.endsWith('.git') ? last.substring(0, last.length - 4) : last)
        .toLowerCase();
  }

  String _remotePackageDeclaration(PbxRemoteSwiftPackage remote) {
    final url = _escapeSwift(remote.repositoryUrl);
    final req = remote.requirement;
    final constraint = switch (remote.requirementKind) {
      'upToNextMajorVersion' =>
        'from: "${_escapeSwift(req['minimumVersion'] ?? '1.0.0')}"',
      'upToNextMinorVersion' =>
        '.upToNextMinor(from: "${_escapeSwift(req['minimumVersion'] ?? '1.0.0')}")',
      'exactVersion' =>
        'exact: "${_escapeSwift(req['minimumVersion'] ?? '1.0.0')}"',
      'versionRange' =>
        '"${_escapeSwift(req['minimumVersion'] ?? '1.0.0')}"..<'
            '"${_escapeSwift(req['maximumVersion'] ?? '2.0.0')}"',
      'branch' => 'branch: "${_escapeSwift(req['branch'] ?? 'main')}"',
      'revision' => 'revision: "${_escapeSwift(req['revision'] ?? '')}"',
      _ => 'from: "${_escapeSwift(req['minimumVersion'] ?? '1.0.0')}"',
    };
    return '.package(url: "$url", $constraint)';
  }

  String _escapeSwift(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

  String _fallbackBundleId(String productName) {
    final sanitized = productName
        .toLowerCase()
        .replaceAll(RegExp('[^a-z0-9]+'), '')
        .trim();
    return 'com.example.${sanitized.isEmpty ? 'app' : sanitized}';
  }
}
