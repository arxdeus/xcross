// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/tbd/tbd_linker_diagnostic.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/apple/lld_linker_version.dart';
import 'package:xcross/src/shared/flutter/build/build_warnings.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// Builds the Runner from [ProjectRunnerSources] and returns its path.
@internal
typedef ProjectRunnerCompile =
    Future<String> Function(ProjectRunnerSources sources);

/// Runs a compiler or linker command for [ProjectRunnerBuilder].
@internal
typedef ProjectRunnerRunChecked =
    Future<void> Function(
      String executable,
      List<String> arguments, {
      required String label,
    });

/// Decides whether a build uses the project's Runner and never lets that
/// choice fail the build: any problem falls back to the generic runner with
/// a coded warning.
@internal
final class ProjectRunner {
  ProjectRunner({
    required this.environmentValue,
    required this.discover,
    required this.compile,
    required this.warnings,
    required this.log,
  });

  /// The coordinator for a real build of the project at [projectRoot].
  static ProjectRunner forRuntime<T extends PlatformHostInterface>(
    FlutterBuildRuntime<T> runtime, {
    required String projectRoot,
    required String baseConfiguration,
    required BuildWarnings warnings,
    required ProjectRunnerCompile compile,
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
      baseConfiguration: baseConfiguration,
      flavor: flavor,
    ),
    compile: compile,
    warnings: warnings,
    log: runtime.runner.log,
  );

  final String? Function(String name) environmentValue;
  final ProjectRunnerSources Function() discover;
  final ProjectRunnerCompile compile;
  final BuildWarnings warnings;
  final Log log;

  static const _subject = 'Runner';

