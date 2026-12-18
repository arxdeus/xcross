// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/apple_native_toolchain.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/apple/platform/xcode_build_metadata.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/flutter/build/ios_app_extensions.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/extensions/app_extension_plist.dart';
import 'package:xcross/src/shared/flutter/extensions/app_extension_resources.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// A built `.appex` bundle staged outside the host app.
@internal
@immutable
final class BuiltAppExtension {
  const BuiltAppExtension({required this.extension, required this.bundlePath});

  final IosAppExtension extension;

  /// Absolute path to the staged `<Name>.appex` directory.
  final String bundlePath;
}

/// Runs a compiler command for [AppExtensionBuilder].
@internal
typedef AppExtensionRunChecked =
    Future<void> Function(
      String executable,
      List<String> arguments, {
      required String label,
    });

/// Compiles and assembles iOS app extensions (`.appex`) with the same
/// Xcode-free toolchain the Runner uses: `swiftc` from the Swift SDK plus the
/// Darwin SDK sysroot, linked by `ld64.lld`.
///
/// An extension is a nested bundle with its own executable, `Info.plist` and
/// resources, embedded at `<App>.app/PlugIns/<Name>.appex`. It links against
/// the same generated Flutter-plugins dylib as the host app (share extensions
/// commonly subclass a plugin's view controller, e.g.
/// `receive_sharing_intent`'s `RSIShareViewController`), resolving those at
/// runtime through `@executable_path/../../Frameworks`, which points back into
/// the host app's `Frameworks` directory.
@internal
final class AppExtensionBuilder<T extends PlatformHostInterface> {
  AppExtensionBuilder(this.runtime, this.resources)
    : _runChecked = null,
      _locateSwiftc = null,
      _resolveLd64Lld = null;

  @visibleForTesting
  AppExtensionBuilder.withSeams(
    this.runtime,
    this.resources, {
    required AppExtensionRunChecked runChecked,
    Future<String> Function()? locateSwiftc,
    Future<String> Function()? resolveLd64Lld,
  }) : _runChecked = runChecked,
       _locateSwiftc = locateSwiftc,
       _resolveLd64Lld = resolveLd64Lld;

  final FlutterBuildRuntime<T> runtime;
  final AppExtensionResources resources;
  final AppExtensionRunChecked? _runChecked;
  final Future<String> Function()? _locateSwiftc;
  final Future<String> Function()? _resolveLd64Lld;

  /// Extensions xcross cannot build are skipped rather than failing the app
  /// build: an unbuildable extension costs the share-sheet entry, while a
  /// hard failure costs the whole app.
  bool _isBuildable(IosAppExtension extension) {
    final hasSwift = extension.sources.any(
      (source) =>
          source.endsWith('.swift') &&
          runtime.host.fileSystem.file(source).existsSync(),
    );
    if (!hasSwift) {
      runtime.runner.log.logWarn(
        'Skipping app extension "${extension.name}": it has no Swift sources '
        'to compile (xcross builds Swift app extensions only). The app will '
        'install without it.',
      );
    }
    return hasSwift;
  }

