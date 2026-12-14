// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/composition/flutter/ios_gen_snapshot.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcworkspace_reader.dart';
import 'package:xcross/src/shared/cli/basic/doctor_environment_checks.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/compose/build/swift_runner_builder.dart';
import 'package:xcross/src/shared/compose/kmp_project_detector.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swift/swift_import.dart';
import 'package:xcross/src/shared/compose/swift/swift_import_check.dart';
import 'package:xcross/src/shared/compose/swift/swift_import_scanner.dart';
import 'package:xcross/src/shared/compose/swift/swift_module_index.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_swift_packages_reader.dart';
import 'package:xcross/src/shared/compose/swiftpm/swift_package_model.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_resolver.dart';
import 'package:xcross/src/shared/flutter/gen_snapshot/ios_gen_snapshot_mode.dart';
import 'package:xcross/src/shared/flutter/gen_snapshot/ios_gen_snapshot_resolver.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/packages/package_config_resolver.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_discovery.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_inspection.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';

/// The read-only checks behind `xcross flutter doctor`,
/// `xcross compose doctor`, and `xcross swift doctor`, grouped so each
/// framework examines only what its own build and run actually need.
@internal
final class DoctorSections<T extends PlatformHostInterface> {
  DoctorSections(this.runtime, {required this.environment, String? projectRoot})
    : projectRoot = projectRoot ?? runtime.host.paths.context.current,
      features = composePhysicalFeatures(runtime),
      packageConfigs = PackageConfigResolver(
        fileSystem: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
      );

  final XcrossRuntime<T> runtime;
  final DoctorEnvironmentChecks<T> environment;
  final String projectRoot;
  final XcrossBuildFeatures<T> features;
  final PackageConfigResolver packageConfigs;

  List<DoctorSection> get flutter => [
    DoctorSection('Flutter project', flutterProject),
    DoctorSection('iOS toolchain', _flutterToolchain),
    ..._hostChecks,
  ];

  List<DoctorSection> get compose => [
    DoctorSection('Compose project', composeProject),
    DoctorSection('Compose toolchain', composeToolchain),
    ..._hostChecks,
  ];

  List<DoctorSection> get swift => [
    DoctorSection('Swift project', swiftProject),
    DoctorSection('Swift toolchain', _swiftToolchain),
    ..._hostChecks,
  ];

  List<DoctorSection> get _hostChecks => [
    if (runtime.host is WindowsHostInterface ||
        runtime.host is LinuxHostInterface)
      DoctorSection('Optional CocoaPods tools', environment.cocoaPods),
    DoctorSection('Deployment', environment.deployment),
  ];

  bool _exists(String name) => runtime.host.fileSystem
      .file(runtime.host.paths.context.join(projectRoot, name))
      .existsSync();

  Future<DoctorCheck> _swiftPmLibrarian() => environment.swiftPmLibrarian(
    features.swiftPmBuilder.engine.librarianResolver.resolveLibrarian,
  );

  Future<List<DoctorCheck>> _swiftToolchain() async => [
    ...await environment.iosToolchain(),
    await _swiftPmLibrarian(),
  ];

  Future<List<DoctorCheck>> _flutterToolchain() async => [
    ...await _swiftToolchain(),
    await environment.llvmLipo(
      () => features.flutterRuntime.nativeTools.findLlvmTool('llvm-lipo'),
    ),
    await environment.llvmStrip(),
  ];

  /// The Flutter SDK is checked even outside a project: it is the one
  /// project-level requirement that does not depend on having one.
  Future<List<DoctorCheck>> flutterProject() async {
    if (!_exists('pubspec.yaml')) {
      return [
        const DoctorCheck.warning(
          'Project',
          'No pubspec.yaml in the current directory.',
        ),
        await _flutterSdk(),
      ];
    }
    final project = _flutterPubspec();
    if (project.status == DoctorStatus.failure) {
      return [project, await _flutterSdk()];
    }
    final sdk = await _flutterSdk();
    return [
      project,
      _flutterEntrypoint(),
      sdk,
      await _flutterPackages(),
      if (sdk.status == DoctorStatus.success) ...await _aotCompilers(sdk.path!),
    ];
  }

