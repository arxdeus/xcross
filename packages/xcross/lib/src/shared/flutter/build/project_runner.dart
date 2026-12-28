// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/tbd/tbd_linker_diagnostic.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/asset_catalog/swift_asset_symbols.dart';
import 'package:xcross/src/shared/apple/build/apple_native_helpers.dart';
import 'package:xcross/src/shared/apple/build/apple_native_toolchain.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/flutter/build/build_warnings.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_linkage.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/build/ui_scene_migration.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// Builds the Runner from [ProjectRunnerSources] and returns its path.
@internal
typedef ProjectRunnerCompile =
    Future<String> Function(ProjectRunnerSources sources);

/// Migrates the discovered sources to the UIScene lifecycle, or returns null
/// when there is nothing to migrate.
@internal
typedef ProjectRunnerMigrate =
    Future<UiSceneMigration?> Function(ProjectRunnerSources sources);

/// Runs a compiler or linker command for [ProjectRunnerBuilder].
@internal
typedef ProjectRunnerRunChecked =
    Future<void> Function(
      String executable,
      List<String> arguments, {
      required String label,
    });

@internal
final class ProjectRunner {
  ProjectRunner({
    required this.environmentValue,
    required this.discover,
    required this.compile,
    required this.warnings,
    required this.log,
    this.migrate,
  });

  /// The coordinator for a real build of the project at [projectRoot].
  static ProjectRunner forRuntime<T extends PlatformHostInterface>(
    FlutterBuildRuntime<T> runtime, {
    required String projectRoot,
    required String baseConfiguration,
    required BuildWarnings warnings,
    required ProjectRunnerCompile compile,
    ProjectRunnerMigrate? migrate,
    String? flavor,
  }) => ProjectRunner(
    environmentValue: (name) => runtime.runner.environmentValue(
      runtime.runner.effectiveEnvironment,
      name,
    ),
    discover: () => ProjectRunnerSources.discover(
      projectRoot,
      fileSystem: runtime.host.fileSystem,
      paths: runtime.host.paths.context,
      projects: runtime.projects,
      sdk: runtime.target.buildPlatform.sdkName,
      baseConfiguration: baseConfiguration,
      flavor: flavor,
    ),
    compile: compile,
    migrate: migrate,
    warnings: warnings,
    log: runtime.runner.log,
  );

  final String? Function(String name) environmentValue;
  final ProjectRunnerSources Function() discover;
  final ProjectRunnerCompile compile;

  /// Applies Flutter's UIScene migration. Null skips it.
  final ProjectRunnerMigrate? migrate;
  final BuildWarnings warnings;
  final Log log;

  static const _subject = 'Runner';