  /// Build every extension in [extensions], returning the staged bundles.
  ///
  /// [pluginsLibrary] and [pluginModulesDir] come from the aggregate Flutter
  /// plugins package and may be null for projects without SPM plugins.
  Future<List<BuiltAppExtension>> buildAll({
    required String projectRoot,
    required List<IosAppExtension> extensions,
    required IosDeploymentTarget deploymentTarget,
    required String outputDir,
    required String flutterXcframework,
    required IosBundleVersions versions,
    ExtensionPodBuilder? buildExtensionPods,
    String? pluginsLibrary,
    List<String> pluginLinkArguments = const [],
    String? pluginModulesDir,
  }) async {
    final buildable = extensions.where(_isBuildable).toList();
    if (buildable.isEmpty) return const [];

    final darwin = runtime.sdkRepository.current();
    if (darwin == null) {
      throw FlutterBuildError(
        'AppExtensionBuilder: Darwin SDK not found. '
        'Install with `xcross sdk install <Xcode.xip|Xcode.app>`.',
      );
    }

    final built = <BuiltAppExtension>[];
    for (final extension in buildable) {
      built.add(
        await runtime.runner.log.logStep(
          'Building ${extension.name}',
          () => _build(
            projectRoot: projectRoot,
            extension: extension,
            buildExtensionPods: buildExtensionPods,
            sdk: darwin,
            deploymentTarget: deploymentTarget,
            outputDir: outputDir,
            flutterXcframework: flutterXcframework,
            versions: versions,
            pluginsLibrary: pluginsLibrary,
            pluginLinkArguments: pluginLinkArguments,
            pluginModulesDir: pluginModulesDir,
          ),
        ),
      );
    }
    return built;
  }

  Future<BuiltAppExtension> _build({
    required String projectRoot,
    required IosAppExtension extension,
    required ExtensionPodBuilder? buildExtensionPods,
    required DarwinSdk sdk,
    required IosDeploymentTarget deploymentTarget,
    required String outputDir,
    required String flutterXcframework,
    required IosBundleVersions versions,
    String? pluginsLibrary,
    List<String> pluginLinkArguments = const [],
    String? pluginModulesDir,
  }) async {
    // Non-Swift and missing sources are filtered by [_isBuildable].
    final sources = extension.sources
        .where((source) => source.endsWith('.swift'))
        .where((source) => runtime.host.fileSystem.file(source).existsSync())
        .toList();

    final bundleDir = p.join(outputDir, extension.bundleName);
    final staging = runtime.host.fileSystem.directory(bundleDir);
    if (staging.existsSync()) await staging.delete(recursive: true);
    await staging.create(recursive: true);

    final target = extension.deploymentTarget == null
        ? deploymentTarget
        : IosDeploymentTarget(
            extension.deploymentTarget!,
            platform: deploymentTarget.platform,
          );

    await _compile(
      sdk: sdk,
      extensionName: extension.name,
      pods: await buildExtensionPods?.call(extension.name, target.version),
      outputDir: outputDir,
      sources: sources,
      outputPath: p.join(bundleDir, extension.executableName),
      deploymentTarget: target,
      flutterXcframework: flutterXcframework,
      pluginsLibrary: pluginsLibrary,
      pluginLinkArguments: pluginLinkArguments,
      pluginModulesDir: pluginModulesDir,
      moduleCache: p.join(outputDir, '.module-cache'),
      moduleName: extension.moduleName,
    );

    final iosSdk = runtime.sdkRepository.iosSdk(sdk, target: target.platform);
    await _writeInfoPlist(
      extension: extension,
      bundleDir: bundleDir,
      deploymentTarget: target,
      versions: versions,
      sdkName: p.basenameWithoutExtension(iosSdk).toLowerCase(),
      sdkPath: iosSdk,
    );
    await resources.copyResources(extension: extension, bundleDir: bundleDir);

    return BuiltAppExtension(extension: extension, bundlePath: bundleDir);
  }