  /// The Runner linked from the project's sources, or null when the generic
  /// runner should be used (the default, or after a coded warning).
  Future<String?> build() async {
    final parsed = RunnerMode.parse(
      environmentValue(RunnerMode.environmentKey),
    );
    if (parsed.invalidValue case final invalid?) {
      warnings.warn(
        'build.runner_mode_unknown',
        subject: invalid,
        message:
            '$_subject: Unrecognized ${RunnerMode.environmentKey}="$invalid". '
            "Using xcross's generic runner.",
        hint:
            'Set ${RunnerMode.environmentKey}=project to compile the '
            "project's Runner sources, or ${RunnerMode.environmentKey}=shim "
            '(or unset it) for the generic runner.',
      );
      return null;
    }
    if (parsed.mode != RunnerMode.project) {
      return null;
    }
    final ProjectRunnerSources sources;
    try {
      sources = discover();
    } on Exception catch (error) {
      log.logTrace('Runner: source discovery failed:\n$error');
      _failed('its sources could not be read ($error)');
      return null;
    }
    if (sources.isEmpty) {
      _failed('the app target has no Swift or Objective-C sources');
      return null;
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
      _failed(
        'they did not build'
        '${errors.isEmpty ? '' : ':\n    ${errors.join('\n    ')}'}',
      );
      return null;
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
  /// none is marked `error:`), shortened for a warning.
  ///
  /// Preserves leading [TbdLinkerDiagnostic] guidance lines when present so
  /// filtering for `error:` never strips the actionable SDK rewrite hint.
  @visibleForTesting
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
      _locateSwiftc = null,
      _resolveClang = null,
      _resolveLd64Lld = null;

  @visibleForTesting
  ProjectRunnerBuilder.withSeams(
    this.runtime, {
    required ProjectRunnerRunChecked runChecked,
    Future<String> Function()? locateSwiftc,
    Future<String> Function(String iosSdk)? resolveClang,
    Future<String> Function()? resolveLd64Lld,
  }) : _runChecked = runChecked,
       _locateSwiftc = locateSwiftc,
       _resolveClang = resolveClang,
       _resolveLd64Lld = resolveLd64Lld;

  final FlutterBuildRuntime<T> runtime;
  final ProjectRunnerRunChecked? _runChecked;
  final Future<String> Function()? _locateSwiftc;
  final Future<String> Function(String iosSdk)? _resolveClang;
  final Future<String> Function()? _resolveLd64Lld;

  /// `UISceneDelegateClassName` for an app with a project runner.
  static const sceneDelegateClass = 'XcrossSceneDelegate';

  Future<String> build({
    required ProjectRunnerSources sources,
    required DarwinSdk sdk,
    required String flutterXcframework,
    required String outputDir,
    required IosDeploymentTarget deploymentTarget,
    FlutterBuildMode buildMode = FlutterBuildMode.debug,
    String? pluginsLibrary,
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
    await files
        .file(p.join(supportDir, 'GeneratedPluginRegistrant.h'))
        .writeAsString(registrantHeader);
    final supportSourcePath = p.join(supportDir, 'XcrossRunnerSupport.m');
    await files
        .file(supportSourcePath)
        .writeAsString(supportSource(hasPlugins: pluginsLibrary != null));
    final includeDirectories = [...sources.headerDirectories, supportDir];

    final clang =
        await (_resolveClang?.call(iosSdk) ??
            runtime.toolchain.resolveDarwinClang(iosSdk));
    final objects = <String>[];
    final objcSources = [...sources.objc, supportSourcePath];
    for (var i = 0; i < objcSources.length; i++) {
      final object = p.join(
        objectDir,
        '${i}_${p.basenameWithoutExtension(objcSources[i])}.o',
      );
      await _run(
        clang,
        objcCompileArguments(
          sourcePath: objcSources[i],
          objectPath: object,
          iosSdk: iosSdk,
          subframeworks: subframeworks,
          flutterSlice: flutterSlice,
          deploymentTarget: deploymentTarget,
          includeDirectories: includeDirectories,
          isDebug: isDebug,
          pluginFrameworkSearchPaths: pluginFrameworkSearchPaths,
          pluginModuleMapFiles: pluginModuleMapFiles,
        ),
        label: 'clang',
      );
      objects.add(object);
    }

    final outputPath = p.join(outputDir, 'Runner');
    final ld64lld =
        await (_resolveLd64Lld?.call() ?? runtime.toolchain.resolveLd64Lld());
    if (sources.swift.isNotEmpty) {
      final resourceDir = darwinSwiftResourceDir(sdk.bundle);
      final moduleCache = p.join(outputDir, 'module-cache');
      await files.directory(moduleCache).create(recursive: true);
      final swiftc = await _swiftc();
      await TbdLinkerDiagnostic.explainFailures(
        bundle: sdk.swiftSdkPath,
        wrap: FlutterBuildError.new,
        () => _run(
          swiftc,
          swiftArguments(
            iosSdk: iosSdk,
            subframeworks: subframeworks,
            resourceDir: resourceDir,
            clangBuiltins: darwinClangBuiltinsDir(resourceDir, files),
            compilerRtIos: compilerRtIos,
            sources: sources.swift,
            objects: objects,
            outputPath: outputPath,
            deploymentTarget: deploymentTarget,
            flutterSlice: flutterSlice,
            moduleCache: moduleCache,
            moduleName: sources.moduleName,
            ld64lld: ld64lld,
            sdkVersion: sdkVersion,
            includeDirectories: includeDirectories,
            bridgingHeader: sources.bridgingHeader,
            parseAsLibrary: !sources.hasSwiftMainFile,
            isDebug: isDebug,
            linkCpp: sources.usesCpp,
            pluginsLibrary: pluginsLibrary,
            pluginModulesDir: pluginModulesDir,
            pluginFrameworkSearchPaths: pluginFrameworkSearchPaths,
            pluginModuleMapFiles: pluginModuleMapFiles,
            nativeAssetFrameworks: nativeAssetFrameworks,
          ),
          label: 'swiftc',
        ),
      );
    } else {
      if (!sources.hasObjcMainFile) {
        throw FlutterBuildError(
          'error: the Objective-C Runner has no main.m (UIApplicationMain).',
        );
      }
      await TbdLinkerDiagnostic.explainFailures(
        bundle: sdk.swiftSdkPath,
        wrap: FlutterBuildError.new,
        () => _run(
          ld64lld,
          objcLinkArguments(
            objects: objects,
            outputPath: outputPath,
            iosSdk: iosSdk,
            flutterSlice: flutterSlice,
            subframeworks: subframeworks,
            sdkVersion: sdkVersion,
            deploymentTarget: deploymentTarget,
            compilerRtIos: compilerRtIos,
            linkCpp: sources.usesCpp,
            pluginsLibrary: pluginsLibrary,
            pluginFrameworkSearchPaths: pluginFrameworkSearchPaths,
            nativeAssetFrameworks: nativeAssetFrameworks,
          ),
          label: 'ld64.lld',
        ),
      );
    }

    if (!files.file(outputPath).existsSync()) {
      throw FlutterBuildError('error: the linker did not produce $outputPath');
    }
    runtime.runner.makeExecutable(outputPath);
    return outputPath;
  }

  /// Captured (not streamed), so a failure's message carries the compiler
  /// errors that [ProjectRunner] puts in its warning.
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
    return [
      '-target',
      deploymentTarget.buildTriple,
      '-isysroot',
      iosSdk,
      '-F',
      subframeworks,
      '-F',
      flutterSlice,
      for (final directory in pluginFrameworkSearchPaths) ...['-F', directory],
      '-I',
      p.join(flutterSlice, 'Flutter.framework', 'Headers'),
      for (final directory in includeDirectories) ...['-I', directory],
      for (final map in pluginModuleMapFiles) '-fmodule-map-file=$map',
      if (isDebug) '-DDEBUG=1',
      if (isObjc) '-fobjc-arc',
      lldCompatibleLinkerVersionFlag,
      deploymentTarget.minimumVersionFlag,
      '-c',
      sourcePath,
      '-o',
      objectPath,
    ];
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
  }) => [
    '-sdk',
    iosSdk,
    '-target',
    deploymentTarget.buildTriple,
    // Classes are `Runner.AppDelegate` at runtime, as Xcode builds them.
    '-module-name',
    moduleName,
    // The Darwin SDK's own Swift resources (see AppExtensionBuilder).
    '-resource-dir',
    resourceDir,
    // `@main` / `@UIApplicationMain` provide the entry point; a main.swift
    // is top-level code instead.
    if (parseAsLibrary) '-parse-as-library',
    if (isDebug) ...['-D', 'DEBUG', '-Xcc', '-DDEBUG=1'],
    '-module-cache-path',
    moduleCache,
    '-use-ld=$ld64lld',
    '-Xfrontend',
    '-enable-cross-import-overlays',
    '-Xfrontend',
    '-disable-modules-validate-system-headers',
    if (subframeworks != null) ...['-F', subframeworks],
    '-F',
    flutterSlice,
    for (final directory in pluginFrameworkSearchPaths) ...['-F', directory],
    if (pluginModulesDir != null) ...['-I', pluginModulesDir],
    for (final map in pluginModuleMapFiles) ...[
      '-Xcc',
      '-fmodule-map-file=$map',
    ],
    if (bridgingHeader != null) ...['-import-objc-header', bridgingHeader],
    '-Xcc',
    '-isysroot',
    '-Xcc',
    iosSdk,
    '-Xclang-linker',
    '-isysroot',
    '-Xclang-linker',
    iosSdk,
    if (clangBuiltins != null) ...['-Xcc', '-isystem', '-Xcc', clangBuiltins],
    for (final directory in includeDirectories) ...['-Xcc', '-I$directory'],
    '-framework',
    'Flutter',
    '-framework',
    'Foundation',
    '-framework',
    'UIKit',
    '-Xlinker',
    '-arch',
    '-Xlinker',
    'arm64',
    '-Xlinker',
    '-platform_version',
    '-Xlinker',
    deploymentTarget.linkerPlatform,
    '-Xlinker',
    deploymentTarget.version,
    '-Xlinker',
    sdkVersion,
    '-Xlinker',
    '-rpath',
    '-Xlinker',
    '@executable_path/Frameworks',
    for (final framework in nativeAssetFrameworks) ...[
      '-Xlinker',
      '-F',
      '-Xlinker',
      p.dirname(framework),
      '-Xlinker',
      '-needed_framework',
      '-Xlinker',
      p.basenameWithoutExtension(framework),
    ],
    if (linkCpp) ...['-Xlinker', '-lc++'],
    if (compilerRtIos != null) ...['-Xlinker', compilerRtIos],
    if (pluginsLibrary != null) ...['-Xlinker', pluginsLibrary],
    ...objects,
    ...sources,
    '-o',
    outputPath,
  ];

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
    List<String> pluginFrameworkSearchPaths = const [],
    List<String> nativeAssetFrameworks = const [],
  }) => [
    '-arch',
    'arm64',
    '-platform_version',
    deploymentTarget.linkerPlatform,
    deploymentTarget.version,
    sdkVersion,
    '-syslibroot',
    iosSdk,
    '-o',
    outputPath,
    ...objects,
    ?pluginsLibrary,
    '-F',
    flutterSlice,
    for (final directory in pluginFrameworkSearchPaths) ...['-F', directory],
    '-F',
    p.join(iosSdk, 'System', 'Library', 'Frameworks'),
    '-F',
    subframeworks,
    '-framework',
    'Flutter',
    for (final framework in nativeAssetFrameworks) ...[
      '-F',
      p.dirname(framework),
      '-needed_framework',
      p.basenameWithoutExtension(framework),
    ],
    '-framework',
    'UIKit',
    '-framework',
    'Foundation',
    '-lobjc',
    '-lc',
    if (linkCpp) '-lc++',
    ?compilerRtIos,
    '-rpath',
    '@executable_path/Frameworks',
  ];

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
  /// - `GeneratedPluginRegistrant` forwards to the registrant exported by the
  ///   plugins library (plugins are one Swift package here, not CocoaPods,
  ///   so Flutter's `GeneratedPluginRegistrant.m` cannot be compiled);
  /// - `XcrossSceneDelegate` creates the Flutter window, which the template
  ///   gets from `Main.storyboard` (storyboards cannot be compiled without
  ///   Xcode). Pre-UIScene app delegates get their plugins registered on the
  ///   scene's engine after the window is attached so plugins inspecting
  ///   `window.rootViewController` never see `nil`.
  @visibleForTesting
  static String supportSource({required bool hasPlugins}) =>
      '''
// Generated by xcross (XCROSS_RUNNER=project).
#import <UIKit/UIKit.h>
#import <Flutter/Flutter.h>
#import "GeneratedPluginRegistrant.h"

${hasPlugins ? 'extern void ${GeneratedPluginsConstants.registrantSymbol}(NSObject<FlutterPluginRegistry>* registry);\n' : ''}
@implementation GeneratedPluginRegistrant
+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry {
${hasPlugins ? '  ${GeneratedPluginsConstants.registrantSymbol}(registry);\n' : ''}}
@end

@interface $sceneDelegateClass : FlutterSceneDelegate
@end

@implementation $sceneDelegateClass
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)connectionOptions {
  if (![scene isKindOfClass:[UIWindowScene class]]) return;
  UIWindowScene* windowScene = (UIWindowScene*)scene;
  FlutterViewController* flutterViewController = [[FlutterViewController alloc] initWithProject:nil nibName:nil bundle:nil];
  [flutterViewController setFlutterViewDidRenderCallback:^{
    NSLog(@"[xcross] first Flutter frame rendered");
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