  Future<String?> build({bool Function()? usesMainStoryboard}) async {
    final parsed = RunnerMode.parse(
      environmentValue(RunnerMode.environmentKey),
    );
    if (parsed.invalidValue case final invalid?) {
      warnings.warn(
        'build.runner_mode_unknown',
        subject: invalid,
        message:
            '$_subject: Unrecognized ${RunnerMode.environmentKey}="$invalid". '
            "Using the project's Runner.",
        hint: 'Set ${RunnerMode.environmentKey}=shim for the generic runner.',
      );
    }
    if (parsed.mode != RunnerMode.project) {
      return null;
    }
    ProjectRunnerSources sources;
    try {
      sources = discover();
    } on Exception catch (error) {
      log.logTrace('Runner: source discovery failed:\n$error');
      throw FlutterBuildError('Runner: source discovery failed: $error');
    }
    if (sources.isEmpty) {
      _failed('the app target has no Swift or Objective-C sources');
      return null;
    }
    final migration = await migrate?.call(sources);
    if (migration != null) sources = migration.sources;
    if (migration?.isMigrated ?? false) {
      log.logInfo(
        '$_subject: using the UIScene lifecycle, as Flutter migrates this '
        'project. Its files are unchanged. '
        'See https://flutter.dev/to/uiscene-migration',
      );
    }
    log.logStatus(
      'Runner: compiling the project sources '
      '(${sources.swift.length} Swift, ${sources.objc.length} Objective-C)',
    );
    final String runnerPath;
    try {
      runnerPath = await compile(sources);
    } on Exception catch (error) {
      log.logTrace('Runner: full build output:\n$error');
      final errors = firstErrors('$error');
      throw FlutterBuildError(
        'Runner: project compilation failed:\n${errors.join('\n')}',
      );
    }
    if (usesMainStoryboard?.call() ?? false) {
      if (migration != null && !migration.isMigrated) {
        warnings.warn(
          'build.runner_uiscene_migration',
          subject: _subject,
          message:
              '$_subject: The app does not use the UIScene lifecycle, and iOS '
              '27 does not launch such apps built with its SDK. AppDelegate '
              "or Info.plist differs from Flutter's template, so it cannot be "
              'migrated automatically.',
          hint:
              'Follow https://flutter.dev/to/uiscene-migration, or set '
              '`enable-uiscene-migration: false` under `flutter: config:` in '
              'pubspec.yaml to hide this warning.',
        );
      }
      return runnerPath;
    }
    if (sources.registersPluginsAtLaunch && !sources.usesImplicitEngine) {
      warnings.warn(
        'build.runner_legacy_registration',
        subject: _subject,
        message:
            '$_subject: AppDelegate registers plugins with `self` at launch, '
            'before any Flutter engine exists; xcross registers them on the '
            "window scene's engine instead.",
        hint:
            'Adopt FlutterImplicitEngineDelegate '
            '(didInitializeImplicitFlutterEngine) in AppDelegate to migrate '
            'to the UIScene lifecycle.',
      );
    }
    if (sources.sceneDelegateHasCode) {
      warnings.warn(
        'build.runner_scene_delegate_replaced',
        subject: _subject,
        message:
            "$_subject: SceneDelegate has code, but xcross's scene delegate "
            'creates the Flutter window (Main.storyboard cannot be compiled), '
            'so that code does not run.',
        hint:
            'Move app startup logic into AppDelegate '
            '(didFinishLaunchingWithOptions or '
            'didInitializeImplicitFlutterEngine).',
      );
    }
    return runnerPath;
  }

  void _failed(String reason) => warnings.warn(
    'build.runner_project_failed',
    subject: _subject,
    message:
        "$_subject: The app's own Runner sources were not used: $reason. "
        "The app is built with xcross's generic runner, so code in "
        'AppDelegate does not run.',
    hint: 'Fix the Runner source errors and run the build again.',
  );