  /// Whether release and profile builds will find an iOS AOT compiler.
  ///
  /// Debug builds never need one, so a missing compiler is a warning, and a
  /// failed network check is reported without failing the doctor.
  Future<List<DoctorCheck>> _aotCompilers(String flutterRoot) async {
    final resolver = composeIosGenSnapshotResolver(
      runner: runtime.runner,
      downloader: runtime.downloader,
      createHttpClient: runtime.createHttpClient,
      config: runtime.config,
    );
    final checks = <DoctorCheck>[];
    for (final mode in IosGenSnapshotMode.values) {
      final label = 'AOT compiler (${mode.name})';
      final IosGenSnapshotAvailability found;
      try {
        found = await resolver.availability(
          flutterRoot: flutterRoot,
          engineDirectory: features.flutterRuntime
              .engineCache(flutterRoot, mode: FlutterBuildMode.of(mode))
              .engineDirectory,
          mode: mode,
        );
      } on Object catch (error) {
        checks.add(DoctorCheck.warning(label, '$error'));
        continue;
      }
      checks.add(switch (found.source) {
        IosGenSnapshotSource.flutterSdk => DoctorCheck.success(
          label,
          'Shipped with the Flutter engine',
          path: found.path,
        ),
        IosGenSnapshotSource.cache => DoctorCheck.success(
          label,
          'Cached',
          path: found.path,
        ),
        IosGenSnapshotSource.pinned => DoctorCheck.success(
          label,
          'Pinned in xcross config',
          path: found.path,
        ),
        IosGenSnapshotSource.download => DoctorCheck.success(
          label,
          'Published; downloaded on the first build '
          '(`xcross flutter precache` fetches it now)',
        ),
        null => DoctorCheck.warning(
          label,
          '${found.detail ?? 'Unavailable'}'
          '${found.unknown ? '' : ' Debug builds are unaffected.'}',
        ),
      });
    }
    return checks;
  }

  DoctorCheck _flutterPubspec() {
    try {
      return DoctorCheck.success(
        'Project',
        features.flutterRuntime.pubspecs.loadSync(projectRoot).name,
      );
    } on Object catch (error) {
      return DoctorCheck.failure('Project', '$error');
    }
  }

  DoctorCheck _flutterEntrypoint() {
    final entrypoint = runtime.host.fileSystem.file(
      runtime.host.paths.context.join(projectRoot, 'lib', 'main.dart'),
    );
    return entrypoint.existsSync()
        ? DoctorCheck.success('Entrypoint', 'Found', path: entrypoint.path)
        : const DoctorCheck.failure(
            'Entrypoint',
            'lib/main.dart does not exist.',
          );
  }

  Future<DoctorCheck> _flutterSdk() async {
    try {
      final flutterRoot = await features.flutterRuntime.resolveFlutterRoot(
        projectRoot: projectRoot,
      );
      final paths = runtime.host.paths.context;
      final files = runtime.host.fileSystem;
      final flutter = runtime.runner.hostExecutableName(
        'flutter',
        extension: '.bat',
      );
      final missing =
          [
            paths.join('bin', flutter),
            paths.join('packages', 'flutter_tools', 'pubspec.yaml'),
          ].where(
            (file) => !files.file(paths.join(flutterRoot, file)).existsSync(),
          );
      if (missing.isNotEmpty) {
        return DoctorCheck.failure(
          'Flutter SDK',
          'Not a Flutter SDK: missing ${missing.join(', ')}. '
              'Set roots.flutterSdk in xcross_project.yaml or FLUTTER_ROOT to the '
              'actual SDK directory, not a Flutter shim.',
          path: flutterRoot,
        );
      }
      return DoctorCheck.success('Flutter SDK', 'Found', path: flutterRoot);
    } on Object catch (error) {
      return DoctorCheck.failure('Flutter SDK', '$error');
    }
  }

  Future<DoctorCheck> _flutterPackages() async {
    final packageConfig = await packageConfigs.find(projectRoot);
    return packageConfig == null
        ? const DoctorCheck.warning(
            'Packages',
            'No package_config.json; `flutter pub get` will be required.',
          )
        : DoctorCheck.success('Packages', 'Resolved', path: packageConfig);
  }

  Future<List<DoctorCheck>> composeProject() async {
    if (!_exists('settings.gradle.kts') && !_exists('settings.gradle')) {
      return const [
        DoctorCheck.warning(
          'Project',
          'No settings.gradle.kts or settings.gradle in the current '
              'directory.',
        ),
      ];
    }
    try {
      final project = KmpProjectDetector(
        files: runtime.host.fileSystem,
        log: runtime.log,
        root: projectRoot,
      ).detect();
      return [
        DoctorCheck.success('Project', project.moduleName),
        if (project.iosAppDir != null)
          DoctorCheck.success('iOS app', project.iosAppRelativePath),
        if (project.entryKind == KmpEntryKind.swiftApp) _swiftImports(project),
      ];
    } on Object catch (error) {
      return [DoctorCheck.failure('Project', '$error')];
    }
  }

