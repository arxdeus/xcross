// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/build/release_symbol_stripper.dart';
import 'package:xcross/src/shared/cocoapods/pod_assets.dart';
import 'package:xcross/src/shared/cocoapods/pod_build.dart';
import 'package:xcross/src/shared/cocoapods/pod_install.dart';
import 'package:xcross/src/shared/compose/build/compose_app_assembler.dart';
import 'package:xcross/src/shared/compose/build/gradle_klib_builder.dart';
import 'package:xcross/src/shared/compose/build/kotlin_framework_builder.dart';
import 'package:xcross/src/shared/compose/build/objc_runner_builder.dart';
import 'package:xcross/src/shared/compose/build/swift_runner_builder.dart';
import 'package:xcross/src/shared/compose/compose_build_context.dart';
import 'package:xcross/src/shared/compose/models/compose_build_options.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swift/swift_import_check.dart';
import 'package:xcross/src/shared/compose/swift/swift_module_index.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_packages_builder.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_swift_packages_reader.dart';
import 'package:xcross/src/shared/compose/swiftpm/swift_package_model.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_resolver.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';

@internal
typedef ComposeEnsureToolchain<T extends PlatformHostInterface> =
    Future<ComposeToolchain<T>> Function({
      required Map<String, String> environment,
      required String projectRoot,
      required bool allowInstall,
      required bool force,
    });
@internal
typedef ComposeBuildKlib<T extends PlatformHostInterface> =
    Future<GradleKlibResult> Function({
      required KmpProject project,
      required ComposeToolchain<T> toolchain,
    });
@internal
typedef ComposeBuildFramework<T extends PlatformHostInterface> =
    Future<String> Function({
      required KmpProject project,
      required ComposeBuildOptions options,
      required ComposeToolchain<T> toolchain,
      required GradleKlibResult klib,
    });
@internal
typedef ComposeBuildRunner<T extends PlatformHostInterface> =
    Future<String> Function({
      required KmpProject project,
      required String frameworkPath,
      required ComposeToolchain<T> toolchain,
    });
@internal
typedef ComposeBuildSwiftRunner<T extends PlatformHostInterface> =
    Future<String> Function({
      required KmpProject project,
      required String frameworkPath,
      required ComposeToolchain<T> toolchain,
      HostPackageLink? packages,
      String? deploymentTarget,
    });
@internal
typedef ComposeMacroPlugins<T extends PlatformHostInterface> =
    SwiftRunnerMacroPlugins<T>;
@internal
typedef ComposeAssembleApp =
    Future<String> Function({
      required KmpProject project,
      required String runnerPath,
      required String frameworkPath,
      HostPackageLink? packages,
      String? deploymentTarget,
    });
@internal
typedef ComposeReadHostPackages =
    HostSwiftPackages Function(KmpProject project);
@internal
typedef ComposeBuildHostPackages<T extends PlatformHostInterface> =
    Future<HostPackageLink> Function({
      required KmpProject project,
      required HostSwiftPackages packages,
      required ComposeToolchain<T> toolchain,
    });

@internal
final class ComposePacker<T extends PlatformHostInterface> {
  ComposePacker({
    required KmpProject project,
    required ComposeBuildOptions options,
    required ComposeTarget<T> target,
    required ProcessRunner<T> runner,
    required Log log,
    required Downloader downloader,
    required DarwinToolchainResolver<T> tools,
    required DarwinSdkRepository<T> sdkRepository,
    required CommandLineSpiller? commandLineSpiller,
    String? cacheRoot,
    int processorCount = 1,
    ComposeSwiftPmBuilder<T>? swiftPmBuilder,
  }) : this.withSeams(
         swiftPmBuilder: swiftPmBuilder,
         project: project,
         options: options,
         target: target,
         runner: runner,
         log: log,
         downloader: downloader,
         tools: tools,
         sdkRepository: sdkRepository,
         cacheRoot: cacheRoot,
         processorCount: processorCount,
         commandLineSpiller: commandLineSpiller,
       );