  /// The compiler's first error lines (or the first lines of [output] when
  /// none is marked `error:`), shortened for display.
  ///
  /// Preserves leading [TbdLinkerDiagnostic] guidance lines when present so
  /// filtering for `error:` never strips the actionable SDK rewrite hint.
  @internal
  static List<String> firstErrors(String output, {int limit = 3}) {
    final sections = output.split(RegExp(r'\r?\n\r?\n'));
    if (sections.length > 1 &&
        TbdLinkerDiagnostic.reportsUnknownArchitecture(output)) {
      final guidance = [
        for (final line in sections.first.split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ];
      final rawLines = [
        for (final line in sections.skip(1).join('\n').split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ];
      final marked = rawLines
          .where((line) => line.contains('error:'))
          .take(1)
          .map(_shortenLine);
      if (guidance.isNotEmpty) return [...guidance, ...marked];
    }
    final lines = [
      for (final line in output.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ];
    final marked = lines.where((line) => line.contains('error:')).toList();
    final shown = marked.isEmpty ? lines : marked;
    return shown.take(limit).map(_shortenLine).toList();
  }

  static String _shortenLine(String line) =>
      line.length > 200 ? '${line.substring(0, 197)}...' : line;
}

/// Compiles and links the project's Runner sources for iOS:
///
/// - Objective-C/C/C++ sources (and xcross's support file) with clang;
/// - with Swift sources: `swiftc` compiles them and links everything, the
///   same toolchain the app-extension builder uses;
/// - Objective-C/C/C++ only: ld64.lld links, like the runner shim.
@internal
final class ProjectRunnerBuilder<T extends PlatformHostInterface> {
  ProjectRunnerBuilder(this.runtime)
    : _runChecked = null,
      _extractSymbols = null,
      _locateStrip = null,
      _locateSwiftc = null,
      _resolveClang = null,
      _resolveLd64Lld = null;

  @visibleForTesting
  ProjectRunnerBuilder.withSeams(
    this.runtime, {
    required ProjectRunnerRunChecked runChecked,
    Future<bool> Function(String, String)? extractSymbols,
    Future<String?> Function()? locateStrip,
    Future<String> Function()? locateSwiftc,
    Future<String> Function(String iosSdk)? resolveClang,
    Future<String> Function()? resolveLd64Lld,
  }) : _runChecked = runChecked,
       _extractSymbols = extractSymbols,
       _locateStrip = locateStrip,
       _locateSwiftc = locateSwiftc,
       _resolveClang = resolveClang,
       _resolveLd64Lld = resolveLd64Lld;

  final FlutterBuildRuntime<T> runtime;
  final ProjectRunnerRunChecked? _runChecked;
  final Future<bool> Function(String, String)? _extractSymbols;
  final Future<String?> Function()? _locateStrip;
  final Future<String> Function()? _locateSwiftc;
  final Future<String> Function(String iosSdk)? _resolveClang;
  final Future<String> Function()? _resolveLd64Lld;

  /// `UISceneDelegateClassName` for an app with a project runner.
  static const sceneDelegateClass = 'RunnerSceneDelegate';

  Future<String> build({
    required ProjectRunnerSources sources,
    required DarwinSdk sdk,
    required String flutterXcframework,
    required String outputDir,
    required IosDeploymentTarget deploymentTarget,
    bool useMainStoryboard = false,
    FlutterBuildMode buildMode = FlutterBuildMode.debug,
    bool generateRunnerSupport = true,
    bool exportSymbols = false,
    List<String> swiftIncludePaths = const [],
    FlutterPodArtifacts? pods,
    String? pluginsLibrary,
    List<String> pluginLinkArguments = const [],
    List<SwiftPmDynamicProduct> pluginProducts = const [],
    String? pluginModulesDir,
    List<String> pluginFrameworkPaths = const [],
    List<String> pluginModuleMapFiles = const [],
    List<String> nativeAssetFrameworks = const [],
  }) async {
    final files = runtime.host.fileSystem;
    final iosSdk = runtime.sdkRepository.iosSdk(
      sdk,
      target: deploymentTarget.platform,
    );
    final flutterSlice = runtime.policy.selectEngineSlice(flutterXcframework);
    final subframeworks = darwinSubframeworksDir(iosSdk);
    final sdkVersion = darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion;
    final isDebug = buildMode == FlutterBuildMode.debug;
    final isRelease = buildMode == FlutterBuildMode.release;
    final pluginFrameworkSearchPaths = {
      for (final framework in pluginFrameworkPaths) p.dirname(framework),
    }.toList();
    final compilerRtIos = darwinCompilerRtLibrary(
      sdk.bundle,
      files: files,
      libraryName: runtime.policy.sanitizerRuntimeLibrary,
    );

    final out = files.directory(outputDir);
    if (out.existsSync()) await out.delete(recursive: true);
    final supportDir = p.join(outputDir, 'support');
    final objectDir = p.join(outputDir, 'obj');
    await files.directory(supportDir).create(recursive: true);
    await files.directory(objectDir).create(recursive: true);
    final supportSourcePath = p.join(supportDir, 'GeneratedRunnerSupport.m');
    if (generateRunnerSupport) {
      await files
          .file(p.join(supportDir, 'GeneratedPluginRegistrant.h'))
          .writeAsString(registrantHeader);
      await files
          .file(supportSourcePath)
          .writeAsString(
            supportSource(
              registration:
                  pods?.registration ??
                  (pluginsLibrary == null
                      ? PluginRegistration.empty
                      : PluginRegistration.swiftPm),
              useMainStoryboard: useMainStoryboard,
            ),
          );
    }
    final includeDirectories = [
      ...sources.headerDirectories,
      if (generateRunnerSupport) supportDir,
    ];
    final hasSwift = sources.swift.isNotEmpty;
    final swiftFiles = [...sources.swift];
    if (hasSwift && sources.assetCatalogs.isNotEmpty) {
      final reader = AssetCatalogReader(files, runtime.host.paths.context);
      final catalog = AssetCatalog.merge(
        sources.assetCatalogs.first,
        sources.assetCatalogs.map((path) => reader.read(path).catalog),
      );
      final symbols = p.join(supportDir, 'GeneratedAssetSymbols.swift');
      await files.file(symbols).writeAsString(swiftAssetSymbols(catalog));
      swiftFiles.add(symbols);
    }
    if (!hasSwift && !sources.hasObjcMainFile) {
      throw FlutterBuildError(
        'error: the Objective-C Runner has no main.m (UIApplicationMain).',
      );
    }

    final clang =
        await (_resolveClang?.call(iosSdk) ??
            runtime.toolchain.resolveDarwinClang(iosSdk));
    final ld64lld =
        await (_resolveLd64Lld?.call() ?? runtime.toolchain.resolveLd64Lld());
    final resourceDir = hasSwift || pods != null
        ? darwinSwiftResourceDir(sdk.bundle)
        : null;
    final clangBuiltins = resourceDir == null
        ? null
        : darwinClangBuiltinsDir(resourceDir, files);
    final swiftc = hasSwift ? await _swiftc() : null;

    final cFiles = <String>[];
    final objcFiles = <String>[];
    final cxxFiles = <String>[];
    final objcxxFiles = <String>[];
    for (final source in [
      ...sources.objc,
      if (generateRunnerSupport) supportSourcePath,
    ]) {
      switch (p.extension(source).toLowerCase()) {
        case '.c':
          cFiles.add(source);
        case '.cc' || '.cpp' || '.cxx':
          cxxFiles.add(source);
        case '.mm':
          objcxxFiles.add(source);
        default:
          objcFiles.add(source);
      }
    }

    final outputPath = p.join(outputDir, 'Runner');
    final nativeToolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      sdkVersion: sdkVersion,
      ld64Lld: ld64lld,
      commandLineSpiller: runtime.commandLineSpiller,
      sdkBundlePath: sdk.swiftSdkPath,
      swiftc: swiftc,
      clang: clang,
      swiftResourceDir: resourceDir,
      clangBuiltinsDir: clangBuiltins,
      compilerRtLibrary: compilerRtIos,
      subframeworksDir: subframeworks,
    );
    final compiler = NativeTargetCompiler<T>(
      runner: runtime.runner,
      toolchain: nativeToolchain,
      runCommand:
          (
            executable,
            arguments, {
            required toolName,
            required label,
            workingDirectory,
          }) => _run(executable, arguments, label: label),
      createError: FlutterBuildError.new,
    );

    final moduleCache = p.join(outputDir, 'module-cache');
    await files.directory(moduleCache).create(recursive: true);

    // Runtime symbol lookups have no static references for the linker to follow.
    final strip = !exportSymbols && (sources.deadCodeStripping ?? !isDebug);
    final staticPlugins =
        pluginsLibrary != null && pluginsLibrary.endsWith('.a');
    final loadObjects = staticPlugins && sources.deadCodeStripping == false;
    final productsByFlag = {
      for (final product in pluginProducts) '-l${product.productName}': product,
    };
    final orderedProducts = <String>{
      for (final promoted in [true, false])
        for (final flag in pluginLinkArguments)
          if (productsByFlag[flag]?.promoted == promoted) flag,
    };
    final orderedLink =
        isRelease &&
        hasSwift &&
        loadObjects &&
        deploymentTarget.linkerPlatform == 'ios' &&
        nativeAssetFrameworks.isEmpty &&
        sources.chainedFixups != true &&
        (sources.chainedFixups == false ||
            pluginLinkArguments.contains('-no_fixup_chains')) &&
        pluginProducts.any((product) => product.promoted) &&
        orderedProducts.length == pluginProducts.length &&
        !pluginLinkArguments.contains('-Xlinker') &&
        !pluginLinkArguments.contains('-l');
    final matchDylibs = isRelease && !orderedLink;
    final orderedInputs = <String>[
      if (orderedLink) ...[
        if (pluginLinkArguments.contains('-lc++') ||
            sources.usesCpp ||
            cxxFiles.isNotEmpty ||
            objcxxFiles.isNotEmpty)
          '-lc++',
        ...orderedProducts,
        '-framework',
        'Foundation',
        '-lobjc',
      ],
    ];
    final flags = <String>[
      if (loadObjects) ...['-force_load', pluginsLibrary],
      if (sources.chainedFixups case final chained?)
        if (chained) '-fixup_chains' else '-no_fixup_chains',
      for (final flag in pluginLinkArguments)
        if (!(orderedLink &&
                (orderedProducts.contains(flag) || flag == '-lc++')) &&
            (hasSwift || flag != '-Xlinker') &&
            (sources.chainedFixups == null || flag != '-no_fixup_chains'))
          flag,
    ];
    await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: sources.moduleName,
        productName: 'Runner',
        moduleName: sources.moduleName,
        productKind: NativeTargetProductKind.application,
        minimumOsVersion: deploymentTarget.version,
        configuration: isDebug
            ? NativeBuildConfiguration.debug
            : NativeBuildConfiguration.release,
        intermediatesDir: outputDir,
        outputBinaryPath: outputPath,
        swiftCompilationMode: isRelease
            ? SwiftCompilationMode.twoStep
            : SwiftCompilationMode.combinedCompileAndLink,
        otherCFlags: [
          if (isRelease) '-g',
          if (!exportSymbols && (sources.privateExtern ?? isRelease))
            '-fvisibility=hidden',
        ],
        otherSwiftFlags: [if (isRelease) '-g'],
        linkerMode: hasSwift
            ? NativeLinkerMode.driver
            : NativeLinkerMode.directLd64Lld,
        useObjectRuntimeAutolinking: isRelease && loadObjects,
        orderedRuntimeInputs: orderedInputs,
        swiftFiles: swiftFiles,
        objcFiles: objcFiles,
        objcxxFiles: objcxxFiles,
        cFiles: cFiles,
        cxxFiles: cxxFiles,
        bridgingHeader: sources.bridgingHeader,
        parseAsLibrary: !sources.hasSwiftMainFile,
        modulesEnabled: pods != null,
        headerSearchPaths: [
          p.join(flutterSlice, 'Flutter.framework', 'Headers'),
          ...includeDirectories,
          ...?pods?.products.headerPaths,
        ],
        frameworkSearchPaths: [
          subframeworks,
          flutterSlice,
          ...pluginFrameworkSearchPaths,
          ...?pods?.products.frameworkPaths,
        ],
        swiftIncludePaths: [
          ?pluginModulesDir,
          ?pods?.products.modulesDir,
          ...swiftIncludePaths,
        ],
        moduleMapFiles: pluginModuleMapFiles,
        preprocessorDefinitions: [if (isDebug) 'DEBUG=1'],
        swiftConditions: [if (isDebug) 'DEBUG'],
        // Xcode autolinks these from the Runner's imports.
        autolinkedFrameworks: orderedLink
            ? const []
            : const ['Flutter', 'UIKit'],
        linkedFrameworks: orderedLink || matchDylibs
            ? const []
            : const ['Foundation'],
        linkedLibraries: hasSwift || matchDylibs
            ? const []
            : const ['objc', 'c'],
        matchAppleDylibList: matchDylibs,
        // Direct ld64 links lack swiftc's search paths for Swift pod objects.
        linkSwiftRuntimePaths: !hasSwift && pods != null,
        neededFrameworks: nativeAssetFrameworks,
        linkerInputPaths: [
          if (!loadObjects) ?pluginsLibrary,
          ?pods?.registrant,
          ...?pods?.products.libraries,
        ],
        otherLdFlags: flags,
        linkObjcFlag:
            pods != null || sources.linkObjc || (staticPlugins && !loadObjects),
        forceLinkCpp: sources.usesCpp,
        deadStrip: strip,
        emitMinimumVersionFlagToClang: true,
        emitExplicitClangLanguage: false,
        emitArchArm64ToClang: false,
        emitFnoObjcArc: false,
        passClangLinkerSysroot: true,
        includeSdkFrameworksDirInSearchPaths: !hasSwift,
        includeSubframeworksDir: false,
        objectsDirOverride: objectDir,
        moduleCacheDirOverride: moduleCache,
        spillDirOverride: p.join(outputDir, 'args'),
      ),
    );

    if (!files.file(outputPath).existsSync()) {
      throw FlutterBuildError('error: the linker did not produce $outputPath');
    }
    if (isRelease) {
      final executable = files.file(outputPath);
      final bytes = await executable.readAsBytes();
      final changed = restoreMovedWeakImports(
        bytes,
        readStub: (name) {
          final stub = files.file(
            p.join(
              iosSdk,
              'usr',
              'lib',
              'swift',
              '${p.posix.basenameWithoutExtension(name)}.tbd',
            ),
          );
          try {
            return stub.readAsStringSync();
          } on FileSystemException {
            return null;
          }
        },
      );
      final reordered = orderedLink && orderFlutterRunnerDylibs(bytes);
      if (changed > 0 || reordered) await executable.writeAsBytes(bytes);
    }
    runtime.runner.makeExecutable(outputPath);
    return outputPath;
  }