  /// Whether the Swift sources import only modules the installed Darwin SDK
  /// provides. Read-only: a missing SDK is a warning, since the `Darwin SDK`
  /// row already reports it.
  DoctorCheck _swiftImports(KmpProject project) {
    const name = 'Swift imports';
    final String sdkPath;
    final String bundle;
    final repository = environment.repository;
    final platform = environment.buildPlatform;
    try {
      final sdk = repository.current();
      if (sdk == null) throw StateError('Darwin SDK is not installed.');
      sdkPath = repository.iosSdk(sdk, target: platform);
      bundle = sdk.swiftSdkPath;
    } on Object {
      return const DoctorCheck.warning(
        name,
        'Not checked: the Darwin SDK is not installed '
        '(see the Darwin SDK row).',
      );
    }
    final List<UnresolvedSwiftImport> missing;
    final HostSwiftPackages declared;
    try {
      declared = readHostSwiftPackages(
        files: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
        iosAppDir: project.iosAppPath,
      );
    } on Object catch (error) {
      return DoctorCheck.warning(
        name,
        'Not checked: could not read the Swift packages of the Xcode '
        'project ($error).',
      );
    }
    final int fromSdk;
    final bool packagesKnown;
    try {
      final sdkIndex = swiftModuleIndexFor(
        files: runtime.host.fileSystem,
        sdkPath: sdkPath,
        darwinSdkBundle: bundle,
        platformSdkName: platform.sdkName,
        baseName: project.baseName,
      );
      fromSdk = project.requiredSwiftModules.where(sdkIndex.contains).length;
      // Without building, a package provides its product names and the
      // targets of a local package, plus every target of the graph an
      // earlier `compose build` resolved; `compose build` checks the built
      // ones. A remote package not fetched yet may bring other modules.
      final known = declaredPackageModules(
        declared,
        runtime.host.fileSystem,
        scratchDir: declared.isEmpty ? null : _swiftPmScratch(project),
      );
      packagesKnown = known.complete;
      final index = swiftModuleIndexFor(
        files: runtime.host.fileSystem,
        sdkPath: sdkPath,
        darwinSdkBundle: bundle,
        platformSdkName: platform.sdkName,
        baseName: project.baseName,
        extraModules: known.modules,
      );
      missing = unresolvedSwiftImports(project, index);
    } on Object catch (error) {
      return DoctorCheck.warning(
        name,
        'Not checked: could not read the SDK ($error).',
      );
    }
    if (missing.isEmpty) {
      final count = project.requiredSwiftModules.length;
      final fromPackages = count - fromSdk;
      String modules(int n) => n == 1 ? '1 module' : '$n modules';
      return DoctorCheck.success(
        name,
        count == 0
            ? 'No unconditional imports to check'
            : fromPackages > 0
            ? '${modules(count)} resolve: $fromSdk from the Darwin SDK, '
                  '$fromPackages from Swift packages'
            : count == 1
            ? '1 module resolves against the Darwin SDK'
            : '$count modules resolve against the Darwin SDK',
      );
    }
    if (!packagesKnown) {
      return DoctorCheck.warning(
        name,
        'Checked when `xcross compose build` builds the Swift packages '
        '(not known before they are fetched):\n'
        '${formatUnresolvedSwiftImports(project, missing).join('\n')}',
      );
    }
    return DoctorCheck.failure(
      name,
      '${declared.isEmpty ? 'Not provided by the Darwin SDK' : 'Not provided by the Darwin SDK or the Swift packages'}:\n'
      '${formatUnresolvedSwiftImports(project, missing).join('\n')}',
    );
  }

  /// The SwiftPM scratch directory `compose build` uses for [project], or
  /// null when it cannot be located (then remote packages count as unknown).
  String? _swiftPmScratch(KmpProject project) {
    try {
      return features.swiftPmBuilder
          .workspaceFor(
            project.root,
            environment: runtime.runner.effectiveEnvironment,
          )
          .scratch;
    } on Object {
      return null;
    }
  }

  /// One row per tool the Compose build resolves. The Darwin SDK and linker
  /// rows reuse the shared iOS checks once resolved, so a stale SDK or a
  /// defective `ld64.lld` reads the same as it does for Flutter.
  Future<List<DoctorCheck>> composeToolchain() async {
    final requirements = await features.composeResolver.requirements(
      environment: runtime.runner.effectiveEnvironment,
      projectRoot: projectRoot,
    );
    return [
      environment.hostSupport(),
      for (final requirement in requirements)
        await _composeRequirement(requirement),
      await _swiftPmLibrarian(),
    ];
  }