  /// Compile and link the extension executable with `swiftc`.
  Future<void> _compile({
    required DarwinSdk sdk,
    required String extensionName,
    required PodProducts? pods,
    required String outputDir,
    required List<String> sources,
    required String outputPath,
    required IosDeploymentTarget deploymentTarget,
    required String flutterXcframework,
    required String moduleCache,
    required String moduleName,
    String? pluginsLibrary,
    List<String> pluginLinkArguments = const [],
    String? pluginModulesDir,
  }) async {
    final swiftc = await _resolveSwiftc();
    final iosSdk = runtime.sdkRepository.iosSdk(
      sdk,
      target: deploymentTarget.platform,
    );
    final flutterSlice = runtime.policy.selectEngineSlice(flutterXcframework);
    await runtime.host.fileSystem
        .directory(moduleCache)
        .create(recursive: true);

    final resourceDir = darwinSwiftResourceDir(sdk.bundle);
    final ld64Lld =
        await (_resolveLd64Lld?.call() ?? runtime.toolchain.resolveLd64Lld());
    final toolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      sdkVersion: darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion,
      ld64Lld: ld64Lld,
      commandLineSpiller: runtime.commandLineSpiller,
      sdkBundlePath: sdk.swiftSdkPath,
      swiftc: swiftc,
      swiftResourceDir: resourceDir,
      clangBuiltinsDir: darwinClangBuiltinsDir(
        resourceDir,
        runtime.host.fileSystem,
      ),
      compilerRtLibrary: darwinCompilerRtLibrary(
        sdk.bundle,
        files: runtime.host.fileSystem,
        libraryName: runtime.policy.sanitizerRuntimeLibrary,
      ),
    );
    final compiler = NativeTargetCompiler<T>(
      runner: runtime.runner,
      toolchain: toolchain,
      runCommand:
          (
            executable,
            arguments, {
            required toolName,
            required label,
            workingDirectory,
          }) {
            runtime.runner.log.logTrace(
              '[swiftc] build app extension → $outputPath',
            );
            return _run(executable, arguments, label: label);
          },
      createError: FlutterBuildError.new,
    );