  Future<void> extractAndStrip(String binary, String dsym) async {
    await runtime.host.fileSystem
        .directory(dsym)
        .parent
        .create(recursive: true);
    await (_extractSymbols ?? runtime.debugSymbols.extract)(binary, dsym);
    final strip =
        await (_locateStrip?.call() ??
            runtime.toolchain.locateLlvmTool('llvm-strip'));
    if (strip == null) {
      throw FlutterBuildError(
        'Install LLVM to remove build paths from the Release Runner with llvm-strip.',
      );
    }
    await _run(strip, ['-S', binary, '-o', binary], label: 'llvm-strip');
    // Before LLVM 23, llvm-strip can leave a string table iOS 27 refuses to
    // load. The bundle's signature refresher cannot relocate an executable.
    await AppleNativeHelpers.alignMachOFile(
      binary,
      fileSystem: runtime.host.fileSystem,
      log: runtime.runner.log,
    );
  }

  Future<void> _run(
    String executable,
    List<String> arguments, {
    required String label,
  }) => _runChecked != null
      ? _runChecked(executable, arguments, label: label)
      : runtime.runner.runChecked(executable, arguments, label: label);

  Future<String> _swiftc() =>
      _locateSwiftc != null ? _locateSwiftc() : _locateSwiftcOnPath();