  Future<List<DoctorCheck>> swiftProject() async {
    final fs = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    if (!SwiftProjectInspector.hasSwiftProject(fs, paths, projectRoot)) {
      return const [
        DoctorCheck.warning(
          'Project',
          'No Package.swift, .xcodeproj, or .xcworkspace in the current '
              'directory.',
        ),
      ];
    }

    final SwiftProject project;
    try {
      project = SwiftProjectDiscovery(fs, paths).discover(projectRoot);
    } on Object catch (error) {
      return [DoctorCheck.failure('Project', '$error')];
    }

    final checks = <DoctorCheck>[
      DoctorCheck.success('Project', switch (project.kind) {
        SwiftProjectKind.swiftPackage =>
          'SwiftPM package (${paths.basename(project.containerPath)})',
        SwiftProjectKind.xcodeProject =>
          'Xcode project (${paths.basename(project.containerPath)})',
        SwiftProjectKind.xcodeWorkspace =>
          'Xcode workspace (${paths.basename(project.containerPath)})',
      }, path: project.containerPath),
    ];

    if (project.kind == SwiftProjectKind.swiftPackage) {
      if (project.product case final product?) {
        checks.add(DoctorCheck.success('Product', product));
      } else if ((project.manifestInfo?.products.length ?? 0) > 1) {
        final names = project.manifestInfo!.products
            .map((p) => p.name)
            .join(', ');
        checks.add(
          DoctorCheck.warning(
            'Product',
            'Multiple products declared ($names); pass --product or set '
                'swift.product in xcross_project.yaml.',
          ),
        );
      } else {
        checks.add(
          const DoctorCheck.failure(
            'Product',
            'No library or executable product found in Package.swift.',
          ),
        );
      }
    } else {
      if (project.scheme != null && project.product != null) {
        checks.add(
          DoctorCheck.success(
            'Target',
            'Scheme ${project.scheme}, product ${project.product}',
          ),
        );
      } else if (project.scheme case final scheme?) {
        checks.add(DoctorCheck.success('Scheme', scheme));
      } else if (project.product case final product?) {
        checks.add(DoctorCheck.success('Product', product));
      }
    }

    checks.add(
      DoctorCheck.success(
        'Deployment target',
        project.iosDeploymentTarget == null
            ? 'Default (iOS 16.0)'
            : 'iOS ${project.iosDeploymentTarget}',
      ),
    );

    if (project.projectConfigPath case final configPath?) {
      checks.add(
        DoctorCheck.success(
          'xcross_project.yaml',
          project.bundleId == null
              ? 'Configured (swift:)'
              : 'Configured (${project.bundleId})',
          path: configPath,
        ),
      );
    } else {
      checks.add(
        const DoctorCheck.success(
          'xcross_project.yaml',
          'No swift section (optional)',
        ),
      );
    }

    if (project.kind == SwiftProjectKind.swiftPackage) {
      checks.add(_swiftPackageImports(project));
      return checks;
    }

    final loaded = _loadXcodeProjectsForDoctor(project);
    checks.addAll(loaded.warnings);
    if (loaded.projects.isEmpty) {
      checks.add(
        DoctorCheck.failure(
          'Xcode project',
          'No readable .xcodeproj found at ${project.containerPath}.',
        ),
      );
      return checks;
    }

    checks.addAll(_xcodeUnsupportedFeatureChecks(loaded.projects));
    checks.add(_xcodeSwiftImports(project, loaded.projects));
    return checks;
  }

  ({Map<String, PbxProject> projects, List<DoctorCheck> warnings})
  _loadXcodeProjectsForDoctor(SwiftProject project) {
    final fs = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    final reader = PbxProjectReader(fs, paths);
    final projects = <String, PbxProject>{};
    final warnings = <DoctorCheck>[];

    if (project.kind == SwiftProjectKind.xcodeWorkspace) {
      final ws = XcworkspaceReader(fs, paths).tryRead(project.containerPath);
      if (ws != null) {
        for (final unsupported in ws.unsupportedItems) {
          warnings.add(DoctorCheck.warning('Workspace', unsupported.message));
        }
        for (final projPath in ws.xcodeprojPaths) {
          final parsed = reader.parseFile(
            paths.join(projPath, 'project.pbxproj'),
          );
          if (parsed != null) {
            projects[paths.normalize(projPath)] = parsed;
          }
        }
      }
    } else {
      final parsed = reader.parseFile(
        paths.join(project.containerPath, 'project.pbxproj'),
      );
      if (parsed != null) {
        projects[paths.normalize(project.containerPath)] = parsed;
      }
    }
    return (projects: projects, warnings: warnings);
  }