  ComposePacker.withSeams({
    required this.project,
    required this.options,
    required ComposeTarget<T> target,
    required ProcessRunner<T> runner,
    required DarwinToolchainResolver<T> tools,
    required DarwinSdkRepository<T> sdkRepository,
    required Log log,
    required Downloader downloader,
    CommandLineSpiller? commandLineSpiller,
    String? cacheRoot,
    int processorCount = 1,
    ComposeEnsureToolchain<T>? ensureToolchain,
    ComposeBuildKlib<T>? buildKlib,
    ComposeBuildFramework<T>? buildFramework,
    ComposeBuildRunner<T>? buildObjcRunner,
    ComposeBuildSwiftRunner<T>? buildSwiftRunner,
    ComposeAssembleApp? assembleApp,
    ComposeSwiftPmBuilder<T>? swiftPmBuilder,
    ComposeReadHostPackages? readHostPackages,
    ComposeBuildHostPackages<T>? buildHostPackages,
    ComposeMacroPlugins<T>? macroPlugins,
  }) : context = ComposeBuildContext(
         target: target,
         runner: runner,
         tools: tools,
         sdkRepository: sdkRepository,
         log: log,
         downloader: downloader,
         cacheRoot: cacheRoot,
         processorCount: processorCount,
         commandLineSpiller: commandLineSpiller,
       ),
       _ensureToolchain = ensureToolchain,
       _buildKlib = buildKlib,
       _buildFramework = buildFramework,
       _buildObjcRunner = buildObjcRunner,
       _buildSwiftRunner = buildSwiftRunner,
       _assembleApp = assembleApp,
       _swiftPmBuilder = swiftPmBuilder,
       _readHostPackages = readHostPackages,
       _buildHostPackages = buildHostPackages,
       _macroPlugins = macroPlugins;

  final KmpProject project;
  final ComposeBuildOptions options;
  final ComposeBuildContext<T> context;
  ComposeTarget<T> get target => context.target;
  ProcessRunner<T> get runner => context.runner;
  DarwinToolchainResolver<T> get tools => context.tools;
  DarwinSdkRepository<T> get sdkRepository => context.sdkRepository;
  Log get log => context.log;
  int get processorCount => context.processorCount;
  Downloader get downloader => context.downloader;
  String? get _cacheRoot => context.cacheRoot;
  final ComposeEnsureToolchain<T>? _ensureToolchain;
  final ComposeBuildKlib<T>? _buildKlib;
  final ComposeBuildFramework<T>? _buildFramework;
  final ComposeBuildRunner<T>? _buildObjcRunner;
  final ComposeBuildSwiftRunner<T>? _buildSwiftRunner;
  final ComposeAssembleApp? _assembleApp;
  final ComposeSwiftPmBuilder<T>? _swiftPmBuilder;
  final ComposeReadHostPackages? _readHostPackages;
  final ComposeBuildHostPackages<T>? _buildHostPackages;
  final ComposeMacroPlugins<T>? _macroPlugins;

  Future<PackResult> pack() async {
    target.validateOutput(ipa: options.ipa);
    final toolchain = await _resolveToolchain();
    HostPackageLink? packages;
    HostSwiftPackages? podHost;
    String? deploymentTarget;
    if (project.entryKind == KmpEntryKind.swiftApp) {
      final installed = await installPods(
        runner: runner,
        directory: project.iosAppPath,
      );
      final declared = readHostPackages();
      // The xcodeproj's IPHONEOS_DEPLOYMENT_TARGET holds without any package:
      // the SwiftUI host may call APIs newer than the Compose minimum.
      deploymentTarget = hostPackagesDeploymentTarget(declared);
      // A pod can supply imports unknown until its native target is built.
      if (installed) {
        podHost = declared;
      } else {
        checkSwiftImports(toolchain, declared: declared);
      }
      if (!declared.isEmpty) {
        packages = await _buildPackages(toolchain, declared);
        if (!installed) checkBuiltSwiftImports(toolchain, declared, packages);
      }
    }
    final klib = await log.logStep(
      'Compiling Kotlin sources',
      () => (_buildKlib ?? GradleKlibBuilder(runner).build)(
        project: project,
        toolchain: toolchain,
      ),
    );
    final frameworkPath = await _compileFramework(toolchain, klib);
    if (project.entryKind == KmpEntryKind.frameworkOnly) {
      return PackResult(
        outputPath: frameworkPath,
        bundleId: project.bundleId,
        kind: PackOutputKind.framework,
        projectRoot: project.root,
      );
    }
    if (podHost != null) {
      final linked = await log.logStep(
        'Building CocoaPods',
        () => _buildPods(toolchain, frameworkPath, podHost!, packages),
      );
      checkBuiltSwiftImports(toolchain, podHost, linked);
      packages = linked;
    }
    final appPath = await _buildApp(
      toolchain,
      frameworkPath,
      packages,
      deploymentTarget,
    );
    return PackResult(
      outputPath: appPath,
      bundleId: project.bundleId,
      projectRoot: project.root,
    );
  }