  Future<String> _locateSwiftcOnPath() async {
    try {
      return await runtime.runner.locateTool('swiftc');
    } on Object {
      throw FlutterBuildError(
        'error: swiftc not found on PATH; the Swift toolchain is needed to '
        'compile AppDelegate.swift (run `xcross setup`).',
      );
    }
  }

  /// clang arguments for one Objective-C/C/C++ source of the Runner target.
  @visibleForTesting
  static List<String> objcCompileArguments({
    required String sourcePath,
    required String objectPath,
    required String iosSdk,
    required String subframeworks,
    required String flutterSlice,
    required IosDeploymentTarget deploymentTarget,
    required List<String> includeDirectories,
    bool isDebug = false,
    List<String> pluginFrameworkSearchPaths = const [],
    List<String> pluginModuleMapFiles = const [],
  }) {
    final extension = p.extension(sourcePath).toLowerCase();
    final isObjc = extension == '.m' || extension == '.mm';
    final isCxx =
        extension == '.mm' ||
        extension == '.cc' ||
        extension == '.cpp' ||
        extension == '.cxx';
    final toolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      sdkVersion: defaultDarwinSdkVersion,
      ld64Lld: '',
    );
    final request = NativeTargetRequest(
      targetName: 'Runner',
      productName: 'Runner',
      productKind: NativeTargetProductKind.application,
      minimumOsVersion: deploymentTarget.version,
      configuration: NativeBuildConfiguration.unspecified,
      intermediatesDir: p.dirname(objectPath),
      outputBinaryPath: objectPath,
      modulesEnabled: false,
      objcArcEnabled: isObjc,
      headerSearchPaths: [
        p.join(flutterSlice, 'Flutter.framework', 'Headers'),
        ...includeDirectories,
      ],
      frameworkSearchPaths: [
        subframeworks,
        flutterSlice,
        ...pluginFrameworkSearchPaths,
      ],
      moduleMapFiles: pluginModuleMapFiles,
      preprocessorDefinitions: [if (isDebug) 'DEBUG=1'],
      emitMinimumVersionFlagToClang: true,
      emitExplicitClangLanguage: false,
      emitArchArm64ToClang: false,
      emitFnoObjcArc: false,
      includeSubframeworksDir: false,
    );
    return NativeTargetCompiler.buildCUnitCompileArguments(
      toolchain: toolchain,
      request: request,
      sourcePath: sourcePath,
      outputObjPath: objectPath,
      language: isObjc
          ? (isCxx ? 'objective-c++' : 'objective-c')
          : (isCxx ? 'c++' : 'c'),
      useCxx: isCxx,
      objcArc: isObjc,
      moduleCacheDir: '',
      expandedFrameworkDirs: NativeTargetCompiler.allFrameworkSearchDirs(
        request,
        paths: p.context,
      ),
    );
  }

  /// swiftc arguments that compile the Swift sources and link the Runner
  /// executable together with the Objective-C/C/C++ [objects].
  @visibleForTesting
  static List<String> swiftArguments({
    required String iosSdk,
    required String resourceDir,
    required List<String> sources,
    required List<String> objects,
    required String outputPath,
    required IosDeploymentTarget deploymentTarget,
    required String flutterSlice,
    required String moduleCache,
    required String moduleName,
    required String ld64lld,
    required String sdkVersion,
    required List<String> includeDirectories,
    String? subframeworks,
    String? bridgingHeader,
    bool parseAsLibrary = true,
    bool isDebug = false,
    bool linkCpp = false,
    String? clangBuiltins,
    String? compilerRtIos,
    String? pluginsLibrary,
    String? pluginModulesDir,
    List<String> pluginFrameworkSearchPaths = const [],
    List<String> pluginModuleMapFiles = const [],
    List<String> nativeAssetFrameworks = const [],
  }) {
    final toolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      sdkVersion: sdkVersion,
      ld64Lld: ld64lld,
      swiftResourceDir: resourceDir,
      clangBuiltinsDir: clangBuiltins,
      compilerRtLibrary: compilerRtIos,
    );
    final request = NativeTargetRequest(
      targetName: moduleName,
      productName: 'Runner',
      moduleName: moduleName,
      productKind: NativeTargetProductKind.application,
      minimumOsVersion: deploymentTarget.version,
      configuration: NativeBuildConfiguration.unspecified,
      intermediatesDir: p.dirname(outputPath),
      outputBinaryPath: outputPath,
      swiftCompilationMode: SwiftCompilationMode.combinedCompileAndLink,
      swiftFiles: sources,
      bridgingHeader: bridgingHeader,
      parseAsLibrary: parseAsLibrary,
      headerSearchPaths: includeDirectories,
      frameworkSearchPaths: [
        ?subframeworks,
        flutterSlice,
        ...pluginFrameworkSearchPaths,
      ],
      swiftIncludePaths: [?pluginModulesDir],
      moduleMapFiles: pluginModuleMapFiles,
      preprocessorDefinitions: [if (isDebug) 'DEBUG=1'],
      swiftConditions: [if (isDebug) 'DEBUG'],
      linkedFrameworks: const ['Flutter', 'Foundation', 'UIKit'],
      neededFrameworks: nativeAssetFrameworks,
      linkerInputPaths: [?pluginsLibrary],
      linkObjcFlag: false,
      forceLinkCpp: linkCpp,
      deadStrip: false,
      passClangLinkerSysroot: true,
      includeSubframeworksDir: false,
    );
    return NativeTargetCompiler.buildSwiftCombinedArguments(
      toolchain: toolchain,
      request: request,
      objectFiles: objects,
      moduleCacheDir: moduleCache,
      expandedFrameworkDirs: NativeTargetCompiler.allFrameworkSearchDirs(
        request,
        paths: p.context,
      ),
      paths: p.context,
    );
  }

  /// ld64.lld arguments for an Objective-C/C/C++-only Runner (as the shim
  /// links).
  @visibleForTesting
  static List<String> objcLinkArguments({
    required List<String> objects,
    required String outputPath,
    required String iosSdk,
    required String flutterSlice,
    required String subframeworks,
    required String sdkVersion,
    required IosDeploymentTarget deploymentTarget,
    String? compilerRtIos,
    bool linkCpp = false,
    String? pluginsLibrary,
    String? podSwiftResourceDir,
    List<String> pluginFrameworkSearchPaths = const [],
    List<String> nativeAssetFrameworks = const [],
  }) {
    final toolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      swiftResourceDir: podSwiftResourceDir,
      sdkVersion: sdkVersion,
      ld64Lld: '',
      compilerRtLibrary: compilerRtIos,
    );
    final request = NativeTargetRequest(
      targetName: 'Runner',
      productName: 'Runner',
      productKind: NativeTargetProductKind.application,
      minimumOsVersion: deploymentTarget.version,
      configuration: NativeBuildConfiguration.unspecified,
      intermediatesDir: p.dirname(outputPath),
      outputBinaryPath: outputPath,
      linkerMode: NativeLinkerMode.directLd64Lld,
      frameworkSearchPaths: [
        flutterSlice,
        ...pluginFrameworkSearchPaths,
        p.join(iosSdk, 'System', 'Library', 'Frameworks'),
        subframeworks,
      ],
      linkedFrameworks: const ['Flutter', 'UIKit', 'Foundation'],
      linkedLibraries: const ['objc', 'c'],
      linkSwiftRuntimePaths: podSwiftResourceDir != null,
      neededFrameworks: nativeAssetFrameworks,
      linkerInputPaths: [?pluginsLibrary],
      linkObjcFlag: false,
      forceLinkCpp: linkCpp,
      deadStrip: false,
      includeSdkFrameworksDirInSearchPaths: true,
      includeSubframeworksDir: false,
    );
    return NativeTargetCompiler.buildDirectLldLinkArguments(
      toolchain: toolchain,
      request: request,
      objectFiles: objects,
      expandedFrameworkDirs: NativeTargetCompiler.allFrameworkSearchDirs(
        request,
        paths: p.context,
      ),
      paths: p.context,
    );
  }

  /// Same interface as Flutter's generated header, for projects whose
  /// `ios/Runner/GeneratedPluginRegistrant.h` is missing.
  static const registrantHeader = '''
// Generated by xcross: same interface as Flutter's GeneratedPluginRegistrant.h.
#ifndef GeneratedPluginRegistrant_h
#define GeneratedPluginRegistrant_h

#import <Flutter/Flutter.h>

NS_ASSUME_NONNULL_BEGIN

@interface GeneratedPluginRegistrant : NSObject
+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry;
@end

NS_ASSUME_NONNULL_END
#endif /* GeneratedPluginRegistrant_h */
''';

  /// xcross's half of the Runner:
  ///
  /// - `GeneratedPluginRegistrant` calls the exported Swift thunks from
  ///   the linked plugin archives in Flutter discovery order.
  /// - `RunnerSceneDelegate` creates the Flutter window, which the template
  ///   gets from `Main.storyboard` (storyboards cannot be compiled without
  ///   Xcode). Pre-UIScene app delegates get their plugins registered on the
  ///   scene's engine after the window is attached so plugins inspecting
  ///   `window.rootViewController` never see `nil`.
  @visibleForTesting
  static String supportSource({
    required PluginRegistration registration,
    bool useMainStoryboard = false,
  }) {
    final registrant =
        '''
// Generated by xcross (XCROSS_RUNNER=project).
#import <UIKit/UIKit.h>
#import <Flutter/Flutter.h>
#import "GeneratedPluginRegistrant.h"

${registration.declarations}@implementation GeneratedPluginRegistrant
+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry {
${registration.calls('registry')}}
@end

''';
    if (useMainStoryboard) return registrant;
    return '''
$registrant@interface $sceneDelegateClass : FlutterSceneDelegate
@end

@implementation $sceneDelegateClass
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)connectionOptions {
  if (![scene isKindOfClass:[UIWindowScene class]]) return;
  UIWindowScene* windowScene = (UIWindowScene*)scene;
  FlutterViewController* flutterViewController = [[FlutterViewController alloc] initWithProject:nil nibName:nil bundle:nil];
  [flutterViewController setFlutterViewDidRenderCallback:^{
    NSLog(@"[Runner] first Flutter frame rendered");
  }];
  UIWindow* window = [[UIWindow alloc] initWithWindowScene:windowScene];
  window.rootViewController = flutterViewController;
  self.window = window;
  [window makeKeyAndVisible];
  id<UIApplicationDelegate> appDelegate = UIApplication.sharedApplication.delegate;
  if (![appDelegate conformsToProtocol:@protocol(FlutterImplicitEngineDelegate)]) {
    [GeneratedPluginRegistrant registerWithRegistry:flutterViewController.engine];
  }
  [super scene:scene willConnectToSession:session options:connectionOptions];
}
@end
''';
  }
}