  List<DoctorCheck> _xcodeUnsupportedFeatureChecks(
    Map<String, PbxProject> projectsByPath,
  ) {
    final fs = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    final metalFiles = <String>{};
    final coreDataModels = <String>{};
    final scriptPhases = <String>{};

    for (final pbx in projectsByPath.values) {
      for (final target in pbx.allNativeTargets) {
        final type = pbx.productTypeOf(target);
        if (type == PbxProductType.unitTest || type == PbxProductType.uiTest) {
          continue;
        }
        final targetName = target.string('name') ?? 'Target';
        for (final script in pbx.shellScriptPhasesForTarget(target.id)) {
          final phaseName = script.name ?? 'Run Script';
          scriptPhases.add('$targetName:$phaseName');
        }
        final targetInputs = <String>{
          ...pbx.buildPhaseFiles(target, 'PBXSourcesBuildPhase', paths: paths),
          ...pbx.buildPhaseFiles(
            target,
            'PBXResourcesBuildPhase',
            paths: paths,
          ),
          ...pbx.synchronizedFiles(target, fileSystem: fs, paths: paths),
        };
        for (final path in targetInputs) {
          switch (paths.extension(path).toLowerCase()) {
            case '.metal':
              metalFiles.add(paths.basename(path));
            case '.xcdatamodeld' || '.xcdatamodel' || '.xcmappingmodel':
              coreDataModels.add(paths.basename(path));
          }
        }
      }
    }

    return [
      if (metalFiles.isNotEmpty)
        DoctorCheck.warning(
          'Metal shaders',
          'Found ${(metalFiles.toList()..sort()).join(', ')}: compiling '
              '.metal shaders requires Apple Xcode Metal tools and will be '
              'skipped.',
        ),
      if (coreDataModels.isNotEmpty)
        DoctorCheck.warning(
          'Core Data models',
          'Found ${(coreDataModels.toList()..sort()).join(', ')}: compiling '
              'Core Data models requires Apple momc and will be skipped.',
        ),
      if (scriptPhases.isNotEmpty)
        DoctorCheck.warning(
          'Run script phases',
          'Found ${(scriptPhases.toList()..sort()).join(', ')}: custom Xcode '
              'shell script build phases are not executed automatically.',
        ),
    ];
  }

  DoctorCheck _swiftPackageImports(SwiftProject project) {
    final swiftFiles = _collectSwiftPmSources(project);
    final imports = _scanSwiftImportsFromFiles(swiftFiles);

    final extraModules = <String>{};
    final manifest = project.manifestInfo;
    if (manifest != null) {
      for (final target in manifest.targets) {
        if (target.type == SwiftPmTargetType.test ||
            target.type == SwiftPmTargetType.macro ||
            target.type == SwiftPmTargetType.plugin) {
          continue;
        }
        extraModules.add(SwiftBuildHelpers.sanitizeModuleName(target.name));
        for (final dep in target.dependencies) {
          extraModules.add(dep.name);
        }
      }
      for (final product in manifest.products) {
        extraModules.add(product.name);
      }
    }

    final pkgResolution = _resolveSwiftPmPackageModules(project);
    extraModules.addAll(pkgResolution.modules);

    return _evaluateSwiftImports(
      projectRoot: project.root,
      imports: imports,
      extraModules: extraModules,
      hasPackages: pkgResolution.hasPackages,
      packagesKnown: pkgResolution.complete,
    );
  }