  Future<HostPackageLink> _buildPods(
    ComposeToolchain<T> toolchain,
    String frameworkPath,
    HostSwiftPackages declared,
    HostPackageLink? swiftPm,
  ) async {
    final directory = project.iosAppPath;
    final config = project.iosConfig;
    final appTarget = config?.buildSettings['TARGET_NAME'] ?? project.appName;
    final configuration =
        config?.configuration ??
        (options.configuration == ComposeConfiguration.release
            ? 'Release'
            : 'Debug');
    final minimumOs =
        swiftPm?.deploymentTarget ?? hostPackagesDeploymentTarget(declared);
    final pods = await buildPods(
      platform: target.swiftAppTarget,
      runner: runner,
      compiler: NativeTargetCompiler<T>(
        runner: runner,
        toolchain: toolchain.toNativeToolchain(
          commandLineSpiller: context.commandLineSpiller,
          llvmAr:
              await tools.locateLlvmTool('llvm-ar') ?? await runner.which('ar'),
        ),
      ),
      directory: directory,
      appTarget: appTarget,
      configuration: configuration,
      minimumOs: minimumOs,
      output: p.join(
        target.runnerDirectory(project.root, 'swift'),
        'Pods',
        options.configuration.name,
      ),
      frameworkSearchPaths: [
        p.dirname(frameworkPath),
        ...?swiftPm?.frameworkSearchPaths,
      ],
      macroArgs: await macroPlugins(toolchain),
    );
    final assets = podAssets(
      fileSystem: runner.host.fileSystem,
      directory: directory,
      appTarget: appTarget,
      configuration: configuration,
      minimumOs: minimumOs,
    );
    return HostPackageLink.withPods(
      swiftPm: swiftPm,
      pods: pods,
      assets: assets,
      deploymentTarget: minimumOs,
    );
  }

  /// The Swift packages the app targets of the iOS app's `*.xcodeproj` link.
  HostSwiftPackages readHostPackages() {
    final declared =
        _readHostPackages?.call(project) ??
        readHostSwiftPackages(
          files: runner.host.fileSystem,
          paths: p.context,
          iosAppDir: project.iosAppPath,
        );
    // The reader takes the maximum across configurations. Once Xcode settings
    // are resolved, use only the active configuration, even when it leaves
    // the target unset. SwiftPM, pods and the host must agree on this value.
    final config = project.iosConfig;
    if (config == null) return declared;
    return HostSwiftPackages(
      packages: declared.packages,
      products: declared.products,
      packageResolvedPath: declared.packageResolvedPath,
      xcodeprojPath: declared.xcodeprojPath,
      deploymentTarget: config.buildSettings['IPHONEOS_DEPLOYMENT_TARGET']
          ?.trim(),
    );
  }

  /// Fails fast, before the network and the slow Kotlin compile, when the
  /// Swift sources import a module that neither the Darwin SDK nor the
  /// [declared] Swift packages can provide. That is only decided here when
  /// the modules of every package are known without building (no packages,
  /// only local ones, or an earlier build already resolved them all).
  /// Otherwise an unknown import may come from a package not fetched yet
  /// (product `FirebaseAnalytics` brings `FirebaseCore`), so it is left to
  /// [checkBuiltSwiftImports], which still runs before Kotlin.
  void checkSwiftImports(
    ComposeToolchain<T> toolchain, {
    HostSwiftPackages declared = HostSwiftPackages.empty,
  }) {
    final known = declaredPackageModules(
      declared,
      runner.host.fileSystem,
      scratchDir: declared.isEmpty ? null : _scratchDir(),
    );
    final missing = unresolvedSwiftImports(
      project,
      _sdkIndex(toolchain, known.modules),
    );
    if (missing.isEmpty) return;
    if (!known.complete) {
      log.logTrace(
        'Swift imports not known before building the Swift packages, '
        'checked after the build: '
        '${missing.map((m) => m.module).toSet().join(', ')}',
      );
      return;
    }
    throw _unresolvedError(toolchain, declared, missing);
  }