    await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: extensionName,
        productName: p.basename(outputPath),
        moduleName: moduleName,
        productKind: NativeTargetProductKind.appExtension,
        minimumOsVersion: deploymentTarget.version,
        configuration: NativeBuildConfiguration.unspecified,
        intermediatesDir: outputDir,
        outputBinaryPath: outputPath,
        swiftCompilationMode: SwiftCompilationMode.combinedCompileAndLink,
        swiftFiles: sources,
        parseAsLibrary: true,
        frameworkSearchPaths: [flutterSlice, ...?pods?.frameworkPaths],
        swiftIncludePaths: [?pluginModulesDir, ?pods?.modulesDir],
        headerSearchPaths: pods?.headerPaths ?? const [],
        moduleMapFiles: pods?.moduleMaps ?? const [],
        linkedFrameworks: const ['Foundation', 'UIKit'],
        linkerInputPaths: [?pluginsLibrary, ...?pods?.libraries],
        otherLdFlags: [...pluginLinkArguments, ...?pods?.linkFlags],
        linkObjcFlag: false,
        deadStrip: false,
        includeSubframeworksDir: false,
        moduleCacheDirOverride: moduleCache,
        spillDirOverride: p.join(outputDir, '.args', moduleName),
      ),
    );

    if (!runtime.host.fileSystem.file(outputPath).existsSync()) {
      throw FlutterBuildError(
        'AppExtensionBuilder: swiftc did not produce $outputPath',
      );
    }
    runtime.runner.makeExecutable(outputPath);
  }

  Future<void> _run(
    String executable,
    List<String> arguments, {
    required String label,
  }) => _runChecked != null
      ? _runChecked(executable, arguments, label: label)
      : runtime.runner.runChecked(
          executable,
          arguments,
          inheritStdio: runtime.runner.log.isVerbose,
          label: label,
        );

  /// `swiftc` arguments for an app-extension executable.
  ///
  /// `-application-extension` is what makes the linker mark the Mach-O with
  /// `MH_APP_EXTENSION_SAFE` and reject non-extension-safe API, which iOS
  /// requires of any binary inside `PlugIns/`.
  @visibleForTesting
  static List<String> compileArguments({
    required String iosSdk,
    required String resourceDir,
    required List<String> sources,
    required String outputPath,
    required IosDeploymentTarget deploymentTarget,
    required String flutterSlice,
    required String moduleCache,
    required String ld64lld,
    required String sdkVersion,
    required String moduleName,
    String? clangBuiltins,
    String? compilerRtIos,
    String? pluginsLibrary,
    String? pluginModulesDir,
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
      productName: p.basename(outputPath),
      moduleName: moduleName,
      productKind: NativeTargetProductKind.appExtension,
      minimumOsVersion: deploymentTarget.version,
      configuration: NativeBuildConfiguration.unspecified,
      intermediatesDir: p.dirname(outputPath),
      outputBinaryPath: outputPath,
      swiftCompilationMode: SwiftCompilationMode.combinedCompileAndLink,
      swiftFiles: sources,
      parseAsLibrary: true,
      frameworkSearchPaths: [flutterSlice],
      swiftIncludePaths: [?pluginModulesDir],
      linkedFrameworks: const ['Foundation', 'UIKit'],
      linkerInputPaths: [?pluginsLibrary],
      linkObjcFlag: false,
      deadStrip: false,
      includeSubframeworksDir: false,
    );
    return NativeTargetCompiler.buildSwiftCombinedArguments(
      toolchain: toolchain,
      request: request,
      objectFiles: const [],
      moduleCacheDir: moduleCache,
      expandedFrameworkDirs: NativeTargetCompiler.allFrameworkSearchDirs(
        request,
        paths: p.context,
      ),
      paths: p.context,
    );
  }

  /// Write the extension's `Info.plist`, forcing the identity keys iOS checks
  /// when loading a plugin: identifier, executable name, package type and the
  /// minimum OS version.
  Future<void> _writeInfoPlist({
    required IosAppExtension extension,
    required String bundleDir,
    required IosDeploymentTarget deploymentTarget,
    required IosBundleVersions versions,
    String? sdkName,
    String? sdkPath,
  }) async {
    final source = extension.infoPlistPath;
    var xml =
        source != null && runtime.host.fileSystem.file(source).existsSync()
        ? await runtime.host.fileSystem.file(source).readAsString()
        : AppExtensionPlist.fallback;

    xml = AppExtensionPlist.expandExtensionVars(
      xml,
      extension: extension,
      versions: versions,
    );
    // Storyboards can't be compiled off macOS, so an NSExtensionMainStoryboard
    // entry would point at a file that isn't in the bundle and the extension
    // would fail to launch. Swap it for the principal class the storyboard
    // names, which needs no ibtool.
    xml = resources.replaceStoryboardWithPrincipalClass(
      xml,
      extension: extension,
    );
    xml = AppExtensionPlist.forceKeys(
      xml,
      bundleId: extension.bundleId,
      executableName: extension.executableName,
      bundleName: extension.name,
      minimumOsVersion: deploymentTarget.version,
      versions: versions,
    );
    // Record the target's App Groups so the sign/install stage can provision
    // them without re-reading the Xcode project.
    xml = runtime.policy.transformPlist(
      xml,
      sdkName: sdkName,
      build: sdkPath == null
          ? null
          : XcodeBuildMetadata.load(
              runtime.host.fileSystem,
              runtime.host.paths.context,
              sdkPath,
            ),
    );
    xml = AppExtensionPlist.setAppGroups(xml, extension.appGroups);

    await runtime.host.fileSystem
        .file(p.join(bundleDir, 'Info.plist'))
        .writeAsString(xml);
  }

  /// Substitute the `$(VAR)` forms Xcode would have expanded for an extension
  /// target. `CUSTOM_GROUP_ID` is the convention `receive_sharing_intent` and
  /// friends use to inject the shared App Group into the extension plist.
  /// Locate `swiftc`, which the Swift toolchain puts on PATH.
  Future<String> _resolveSwiftc() =>
      _locateSwiftc != null ? _locateSwiftc() : _locateSwiftcOnPath();

  Future<String> _locateSwiftcOnPath() async {
    try {
      return await runtime.runner.locateTool('swiftc');
    } on Object {
      throw FlutterBuildError(
        'AppExtensionBuilder: swiftc not found on PATH. Building app '
        'extensions needs a Swift toolchain; run `xcross setup`.',
      );
    }
  }
}