  DoctorCheck _xcodeSwiftImports(
    SwiftProject project,
    Map<String, PbxProject> projectsByPath,
  ) {
    final fs = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    final swiftFiles = <String>{};
    final extraModules = <String>{};
    final packageProducts = <SwiftPackageProductDependency>[];
    final packagesByIdentity = <String, SwiftPackageReference>{};

    for (final pbx in projectsByPath.values) {
      for (final target in pbx.allNativeTargets) {
        final type = pbx.productTypeOf(target);
        if (type == PbxProductType.unitTest || type == PbxProductType.uiTest) {
          continue;
        }
        final settings = pbx.buildSettings(target);
        final rawModule = settings['PRODUCT_MODULE_NAME'];
        final productName =
            target.string('productName') ?? target.string('name');
        if (rawModule is String &&
            rawModule.trim().isNotEmpty &&
            !rawModule.contains(r'$')) {
          extraModules.add(rawModule.trim());
        } else if (productName != null && productName.trim().isNotEmpty) {
          extraModules.add(SwiftBuildHelpers.sanitizeModuleName(productName));
        }

        for (final src in pbx.sourcesForTarget(
          target.id,
          fileSystem: fs,
          paths: paths,
        )) {
          if (paths.extension(src).toLowerCase() == '.swift') {
            swiftFiles.add(src);
          }
        }
        for (final fw in pbx.frameworksForTarget(target.id, paths: paths)) {
          switch (fw.kind) {
            case PbxFrameworkKind.framework ||
                PbxFrameworkKind.xcframework ||
                PbxFrameworkKind.projectTarget ||
                PbxFrameworkKind.crossProjectTarget ||
                PbxFrameworkKind.swiftPackageProduct:
              extraModules.add(fw.linkName);
            case PbxFrameworkKind.systemFramework ||
                PbxFrameworkKind.systemLibrary ||
                PbxFrameworkKind.staticLibrary ||
                PbxFrameworkKind.dynamicLibrary ||
                PbxFrameworkKind.other:
              break;
          }
        }
        for (final dep in pbx.swiftPackageProductDependencies(
          target.id,
          paths: paths,
        )) {
          if (dep.isPlugin) continue;
          extraModules.add(dep.productName);
          if (dep.remotePackage case final remote?) {
            final pkg = RemoteSwiftPackage(
              url: remote.repositoryUrl,
              requirement: BranchRequirement(
                remote.requirement['branch'] ?? 'main',
              ),
            );
            packagesByIdentity.putIfAbsent(pkg.identity, () => pkg);
            packageProducts.add(
              SwiftPackageProductDependency(
                productName: dep.productName,
                package: pkg,
              ),
            );
          } else if (dep.localPackage case final local?) {
            final pkg = LocalSwiftPackage(local.resolvedPath);
            packagesByIdentity.putIfAbsent(pkg.identity, () => pkg);
            packageProducts.add(
              SwiftPackageProductDependency(
                productName: dep.productName,
                package: pkg,
              ),
            );
          }
        }
      }
    }

    final declared = HostSwiftPackages(
      packages: packagesByIdentity.values.toList(),
      products: packageProducts,
      packageResolvedPath: null,
      xcodeprojPath: projectsByPath.keys.first,
    );
    final known = declaredPackageModules(
      declared,
      fs,
      scratchDir: declared.isEmpty
          ? null
          : _swiftPmScratchForRoot(project.root),
    );
    extraModules.addAll(known.modules);

    return _evaluateSwiftImports(
      projectRoot: project.root,
      imports: _scanSwiftImportsFromFiles(swiftFiles.toList()..sort()),
      extraModules: extraModules,
      hasPackages: !declared.isEmpty,
      packagesKnown: known.complete,
    );
  }

  List<String> _collectSwiftPmSources(SwiftProject project) {
    final fs = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    final packageRoot = paths.dirname(project.containerPath);
    final dirs = <String>[];
    final manifest = project.manifestInfo;
    if (manifest != null && manifest.targets.isNotEmpty) {
      for (final target in manifest.targets) {
        if (target.type != SwiftPmTargetType.regular &&
            target.type != SwiftPmTargetType.executable) {
          continue;
        }
        final dir = target.path != null
            ? paths.joinAll([
                packageRoot,
                ...SwiftBuildHelpers.splitMixedPath(target.path!),
              ])
            : paths.join(packageRoot, 'Sources', target.name);
        if (fs.directory(dir).existsSync()) dirs.add(dir);
      }
    }
    if (dirs.isEmpty) {
      final defaultSources = paths.join(packageRoot, 'Sources');
      if (fs.directory(defaultSources).existsSync()) {
        dirs.add(defaultSources);
      }
    }

    final files = <String>{};
    for (final root in dirs) {
      _walkSwiftFiles(paths.normalize(root), files);
    }
    return files.toList()..sort();
  }

  void _walkSwiftFiles(String logicalDir, Set<String> out) {
    final fs = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    final List<FileSystemEntity> entries;
    try {
      entries = fs.directory(logicalDir).listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final entry in entries) {
      final name = paths.basename(entry.path);
      final childPath = paths.normalize(paths.join(logicalDir, name));
      if (entry is Directory) {
        if (name.startsWith('.') ||
            name == 'build' ||
            name == 'DerivedData' ||
            name.endsWith('Tests')) {
          continue;
        }
        _walkSwiftFiles(childPath, out);
      } else if (entry is File &&
          paths.extension(name).toLowerCase() == '.swift') {
        out.add(childPath);
      }
    }
  }