  /// After the packages are built, checks every import against the modules
  /// the build actually produced, including any pods built against the Kotlin framework.
  void checkBuiltSwiftImports(
    ComposeToolchain<T> toolchain,
    HostSwiftPackages declared,
    HostPackageLink packages,
  ) {
    final missing = unresolvedSwiftImports(
      project,
      _sdkIndex(toolchain, packages.modules),
    );
    if (missing.isEmpty) return;
    throw _unresolvedError(toolchain, declared, missing);
  }

  String? _scratchDir() {
    final builder = _swiftPmBuilder;
    if (builder == null) return null;
    final workspace = builder().workspaceFor(
      project.root,
      environment: runner.effectiveEnvironment,
    );
    return workspace.scratch;
  }

  SwiftModuleIndex _sdkIndex(
    ComposeToolchain<T> toolchain,
    Set<String> packageModules,
  ) => swiftModuleIndexFor(
    files: runner.host.fileSystem,
    sdkPath: toolchain.darwinSdkPath,
    darwinSdkBundle: toolchain.darwinSdkBundle,
    platformSdkName: toolchain.target.buildPlatform.sdkName,
    baseName: project.baseName,
    extraModules: packageModules,
  );

  XcrossError _unresolvedError(
    ComposeToolchain<T> toolchain,
    HostSwiftPackages declared,
    List<UnresolvedSwiftImport> missing,
  ) {
    final lines = formatUnresolvedSwiftImports(project, missing);
    final xcodeproj = declared.xcodeprojPath;
    final relativeProject = xcodeproj == null
        ? null
        : p.isWithin(project.root, xcodeproj)
        ? p.relative(xcodeproj, from: project.root)
        : xcodeproj;
    final iosApp = project.iosAppRelativePath;
    final sources = declared.isEmpty
        ? 'The Darwin SDK at ${toolchain.darwinSdkPath} does not contain '
              'them, and ${relativeProject == null ? 'no Xcode project in '
                        '$iosApp/ declares Swift packages' : '$relativeProject declares no Swift packages'}. '
              'xcross builds the Swift packages the app target of '
              '$iosApp/*.xcodeproj depends on; add the package '
              'there.'
        : 'Neither the Darwin SDK at ${toolchain.darwinSdkPath} nor the Swift '
              'packages of $relativeProject provide them. Add the package to '
              'the app target in Xcode.';
    return XcrossError(
      'Swift sources import modules that the Darwin SDK and declared '
      'dependencies do not provide:\n'
      '${lines.join('\n')}\n'
      '$sources You can also declare pods in $iosApp/Podfile. Wrap optional imports in '
      '`#if canImport(Module)`, or build just the framework with '
      '`xcross compose build --framework`.',
    );
  }

  Future<HostPackageLink> _buildPackages(
    ComposeToolchain<T> toolchain,
    HostSwiftPackages declared,
  ) {
    final count = declared.packages.length;
    return log.logStep(
      'Building Swift packages ($count package${count == 1 ? '' : 's'})',
      () {
        final build = _buildHostPackages;
        if (build != null) {
          return build(
            project: project,
            packages: declared,
            toolchain: toolchain,
          );
        }
        final builder = _swiftPmBuilder;
        if (builder == null) {
          throw StateError(
            'Swift packages need the SwiftPM engine, which this target does '
            'not provide.',
          );
        }
        final swiftPm = builder();
        return HostPackagesBuilder(
          builder: swiftPm,
          files: runner.host.fileSystem,
          log: log,
          moduleWarmup: swiftPm.engine.hostPolicy.warmsImplicitModules,
        ).build(
          projectRoot: project.root,
          packages: declared,
          platform: toolchain.target.buildPlatform,
          environment: runner.effectiveEnvironment,
        );
      },
    );
  }

  /// `swiftc` arguments that route Apple-only macro modules (SwiftUI's
  /// `@State`, `#Preview`) to the OpenAppleMacros server, through the same
  /// SwiftPM engine the host packages build with. Without that engine (a
  /// target that provides none) the Runner compiles without them.
  Future<List<String>> macroPlugins(ComposeToolchain<T> toolchain) =>
      (_macroPlugins ?? _swiftPmMacroPlugins)(toolchain);

  Future<List<String>> _swiftPmMacroPlugins(
    ComposeToolchain<T> toolchain,
  ) async {
    final builder = _swiftPmBuilder;
    if (builder == null) return const [];
    final server = await builder().macroServer(
      projectRoot: project.root,
      swiftc: toolchain.swiftc,
      sdkPath: toolchain.darwinSdkPath,
      environment: runner.effectiveEnvironment,
    );
    return server.swiftcArguments;
  }

  Future<ComposeToolchain<T>> _resolveToolchain() async {
    final resolver = ComposeToolchainResolver(
      target,
      runner: runner,
      log: log,
      downloader: downloader,
      tools: tools,
      sdkRepository: sdkRepository,
      cacheRoot: _cacheRoot,
    );
    final toolchain = await log.logStep(
      'Resolving toolchain',
      () => (_ensureToolchain ?? resolver.ensure)(
        environment: runner.effectiveEnvironment,
        projectRoot: project.root,
        allowInstall: true,
        force: false,
      ),
    );
    if (!identical(toolchain.target, target)) {
      throw StateError(
        'Resolved Compose toolchain must retain its build target.',
      );
    }
    return toolchain;
  }

  Future<String> _compileFramework(
    ComposeToolchain<T> toolchain,
    GradleKlibResult klib,
  ) async {
    final frameworkPath = await log.logStep(
      'Building ${project.baseName}.framework',
      () =>
          (_buildFramework ??
          KotlinFrameworkBuilder(
            runner,
            log: log,
            processorCount: processorCount,
          ).build)(
            project: project,
            options: options,
            toolchain: toolchain,
            klib: klib,
          ),
    );
    return frameworkPath;
  }

  Future<String> _buildApp(
    ComposeToolchain<T> toolchain,
    String frameworkPath,
    HostPackageLink? packages,
    String? deploymentTarget,
  ) async {
    Future<String> buildRunner() {
      switch (project.entryKind) {
        case KmpEntryKind.runnableApp:
          return (_buildObjcRunner ??
              ObjcRunnerBuilder(
                runner,
                commandLineSpiller: context.commandLineSpiller,
              ).build)(
            project: project,
            frameworkPath: frameworkPath,
            toolchain: toolchain,
          );
        case KmpEntryKind.swiftApp:
          final build =
              _buildSwiftRunner ??
              SwiftRunnerBuilder(
                runner,
                commandLineSpiller: context.commandLineSpiller,
                macroPlugins: macroPlugins,
              ).build;
          return build(
            project: project,
            frameworkPath: frameworkPath,
            toolchain: toolchain,
            packages: packages,
            deploymentTarget: deploymentTarget,
          );
        case KmpEntryKind.frameworkOnly:
          throw StateError('unreachable');
      }
    }

    final runnerPath = await log.logStep('Compiling Runner', buildRunner);
    final appPath = await log.logStep(
      'Assembling ${project.appName}.app',
      () =>
          (_assembleApp ??
          ComposeAppAssembler(
            target,
            runner,
            log: log,
            sdkPath: toolchain.darwinSdkPath,
            symbolStripper:
                options.configuration == ComposeConfiguration.release
                ? ReleaseSymbolStripper(runner: runner, toolchain: tools)
                : null,
          ).assemble)(
            project: project,
            runnerPath: runnerPath,
            frameworkPath: frameworkPath,
            packages: packages,
            deploymentTarget: deploymentTarget,
          ),
    );
    return appPath;
  }
}