  ({Set<String> modules, bool hasPackages, bool complete})
  _resolveSwiftPmPackageModules(SwiftProject project) {
    final fs = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    final packageRoot = paths.dirname(project.containerPath);
    final manifestText = fs.file(project.containerPath).readAsStringSync();
    final urlDepPattern = RegExp(r'\.package\s*\([^)]*?\burl\s*:\s*"([^"]+)"');
    final pathDepPattern = RegExp(
      r'\.package\s*\([^)]*?\bpath\s*:\s*"([^"]+)"',
    );

    final modules = <String>{};
    final required = <String>{};
    final visited = <String>{};

    void readLocal(String dir) {
      final norm = paths.normalize(dir);
      if (!visited.add(norm)) return;
      final manifestFile = fs.file(paths.join(norm, 'Package.swift'));
      if (!manifestFile.existsSync()) return;
      final String text;
      try {
        text = manifestFile.readAsStringSync();
      } on FileSystemException {
        return;
      }
      modules.addAll(declaredLibraryProducts(text));
      modules.addAll(declaredPackageTargets(text));
      for (final m in urlDepPattern.allMatches(text)) {
        required.add(swiftPackageIdentityForUrl(m.group(1)!));
      }
      for (final m in pathDepPattern.allMatches(text)) {
        final rawPath = m.group(1)!;
        final resolved = paths.isAbsolute(rawPath)
            ? rawPath
            : paths.joinAll([
                norm,
                ...SwiftBuildHelpers.splitMixedPath(rawPath),
              ]);
        readLocal(resolved);
      }
    }

    var hasPackages = false;
    for (final m in urlDepPattern.allMatches(manifestText)) {
      hasPackages = true;
      required.add(swiftPackageIdentityForUrl(m.group(1)!));
    }
    for (final m in pathDepPattern.allMatches(manifestText)) {
      hasPackages = true;
      final rawPath = m.group(1)!;
      final resolved = paths.isAbsolute(rawPath)
          ? rawPath
          : paths.joinAll([
              packageRoot,
              ...SwiftBuildHelpers.splitMixedPath(rawPath),
            ]);
      readLocal(resolved);
    }

    if (required.isEmpty) {
      return (modules: modules, hasPackages: hasPackages, complete: true);
    }

    final scratchDir = _swiftPmScratchForRoot(project.root);
    if (scratchDir == null) {
      return (modules: modules, hasPackages: true, complete: false);
    }
    final stateFile = fs.file(paths.join(scratchDir, 'workspace-state.json'));
    if (!stateFile.existsSync()) {
      return (modules: modules, hasPackages: true, complete: false);
    }
    final Map<String, String> locations;
    try {
      locations = parseSwiftPmPackageLocations(
        stateFile.readAsStringSync(),
        scratchDir,
        paths,
      );
    } on FileSystemException {
      return (modules: modules, hasPackages: true, complete: false);
    }

    var complete = required.every(locations.values.contains);
    for (final MapEntry(key: dir, value: identity) in locations.entries) {
      final checkoutManifest = fs.file(paths.join(dir, 'Package.swift'));
      if (!checkoutManifest.existsSync()) {
        complete = false;
        continue;
      }
      try {
        final text = checkoutManifest.readAsStringSync();
        modules.addAll(declaredLibraryProducts(text));
        modules.addAll(declaredPackageTargets(text));
        required.remove(identity);
      } on FileSystemException {
        complete = false;
      }
    }
    return (
      modules: modules,
      hasPackages: true,
      complete: complete && required.isEmpty,
    );
  }

  List<SwiftImport> _scanSwiftImportsFromFiles(List<String> files) {
    final fs = runtime.host.fileSystem;
    final imports = <SwiftImport>[];
    for (final filePath in files) {
      final file = fs.file(filePath);
      if (!file.existsSync()) continue;
      try {
        imports.addAll(
          scanSwiftImports(file.readAsStringSync(), path: filePath),
        );
      } on FileSystemException {
        continue;
      }
    }
    return imports;
  }

  DoctorCheck _evaluateSwiftImports({
    required String projectRoot,
    required List<SwiftImport> imports,
    required Set<String> extraModules,
    required bool hasPackages,
    required bool packagesKnown,
  }) {
    const name = 'Swift imports';
    final paths = runtime.host.paths.context;
    final repository = environment.repository;
    final platform = environment.buildPlatform;
    final String sdkPath;
    final String bundle;
    try {
      final sdk = repository.current();
      if (sdk == null) throw StateError('Darwin SDK is not installed.');
      sdkPath = repository.iosSdk(sdk, target: platform);
      bundle = sdk.swiftSdkPath;
    } on Object {
      return const DoctorCheck.warning(
        name,
        'Not checked: the Darwin SDK is not installed '
        '(see the Darwin SDK row).',
      );
    }

    final requiredModules = {
      for (final imp in imports)
        if (!imp.conditional) imp.module,
    };
    final int fromSdk;
    final List<String> missingModules;
    final Map<String, String> implementationDetailOf;
    try {
      final sdkIndex = SwiftModuleIndex.scan(
        files: runtime.host.fileSystem,
        sdkPath: sdkPath,
        resourceDir: swiftResourceDir(bundle),
        platformSdkName: platform.sdkName,
      );
      fromSdk = requiredModules.where(sdkIndex.contains).length;
      final index = SwiftModuleIndex.scan(
        files: runtime.host.fileSystem,
        sdkPath: sdkPath,
        resourceDir: swiftResourceDir(bundle),
        platformSdkName: platform.sdkName,
        extraModules: extraModules,
      );
      missingModules = index.missing(requiredModules);
      implementationDetailOf = index.implementationDetailOf;
    } on Object catch (error) {
      return DoctorCheck.warning(
        name,
        'Not checked: could not read the SDK ($error).',
      );
    }

    if (missingModules.isEmpty) {
      final count = requiredModules.length;
      final fromPackages = count - fromSdk;
      String modulesLabel(int n) => n == 1 ? '1 module' : '$n modules';
      return DoctorCheck.success(
        name,
        count == 0
            ? 'No unconditional imports to check'
            : fromPackages > 0
            ? '${modulesLabel(count)} resolve: $fromSdk from the Darwin SDK, '
                  '$fromPackages from Swift packages/targets'
            : count == 1
            ? '1 module resolves against the Darwin SDK'
            : '$count modules resolve against the Darwin SDK',
      );
    }

    final formatted = <String>[
      for (final module in missingModules)
        _formatMissingSwiftImport(
          projectRoot: projectRoot,
          module: module,
          firstUse: imports.firstWhere(
            (i) => !i.conditional && i.module == module,
          ),
          publicModule: implementationDetailOf[module],
          paths: paths,
        ),
    ];

    if (!packagesKnown) {
      return DoctorCheck.warning(
        name,
        'Checked when `xcross swift build` builds the Swift packages '
        '(not known before they are fetched):\n${formatted.join('\n')}',
      );
    }
    return DoctorCheck.failure(
      name,
      '${hasPackages ? 'Not provided by the Darwin SDK or the Swift packages' : 'Not provided by the Darwin SDK'}:\n'
      '${formatted.join('\n')}',
    );
  }

  static String _formatMissingSwiftImport({
    required String projectRoot,
    required String module,
    required SwiftImport firstUse,
    required String? publicModule,
    required p.Context paths,
  }) {
    final relPath = paths.isWithin(projectRoot, firstUse.path)
        ? paths.relative(firstUse.path, from: projectRoot)
        : firstUse.path;
    final hint = publicModule == null
        ? ''
        : ': implementation detail of $publicModule, '
              'import $publicModule instead';
    return '  - $module (imported at $relPath:${firstUse.line})$hint';
  }

  String? _swiftPmScratchForRoot(String root) {
    try {
      return features.swiftPmBuilder
          .workspaceFor(root, environment: runtime.runner.effectiveEnvironment)
          .scratch;
    } on Object {
      return null;
    }
  }

  Future<DoctorCheck> _composeRequirement(ComposeRequirement requirement) {
    final name = requirement.name;
    if (requirement.problem case final problem?) {
      // `compose build` downloads Kotlin/Native on demand, so its absence
      // only costs time on the first build.
      return Future.value(
        name == ComposeRequirement.kotlinNative
            ? DoctorCheck.warning(
                name,
                'Not installed. The first build downloads it, or run '
                '`xcross compose setup`.',
              )
            : DoctorCheck.failure(name, problem),
      );
    }
    return switch (name) {
      ComposeRequirement.darwinSdk => environment.darwinSdk(),
      ComposeRequirement.ld64Lld => environment.iosLinker(),
      _ => Future.value(
        DoctorCheck.success(name, 'Found', path: requirement.path),
      ),
    };
  }
}
