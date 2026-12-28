// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/tbd/tbd_linker_diagnostic.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/apple_native_helpers.dart';
import 'package:xcross/src/shared/apple/build/apple_native_toolchain.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/apple/lld_linker_version.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/mach_o_dylib_list.dart';
import 'package:xcross/src/shared/apple/mach_o_validator.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Supported Apple native product types compiled by [NativeTargetCompiler].
@internal
enum NativeTargetProductKind {
  application,
  framework,
  staticLibrary,
  dynamicLibrary,
  appExtension,
}

/// Optimization and debug-symbol mode for [NativeTargetCompiler].
@internal
enum NativeBuildConfiguration { debug, release, unspecified }

/// How Swift compilation and linking are driven.
@internal
enum SwiftCompilationMode { twoStep, combinedCompileAndLink }

/// How native object files are linked into a Mach-O executable or library.
@internal
enum NativeLinkerMode { driver, directLd64Lld }

/// Seam for overriding command execution in [NativeTargetCompiler].
@internal
typedef NativeTargetCommandRunner =
    Future<void> Function(
      String executable,
      List<String> arguments, {
      required String toolName,
      required String label,
      String? workingDirectory,
    });

/// Complete compilation and linking request for a single Apple native target.
@internal
final class NativeTargetRequest {
  const NativeTargetRequest({
    required this.targetName,
    required this.productName,
    required this.productKind,
    required this.minimumOsVersion,
    required this.intermediatesDir,
    required this.outputBinaryPath,
    this.moduleName,
    this.configuration = NativeBuildConfiguration.debug,
    this.moduleOutputDir,
    this.swiftCompilationMode = SwiftCompilationMode.twoStep,
    this.linkerMode = NativeLinkerMode.driver,
    this.swiftFiles = const [],
    this.objcFiles = const [],
    this.objcxxFiles = const [],
    this.cFiles = const [],
    this.cxxFiles = const [],
    this.bridgingHeader,
    this.swiftVersion,
    this.parseAsLibrary,
    this.emitSwiftModuleAndHeader = true,
    this.objcArcEnabled = true,
    this.modulesEnabled = true,
    this.alwaysSearchUserPaths = false,
    this.headerSearchPaths = const [],
    this.userHeaderSearchPaths = const [],
    this.frameworkSearchPaths = const [],
    this.swiftIncludePaths = const [],
    this.librarySearchPaths = const [],
    this.moduleMapFiles = const [],
    this.preprocessorDefinitions = const [],
    this.swiftConditions = const [],
    this.otherCFlags = const [],
    this.otherCxxFlags = const [],
    this.compilerFlagsBySource = const {},
    this.otherSwiftFlags = const [],
    this.useObjectRuntimeAutolinking = false,
    this.orderedRuntimeInputs = const [],
    this.otherLdFlags = const [],
    this.trailingPreSourceSwiftFlags = const [],
    this.linkedLibraries = const [],
    this.linkedFrameworks = const [],
    this.weakFrameworks = const [],
    this.neededFrameworks = const [],
    this.autolinkedFrameworks = const [],
    this.matchAppleDylibList = false,
    this.linkOrder = const [],
    this.linkerInputPaths = const [],
    this.runtimeSearchPaths = const [],
    this.macroServerArguments = const [],
    this.cLanguageStandard,
    this.cxxLanguageStandard,
    this.workingDirectory,
    this.linkObjcFlag,
    this.linksSwift = false,
    this.forceLinkCpp = false,
    this.deadStrip = true,
    this.emitLldCompatibleLinkerVersion = true,
    this.emitMinimumVersionFlagToClang = false,
    this.emitExplicitClangLanguage = true,
    this.emitArchArm64ToClang = true,
    this.emitFnoObjcArc = true,
    this.passClangLinkerSysroot = false,
    this.appExtensionCompileFlags = true,
    this.includeSdkFrameworksDirInSearchPaths = false,
    this.includeSubframeworksDir = true,
    this.linkSwiftRuntimePaths = false,
    this.explainTbdFailures = true,
    this.validateMachO64Header = false,
    this.alignMachOLinkedit = true,
    this.moduleCacheDirOverride,
    this.objectsDirOverride,
    this.spillDirOverride,
    this.singleCObjectFileName,
  });

  final String targetName;
  final String productName;
  final String? moduleName;
  final NativeTargetProductKind productKind;
  final String minimumOsVersion;
  final NativeBuildConfiguration configuration;
  final String intermediatesDir;
  final String outputBinaryPath;
  final String? moduleOutputDir;
  final SwiftCompilationMode swiftCompilationMode;
  final NativeLinkerMode linkerMode;
  final List<String> swiftFiles;
  final List<String> objcFiles;
  final List<String> objcxxFiles;
  final List<String> cFiles;
  final List<String> cxxFiles;
  final String? bridgingHeader;
  final String? swiftVersion;
  final bool? parseAsLibrary;
  final bool emitSwiftModuleAndHeader;
  final bool objcArcEnabled;
  final bool modulesEnabled;
  final bool alwaysSearchUserPaths;
  final List<String> headerSearchPaths;
  final List<String> userHeaderSearchPaths;
  final List<String> frameworkSearchPaths;
  final List<String> swiftIncludePaths;
  final List<String> librarySearchPaths;
  final List<String> moduleMapFiles;
  final List<String> preprocessorDefinitions;
  final List<String> swiftConditions;
  final List<String> otherCFlags;
  final List<String> otherCxxFlags;
  final Map<String, List<String>> compilerFlagsBySource;
  final List<String> otherSwiftFlags;
  final bool useObjectRuntimeAutolinking;
  final List<String> orderedRuntimeInputs;
  final List<String> otherLdFlags;
  final List<String> trailingPreSourceSwiftFlags;
  final List<String> linkedLibraries;
  final List<String> linkedFrameworks;
  final List<String> weakFrameworks;
  final List<String> neededFrameworks;

  /// Frameworks passed to the linker because the sources use them, although
  /// the project does not name them. As with autolinking, an unused one leaves
  /// no load command under [matchAppleDylibList].
  final List<String> autolinkedFrameworks;

  /// Whether the linked image lists the dylibs Apple's linker would (see
  /// `matchAppleDylibList`), including the Foundation and Objective-C runtime
  /// that Xcode always links.
  final bool matchAppleDylibList;

  /// Linker flags for the project's frameworks and libraries in the order it
  /// lists them, which [matchAppleDylibList] keeps.
  final List<String> linkOrder;
  final List<String> linkerInputPaths;
  final List<String> runtimeSearchPaths;
  final List<String> macroServerArguments;
  final String? cLanguageStandard;
  final String? cxxLanguageStandard;
  final String? workingDirectory;
  final bool? linkObjcFlag;
  final bool linksSwift;
  final bool forceLinkCpp;
  final bool deadStrip;
  final bool emitLldCompatibleLinkerVersion;
  final bool emitMinimumVersionFlagToClang;
  final bool emitExplicitClangLanguage;
  final bool emitArchArm64ToClang;
  final bool emitFnoObjcArc;
  final bool passClangLinkerSysroot;
  final bool appExtensionCompileFlags;
  final bool includeSdkFrameworksDirInSearchPaths;
  final bool includeSubframeworksDir;
  final bool linkSwiftRuntimePaths;
  final bool explainTbdFailures;
  final bool validateMachO64Header;
  final bool alignMachOLinkedit;
  final String? moduleCacheDirOverride;
  final String? objectsDirOverride;
  final String? spillDirOverride;
  final String? singleCObjectFileName;
}

/// Output paths produced by compiling/linking a [NativeTargetRequest].
@internal
final class NativeTargetOutput {
  const NativeTargetOutput({
    required this.binaryPath,
    required this.objectFiles,
    this.swiftModulePath,
    this.generatedObjcHeaderPath,
  });

  final String binaryPath;
  final List<String> objectFiles;
  final String? swiftModulePath;
  final String? generatedObjcHeaderPath;
}

/// Compiles mixed Swift, Objective-C, Objective-C++, C, and C++ targets using
/// host LLVM/Swift tools and links or archives iOS Mach-O binaries/libraries.
@internal
final class NativeTargetCompiler<T extends PlatformHostInterface> {
  NativeTargetCompiler({
    required this.runner,
    required this.toolchain,
    NativeTargetCommandRunner? runCommand,
    Exception Function(String message)? createError,
  }) : _runCommand = runCommand,
       _createError = createError;

  final ProcessRunner<T> runner;
  final AppleNativeToolchain toolchain;
  final NativeTargetCommandRunner? _runCommand;
  final Exception Function(String message)? _createError;

  // Match ld64: diagnose duplicate symbols after stripping unreachable code.
  // Live duplicates still fail the link.
  static const _deadStripFlags = ['-dead_strip', '--dead-strip-duplicates'];

  Exception _error(String message) =>
      _createError?.call(message) ?? XcrossError(message);

  /// Compiles all source files in [request] and produces [request.outputBinaryPath].
  Future<NativeTargetOutput> compileAndLink(NativeTargetRequest request) async {
    final host = runner.host;
    final fs = host.fileSystem;
    final paths = host.paths.context;

    final objectsDir =
        request.objectsDirOverride ??
        paths.join(request.intermediatesDir, 'objects');
    final moduleCacheDir =
        request.moduleCacheDirOverride ??
        paths.join(request.intermediatesDir, 'module-cache');
    final spillDir =
        request.spillDirOverride ??
        paths.join(request.intermediatesDir, 'args');
    final hasAnyCStyleSources =
        request.objcFiles.isNotEmpty ||
        request.objcxxFiles.isNotEmpty ||
        request.cFiles.isNotEmpty ||
        request.cxxFiles.isNotEmpty;
    final needsGeneratedHeaderDir =
        request.swiftFiles.isNotEmpty &&
        request.swiftCompilationMode == SwiftCompilationMode.twoStep &&
        request.emitSwiftModuleAndHeader &&
        (hasAnyCStyleSources || _isLibraryOrFramework(request.productKind));
    final generatedHeaderDir = paths.join(
      request.intermediatesDir,
      'generated-headers',
    );

    fs.directory(objectsDir).createSync(recursive: true);
    fs.directory(moduleCacheDir).createSync(recursive: true);
    fs.directory(spillDir).createSync(recursive: true);
    if (needsGeneratedHeaderDir) {
      fs.directory(generatedHeaderDir).createSync(recursive: true);
    }
    fs.file(request.outputBinaryPath).parent.createSync(recursive: true);

    final objectFiles = <String>[];
    String? swiftModulePath;
    String? generatedHeaderPath;

    final expandedFrameworkDirs = allFrameworkSearchDirs(
      request,
      paths: paths,
      subframeworksDir: toolchain.subframeworksDir,
    );

    final twoStepSwift =
        request.swiftFiles.isNotEmpty &&
        request.swiftCompilationMode == SwiftCompilationMode.twoStep;
    if (twoStepSwift) {
      final (swiftObjs, emittedModule, emittedHeader) = await _compileSwift(
        request,
        objectsDir: objectsDir,
        moduleCacheDir: moduleCacheDir,
        spillDir: spillDir,
        generatedHeaderDir: generatedHeaderDir,
        expandedFrameworkDirs: expandedFrameworkDirs,
        needsObjcHeader: needsGeneratedHeaderDir,
        needsSwiftModule:
            request.emitSwiftModuleAndHeader &&
            (hasAnyCStyleSources ||
                request.moduleOutputDir != null ||
                _isLibraryOrFramework(request.productKind)),
      );
      objectFiles.addAll(swiftObjs);
      swiftModulePath = emittedModule;
      generatedHeaderPath = emittedHeader;
    }

    var objectIndex = 0;
    final totalCUnits =
        request.cFiles.length +
        request.objcFiles.length +
        request.cxxFiles.length +
        request.objcxxFiles.length;
    Future<void> compileCUnits(
      List<String> sources, {
      required String language,
      required bool useCxx,
      required bool objcArc,
    }) async {
      for (final source in sources) {
        final stem = paths.basename(source);
        final objectFileName =
            totalCUnits == 1 && request.singleCObjectFileName != null
            ? request.singleCObjectFileName!
            : '${objectIndex++}_$stem.o';
        final objPath = paths.join(objectsDir, objectFileName);
        await _compileCUnit(
          request,
          sourcePath: source,
          outputObjPath: objPath,
          language: language,
          useCxx: useCxx,
          objcArc: objcArc,
          moduleCacheDir: moduleCacheDir,
          spillDir: spillDir,
          generatedHeaderDir: generatedHeaderPath == null
              ? null
              : generatedHeaderDir,
          expandedFrameworkDirs: expandedFrameworkDirs,
        );
        objectFiles.add(objPath);
      }
    }

    await compileCUnits(
      request.cFiles,
      language: 'c',
      useCxx: false,
      objcArc: false,
    );
    await compileCUnits(
      request.objcFiles,
      language: 'objective-c',
      useCxx: false,
      objcArc: request.objcArcEnabled,
    );
    await compileCUnits(
      request.cxxFiles,
      language: 'c++',
      useCxx: true,
      objcArc: false,
    );
    await compileCUnits(
      request.objcxxFiles,
      language: 'objective-c++',
      useCxx: true,
      objcArc: request.objcArcEnabled,
    );

    if (objectFiles.isEmpty && request.swiftFiles.isEmpty) {
      throw _error(
        'Target "${request.targetName}" has no compilable Swift, Objective-C, '
        'C, or C++ sources.',
      );
    }

    if (request.swiftFiles.isNotEmpty &&
        request.swiftCompilationMode ==
            SwiftCompilationMode.combinedCompileAndLink) {
      await _compileAndLinkSwiftCombined(
        request,
        objectFiles: objectFiles,
        moduleCacheDir: moduleCacheDir,
        spillDir: spillDir,
        expandedFrameworkDirs: expandedFrameworkDirs,
      );
    } else if (request.productKind == NativeTargetProductKind.staticLibrary) {
      await _archiveStaticLibrary(
        request,
        objectFiles: objectFiles,
        spillDir: spillDir,
      );
    } else {
      await _linkMachO(
        request,
        objectFiles: objectFiles,
        spillDir: spillDir,
        expandedFrameworkDirs: expandedFrameworkDirs,
      );
    }

    return NativeTargetOutput(
      binaryPath: request.outputBinaryPath,
      objectFiles: List.unmodifiable(objectFiles),
      swiftModulePath: swiftModulePath,
      generatedObjcHeaderPath: generatedHeaderPath,
    );
  }

  /// Resolves the ordered, deduplicated `-F` search directories for [request].
  static List<String> allFrameworkSearchDirs(
    NativeTargetRequest request, {
    required p.Context paths,
    String? subframeworksDir,
  }) {
    final dirs = <String>[];
    final seen = <String>{};

    void addDir(String dir) {
      if (dir.isEmpty) return;
      final normalized = paths.normalize(dir);
      if (seen.add(normalized)) dirs.add(dir);
    }

    for (final dir in request.frameworkSearchPaths) {
      addDir(dir);
    }
    for (final fw in [...request.linkedFrameworks, ...request.weakFrameworks]) {
      if (fw.endsWith('.framework') || fw.contains('/') || fw.contains(r'\')) {
        addDir(paths.dirname(fw));
      }
    }
    if (request.includeSubframeworksDir && subframeworksDir != null) {
      addDir(subframeworksDir);
    }
    return dirs;
  }

  static bool _usesCxxInterop(NativeTargetRequest request) =>
      request.otherSwiftFlags.any(
        (flag) =>
            flag.startsWith('-cxx-interoperability-mode=') &&
            flag != '-cxx-interoperability-mode=off',
      );

  /// Builds `clang`/`clang++ -c` arguments for a single C/ObjC/C++/ObjC++ unit.
  static List<String> buildCUnitCompileArguments({
    required AppleNativeToolchain toolchain,
    required NativeTargetRequest request,
    required String sourcePath,
    required String outputObjPath,
    required String language,
    required bool useCxx,
    required bool objcArc,
    required String moduleCacheDir,
    required List<String> expandedFrameworkDirs,
    String? generatedHeaderDir,
  }) {
    final triple = toolchain.buildPlatform.buildTriple(
      request.minimumOsVersion,
    );
    final args = <String>[
      if (request.emitExplicitClangLanguage) ...['-x', language],
      '-target',
      triple,
      if (request.emitArchArm64ToClang) ...['-arch', 'arm64'],
      '-isysroot',
      toolchain.sdkPath,
    ];

    if (objcArc) {
      args.add('-fobjc-arc');
    } else if (request.emitFnoObjcArc && language.startsWith('objective-c')) {
      args.add('-fno-objc-arc');
    }

    if (request.modulesEnabled) {
      // The SDK's module maps require the matching Apple builtin headers,
      // not those of the Windows or Linux host clang.
      if (toolchain.clangBuiltinsDir case final builtins?) {
        args.addAll(['-resource-dir', p.dirname(builtins)]);
      }
      args.addAll(['-fmodules', '-fmodules-cache-path=$moduleCacheDir']);
    }
    if (toolchain.sdkBundlePath case final bundle?) {
      args.addAll(['-idirafter', darwinToolchainIncludeDir(bundle)]);
    }

    if (!useCxx && request.cLanguageStandard != null) {
      args.add(
        '-std=${_normalizeCLanguageStandard(request.cLanguageStandard!)}',
      );
    } else if (useCxx && request.cxxLanguageStandard != null) {
      args.add(
        '-std=${_normalizeCxxLanguageStandard(request.cxxLanguageStandard!)}',
      );
    }

    switch (request.configuration) {
      case NativeBuildConfiguration.debug:
        args.addAll(['-O0', '-g']);
      case NativeBuildConfiguration.release:
        args.add('-Os');
      case NativeBuildConfiguration.unspecified:
        break;
    }

    for (final def in request.preprocessorDefinitions) {
      args.add(def.startsWith('-D') ? def : '-D$def');
    }

    if (request.productKind == NativeTargetProductKind.appExtension &&
        request.appExtensionCompileFlags) {
      args.add('-fapplication-extension');
    }

    if (generatedHeaderDir != null) {
      args.addAll(['-I', generatedHeaderDir]);
    }
    for (final dir in request.userHeaderSearchPaths) {
      args.addAll([
        if (request.alwaysSearchUserPaths) '-I' else '-iquote',
        dir,
      ]);
    }
    for (final dir in request.headerSearchPaths) {
      args.addAll(['-I', dir]);
    }
    for (final dir in expandedFrameworkDirs) {
      args.addAll(['-F', dir]);
    }
    // Clang consults explicit module maps even with modules off, and rejects a
    // header they own when it is included inside a namespace, as abseil does.
    if (!useCxx || !request.otherCxxFlags.contains('-fno-cxx-modules')) {
      for (final map in request.moduleMapFiles) {
        args.add('-fmodule-map-file=$map');
      }
    }

    args.addAll(request.otherCFlags);
    if (useCxx) {
      args.addAll(request.otherCxxFlags);
    }
    args.addAll(request.compilerFlagsBySource[sourcePath] ?? const []);
    if (request.emitLldCompatibleLinkerVersion) {
      args.add(lldCompatibleLinkerVersionFlag);
    }
    if (request.emitMinimumVersionFlagToClang) {
      args.add(
        toolchain.buildPlatform.minimumVersionFlag(request.minimumOsVersion),
      );
    }

    args.addAll(['-c', sourcePath, '-o', outputObjPath]);
    return args;
  }

  /// Builds `swiftc` arguments for single-step compile-and-link mode
  /// (`SwiftRunnerBuilder`, `ProjectRunnerBuilder` Swift path, `AppExtensionBuilder`).
  static List<String> buildSwiftCombinedArguments({
    required AppleNativeToolchain toolchain,
    required NativeTargetRequest request,
    required List<String> objectFiles,
    required String moduleCacheDir,
    required List<String> expandedFrameworkDirs,
    required p.Context paths,
  }) {
    final triple = toolchain.buildPlatform.buildTriple(
      request.minimumOsVersion,
    );
    final swiftFiles = request.swiftFiles;
    final hasMainSwift = swiftFiles.any(
      (file) => paths.basename(file) == 'main.swift',
    );
    final parseAsLibrary = request.parseAsLibrary ?? !hasMainSwift;
    final isExtension =
        request.productKind == NativeTargetProductKind.appExtension;

    final args = <String>['-sdk', toolchain.sdkPath, '-target', triple];
    if (request.moduleName case final moduleName?) {
      args.addAll(['-module-name', moduleName]);
    }
    if (toolchain.swiftResourceDir case final resourceDir?) {
      args.addAll(['-resource-dir', resourceDir]);
    }
    if (parseAsLibrary) {
      args.add('-parse-as-library');
    }
    if (isExtension && request.appExtensionCompileFlags) {
      args.add('-application-extension');
    }
    if (request.bridgingHeader case final bridgingHeader?) {
      args.addAll(['-import-objc-header', bridgingHeader]);
    }
    final swiftVersion = AppleNativeHelpers.normalizeSwiftVersion(
      request.swiftVersion,
    );
    if (swiftVersion != null) {
      args.addAll(['-swift-version', swiftVersion]);
    }
    for (final condition in request.swiftConditions) {
      if (condition.isNotEmpty) {
        args.addAll(['-D', condition]);
      }
    }
    switch (request.configuration) {
      case NativeBuildConfiguration.debug:
        args.addAll(['-Onone', '-g']);
      case NativeBuildConfiguration.release:
        args.add('-O');
      case NativeBuildConfiguration.unspecified:
        break;
    }
    args.addAll([
      '-module-cache-path',
      moduleCacheDir,
      '-use-ld=${toolchain.ld64Lld}',
    ]);
    if (request.productKind == NativeTargetProductKind.framework ||
        request.productKind == NativeTargetProductKind.dynamicLibrary) {
      args.add('-emit-library');
    }
    args.addAll([
      '-Xfrontend',
      '-enable-cross-import-overlays',
      '-Xfrontend',
      '-disable-modules-validate-system-headers',
      ...request.macroServerArguments,
    ]);
    for (final dir in expandedFrameworkDirs) {
      args.addAll(['-F', dir]);
    }
    for (final dir in request.swiftIncludePaths) {
      args.addAll(['-I', dir]);
    }
    for (final map in request.moduleMapFiles) {
      args.addAll(['-Xcc', '-fmodule-map-file=$map']);
    }
    args.addAll(['-Xcc', '-isysroot', '-Xcc', toolchain.sdkPath]);
    if (request.passClangLinkerSysroot) {
      args.addAll([
        '-Xclang-linker',
        '-isysroot',
        '-Xclang-linker',
        toolchain.sdkPath,
      ]);
    }
    // With C++ interop the Clang importer must find libc++'s <stddef.h> and
    // friends before the builtin ones (`<cstddef> tried including <stddef.h>
    // but didn't find libc++'s <stddef.h> header`); -resource-dir already
    // gives it the builtins in that order.
    if (toolchain.clangBuiltinsDir case final builtins?
        when !_usesCxxInterop(request)) {
      args.addAll(['-Xcc', '-isystem', '-Xcc', builtins]);
    }
    if (toolchain.sdkBundlePath case final bundle?) {
      args.addAll([
        '-Xcc',
        '-idirafter',
        '-Xcc',
        darwinToolchainIncludeDir(bundle),
      ]);
    }
    if (isExtension && request.appExtensionCompileFlags) {
      args.addAll(['-Xcc', '-fapplication-extension']);
    }
    for (final dir in request.headerSearchPaths) {
      args.addAll(['-Xcc', '-I$dir']);
    }
    for (final dir in request.userHeaderSearchPaths) {
      if (request.alwaysSearchUserPaths) {
        args.addAll(['-Xcc', '-I$dir']);
      } else {
        args.addAll(['-Xcc', '-iquote', '-Xcc', dir]);
      }
    }
    for (final def in request.preprocessorDefinitions) {
      final clean = def.startsWith('-D') ? def : '-D$def';
      args.addAll(['-Xcc', clean]);
    }
    args.addAll(request.otherSwiftFlags);

    // Linker flags embedded for combined swiftc invocation.
    _appendDriverProductFlags(args, request, paths: paths);
    for (final dir in request.librarySearchPaths) {
      args.addAll(['-L', dir]);
    }
    for (final framework in _frameworks(request)) {
      args.addAll(['-framework', _frameworkName(framework, paths)]);
    }
    for (final framework in request.weakFrameworks) {
      args.addAll([
        '-Xlinker',
        '-weak_framework',
        '-Xlinker',
        _frameworkName(framework, paths),
      ]);
    }
    for (final framework in request.neededFrameworks) {
      args.addAll([
        '-Xlinker',
        '-F',
        '-Xlinker',
        paths.dirname(framework),
        '-Xlinker',
        '-needed_framework',
        '-Xlinker',
        _frameworkName(framework, paths),
      ]);
    }
    args.addAll([
      '-Xlinker',
      '-arch',
      '-Xlinker',
      'arm64',
      '-Xlinker',
      '-platform_version',
      '-Xlinker',
      toolchain.buildPlatform.linkerPlatform,
      '-Xlinker',
      request.minimumOsVersion,
      '-Xlinker',
      toolchain.sdkVersion,
    ]);
    final needsObjcFlag = _shouldLinkObjc(request);
    if (needsObjcFlag) {
      args.addAll(['-Xlinker', '-ObjC']);
    }
    for (final rpath in _resolvedRuntimeSearchPaths(request)) {
      args.addAll(['-Xlinker', '-rpath', '-Xlinker', rpath]);
    }
    for (final library in _libraries(request)) {
      if (library.startsWith('-l') || _isPathLibrary(library)) {
        args.add(library);
      } else {
        args.add('-l$library');
      }
    }
    if ((request.forceLinkCpp ||
            request.cxxFiles.isNotEmpty ||
            request.objcxxFiles.isNotEmpty) &&
        !_alreadyLinksCxx(request)) {
      args.addAll(['-Xlinker', '-lc++']);
    }
    if (toolchain.compilerRtLibrary case final rt?) {
      args.addAll(['-Xlinker', rt]);
    }
    for (final inputPath in request.linkerInputPaths) {
      args.addAll(['-Xlinker', inputPath]);
    }
    args.addAll(
      _normalizeLinkerFlags(request.otherLdFlags, useSwiftDriver: true),
    );
    args
      ..addAll(request.trailingPreSourceSwiftFlags)
      ..addAll(objectFiles)
      ..addAll(swiftFiles)
      ..addAll(['-o', request.outputBinaryPath]);
    return args;
  }

  /// Builds direct `ld64.lld` arguments (`ObjcRunnerBuilder`, `ProjectRunnerBuilder`
  /// Objective-C-only path).
  static List<String> buildDirectLldLinkArguments({
    required AppleNativeToolchain toolchain,
    required NativeTargetRequest request,
    required List<String> objectFiles,
    required List<String> expandedFrameworkDirs,
    required p.Context paths,
  }) {
    final args = <String>[
      '-arch',
      'arm64',
      '-platform_version',
      toolchain.buildPlatform.linkerPlatform,
      request.minimumOsVersion,
      toolchain.sdkVersion,
      '-syslibroot',
      toolchain.sdkPath,
      if (request.productKind == NativeTargetProductKind.framework) ...[
        '-dylib',
        '-install_name',
        '@rpath/${request.productName}.framework/${request.productName}',
      ] else if (request.productKind ==
          NativeTargetProductKind.dynamicLibrary) ...[
        '-dylib',
        '-install_name',
        '@rpath/${paths.basename(request.outputBinaryPath)}',
      ],
      '-o',
      request.outputBinaryPath,
      ...objectFiles,
      ...request.linkerInputPaths,
    ];

    for (final dir in request.librarySearchPaths) {
      args.addAll(['-L', dir]);
    }
    for (final dir in expandedFrameworkDirs) {
      args.addAll(['-F', dir]);
    }
    if (request.includeSdkFrameworksDirInSearchPaths) {
      final sdkFrameworks = paths.join(
        toolchain.sdkPath,
        'System',
        'Library',
        'Frameworks',
      );
      final normalizedSdkFrameworks = paths.normalize(sdkFrameworks);
      if (!expandedFrameworkDirs.any(
        (dir) => paths.normalize(dir) == normalizedSdkFrameworks,
      )) {
        args.addAll(['-F', sdkFrameworks]);
      }
    }
    for (final framework in request.neededFrameworks) {
      args.addAll([
        '-F',
        paths.dirname(framework),
        '-needed_framework',
        _frameworkName(framework, paths),
      ]);
    }
    for (final framework in _frameworks(request)) {
      args.addAll(['-framework', _frameworkName(framework, paths)]);
    }
    for (final framework in request.weakFrameworks) {
      args.addAll(['-weak_framework', _frameworkName(framework, paths)]);
    }
    if (request.linkSwiftRuntimePaths) {
      args.addAll(['-L', paths.join(toolchain.sdkPath, 'usr', 'lib', 'swift')]);
      if (toolchain.swiftResourceDir case final resourceDir?) {
        args.addAll([
          '-L',
          paths.join(resourceDir, toolchain.buildPlatform.sdkName),
        ]);
      }
    }
    for (final library in _libraries(request)) {
      if (library.startsWith('-l') || _isPathLibrary(library)) {
        args.add(library);
      } else {
        args.add('-l$library');
      }
    }
    // The compiler drivers add it on their own.
    if (request.matchAppleDylibList) args.add('-lSystem');
    if ((request.forceLinkCpp ||
            request.cxxFiles.isNotEmpty ||
            request.objcxxFiles.isNotEmpty) &&
        !_alreadyLinksCxx(request)) {
      args.add('-lc++');
    }
    if (toolchain.compilerRtLibrary case final rt?) {
      args.add(rt);
    }
    if (request.deadStrip) {
      args.addAll(_deadStripFlags);
    }
    if (_shouldLinkObjc(request)) {
      args.add('-ObjC');
    }
    for (final rpath in _resolvedRuntimeSearchPaths(request)) {
      args.addAll(['-rpath', rpath]);
    }
    if (request.productKind == NativeTargetProductKind.appExtension) {
      args.addAll(['-application_extension', '-e', '_NSExtensionMain']);
    }
    args.addAll(
      _normalizeLinkerFlags(request.otherLdFlags, useSwiftDriver: false),
    );
    return args;
  }

  Future<(List<String>, String?, String?)> _compileSwift(
    NativeTargetRequest request, {
    required String objectsDir,
    required String moduleCacheDir,
    required String spillDir,
    required String generatedHeaderDir,
    required List<String> expandedFrameworkDirs,
    required bool needsObjcHeader,
    required bool needsSwiftModule,
  }) async {
    final swiftc = toolchain.swiftc;
    if (swiftc == null || swiftc.isEmpty) {
      throw _error(
        'Missing swiftc tool path for compiling Swift sources of '
        '"${request.targetName}".',
      );
    }
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final triple = toolchain.buildPlatform.buildTriple(
      request.minimumOsVersion,
    );
    final swiftFiles = request.swiftFiles;
    final moduleName = request.moduleName ?? request.productName;
    final hasMainSwift = swiftFiles.any(
      (file) => paths.basename(file) == 'main.swift',
    );
    final parseAsLibrary = request.parseAsLibrary ?? !hasMainSwift;

    final emitModuleDir = request.moduleOutputDir ?? request.intermediatesDir;
    fs.directory(emitModuleDir).createSync(recursive: true);
    final swiftModulePath = needsSwiftModule
        ? paths.join(emitModuleDir, '$moduleName.swiftmodule')
        : null;
    final objcHeaderPath = needsObjcHeader
        ? paths.join(generatedHeaderDir, '$moduleName-Swift.h')
        : null;

    final args = <String>['-c', ...swiftFiles];

    final objectOutputs = <String>[];
    if (swiftFiles.length == 1) {
      final objPath = paths.join(
        objectsDir,
        'swift_${paths.basenameWithoutExtension(swiftFiles.single)}.o',
      );
      objectOutputs.add(objPath);
      args.addAll(['-o', objPath]);
    } else {
      final outputFileMap = <String, Map<String, String>>{};
      for (var i = 0; i < swiftFiles.length; i++) {
        final src = swiftFiles[i];
        final objPath = paths.join(
          objectsDir,
          'swift_${i}_${paths.basenameWithoutExtension(src)}.o',
        );
        objectOutputs.add(objPath);
        outputFileMap[src] = {'object': objPath};
      }
      final mapPath = paths.join(
        request.intermediatesDir,
        '$moduleName-output-file-map.json',
      );
      await fs
          .file(mapPath)
          .writeAsString(jsonEncode(outputFileMap), flush: true);
      args.addAll(['-output-file-map', mapPath]);
    }

    args.addAll(['-sdk', toolchain.sdkPath, '-target', triple]);
    if (toolchain.swiftResourceDir case final resourceDir?) {
      args.addAll(['-resource-dir', resourceDir]);
    }
    args.addAll([
      '-module-name',
      moduleName,
      '-module-cache-path',
      moduleCacheDir,
    ]);

    if (parseAsLibrary) {
      args.add('-parse-as-library');
    }
    if (request.productKind == NativeTargetProductKind.appExtension &&
        request.appExtensionCompileFlags) {
      args.add('-application-extension');
    }

    if (request.bridgingHeader case final bridgingHeader?) {
      args.addAll(['-import-objc-header', bridgingHeader]);
    }

    if (swiftModulePath != null) {
      args.addAll(['-emit-module', '-emit-module-path', swiftModulePath]);
    }
    if (objcHeaderPath != null) {
      args.addAll([
        '-emit-objc-header',
        '-emit-objc-header-path',
        objcHeaderPath,
      ]);
    }

    final swiftVersion = AppleNativeHelpers.normalizeSwiftVersion(
      request.swiftVersion,
    );
    if (swiftVersion != null) {
      args.addAll(['-swift-version', swiftVersion]);
    }

    for (final condition in request.swiftConditions) {
      if (condition.isNotEmpty) {
        args.addAll(['-D', condition]);
      }
    }

    switch (request.configuration) {
      case NativeBuildConfiguration.debug:
        args.addAll(['-Onone', '-g']);
      case NativeBuildConfiguration.release:
        args.add('-O');
      case NativeBuildConfiguration.unspecified:
        break;
    }

    for (final dir in request.swiftIncludePaths) {
      args.addAll(['-I', dir]);
    }
    for (final dir in expandedFrameworkDirs) {
      args.addAll(['-F', dir]);
    }

    args.addAll([
      '-Xfrontend',
      '-enable-cross-import-overlays',
      '-Xfrontend',
      '-disable-modules-validate-system-headers',
      '-Xcc',
      '-isysroot',
      '-Xcc',
      toolchain.sdkPath,
    ]);
    // With C++ interop the Clang importer must find libc++'s <stddef.h> and
    // friends before the builtin ones (`<cstddef> tried including <stddef.h>
    // but didn't find libc++'s <stddef.h> header`); -resource-dir already
    // gives it the builtins in that order.
    if (toolchain.clangBuiltinsDir case final builtins?
        when !_usesCxxInterop(request)) {
      args.addAll(['-Xcc', '-isystem', '-Xcc', builtins]);
    }
    if (toolchain.sdkBundlePath case final bundle?) {
      args.addAll([
        '-Xcc',
        '-idirafter',
        '-Xcc',
        darwinToolchainIncludeDir(bundle),
      ]);
    }
    if (request.productKind == NativeTargetProductKind.appExtension &&
        request.appExtensionCompileFlags) {
      args.addAll(['-Xcc', '-fapplication-extension']);
    }
    for (final map in request.moduleMapFiles) {
      args.addAll(['-Xcc', '-fmodule-map-file=$map']);
    }
    for (final dir in request.headerSearchPaths) {
      args.addAll(['-Xcc', '-I$dir']);
    }
    for (final dir in request.userHeaderSearchPaths) {
      if (request.alwaysSearchUserPaths) {
        args.addAll(['-Xcc', '-I$dir']);
      } else {
        args.addAll(['-Xcc', '-iquote', '-Xcc', dir]);
      }
    }
    for (final def in request.preprocessorDefinitions) {
      final clean = def.startsWith('-D') ? def : '-D$def';
      args.addAll(['-Xcc', clean]);
    }

    args.addAll(request.macroServerArguments);
    args.addAll(request.otherSwiftFlags);

    await _runChecked(
      swiftc,
      args,
      spillDir: spillDir,
      toolName: 'swiftc',
      workingDirectory: request.workingDirectory,
      label: 'Compiling Swift sources for ${request.targetName}',
    );

    return (objectOutputs, swiftModulePath, objcHeaderPath);
  }

  Future<void> _compileCUnit(
    NativeTargetRequest request, {
    required String sourcePath,
    required String outputObjPath,
    required String language,
    required bool useCxx,
    required bool objcArc,
    required String moduleCacheDir,
    required String spillDir,
    required String? generatedHeaderDir,
    required List<String> expandedFrameworkDirs,
  }) async {
    final String? compiler;
    final String toolLabel;
    if (useCxx && toolchain.clangxx != null) {
      compiler = toolchain.clangxx;
      toolLabel = 'clang++';
    } else {
      compiler = toolchain.clang;
      toolLabel = 'clang';
    }
    if (compiler == null || compiler.isEmpty) {
      throw _error(
        'Missing $toolLabel compiler path for ${request.targetName}.',
      );
    }

    final args = buildCUnitCompileArguments(
      toolchain: toolchain,
      request: request,
      sourcePath: sourcePath,
      outputObjPath: outputObjPath,
      language: language,
      useCxx: useCxx,
      objcArc: objcArc,
      moduleCacheDir: moduleCacheDir,
      generatedHeaderDir: generatedHeaderDir,
      expandedFrameworkDirs: expandedFrameworkDirs,
    );

    await _runChecked(
      compiler,
      args,
      spillDir: spillDir,
      toolName: toolLabel,
      workingDirectory: request.workingDirectory,
      label: toolLabel,
    );
  }

  Future<void> _archiveStaticLibrary(
    NativeTargetRequest request, {
    required List<String> objectFiles,
    required String spillDir,
  }) async {
    final llvmAr = toolchain.llvmAr;
    if (llvmAr == null || llvmAr.isEmpty) {
      throw _error(
        "Missing 'llvm-ar' or 'ar' archiver for creating static library "
        '${request.productName}.',
      );
    }
    final outputFile = runner.host.fileSystem.file(request.outputBinaryPath);
    if (outputFile.existsSync()) {
      outputFile.deleteSync();
    }

    await _runChecked(
      llvmAr,
      ['rcs', request.outputBinaryPath, ...objectFiles],
      spillDir: spillDir,
      toolName: 'llvm-ar',
      workingDirectory: request.workingDirectory,
      label: 'llvm-ar',
    );
  }

  Future<void> _compileAndLinkSwiftCombined(
    NativeTargetRequest request, {
    required List<String> objectFiles,
    required String moduleCacheDir,
    required String spillDir,
    required List<String> expandedFrameworkDirs,
  }) async {
    final swiftc = toolchain.swiftc;
    if (swiftc == null || swiftc.isEmpty) {
      throw _error(
        'Missing swiftc tool path for building "${request.targetName}".',
      );
    }
    final paths = runner.host.paths.context;
    final args = buildSwiftCombinedArguments(
      toolchain: toolchain,
      request: request,
      objectFiles: objectFiles,
      moduleCacheDir: moduleCacheDir,
      expandedFrameworkDirs: expandedFrameworkDirs,
      paths: paths,
    );

    await _runLinkWithDiagnostics(
      swiftc,
      args,
      spillDir: spillDir,
      toolName: 'swiftc',
      workingDirectory: request.workingDirectory,
      label: 'swiftc',
      request: request,
    );
    await _postProcessLinkedBinary(request);
  }

  Future<void> _linkMachO(
    NativeTargetRequest request, {
    required List<String> objectFiles,
    required String spillDir,
    required List<String> expandedFrameworkDirs,
  }) async {
    final paths = runner.host.paths.context;

    final String executable;
    final List<String> args;
    final String toolName;
    final String label;

    if (request.linkerMode == NativeLinkerMode.directLd64Lld) {
      executable = toolchain.ld64Lld;
      toolName = 'ld64.lld';
      label = 'ld64.lld';
      args = buildDirectLldLinkArguments(
        toolchain: toolchain,
        request: request,
        objectFiles: objectFiles,
        expandedFrameworkDirs: expandedFrameworkDirs,
        paths: paths,
      );
    } else {
      final useSwiftDriver =
          request.swiftFiles.isNotEmpty || request.linksSwift;
      final useCxxDriver =
          !useSwiftDriver &&
          (request.cxxFiles.isNotEmpty || request.objcxxFiles.isNotEmpty);
      if (useSwiftDriver) {
        final swiftc = toolchain.swiftc;
        if (swiftc == null || swiftc.isEmpty) {
          throw _error(
            'Missing swiftc linker driver for "${request.targetName}".',
          );
        }
        executable = swiftc;
        toolName = 'swiftc-link';
        label = 'swiftc';
      } else if (useCxxDriver && toolchain.clangxx != null) {
        executable = toolchain.clangxx!;
        toolName = 'clang++-link';
        label = 'clang++';
      } else {
        final clang = toolchain.clang;
        if (clang == null || clang.isEmpty) {
          throw _error(
            'Missing clang linker driver for "${request.targetName}".',
          );
        }
        executable = clang;
        toolName = 'clang-link';
        label = 'clang';
      }
      args = _buildDriverLinkArguments(
        request,
        objectFiles: objectFiles,
        expandedFrameworkDirs: expandedFrameworkDirs,
        useSwiftDriver: useSwiftDriver,
        paths: paths,
      );
    }

    await _runLinkWithDiagnostics(
      executable,
      args,
      spillDir: spillDir,
      toolName: toolName,
      workingDirectory: request.workingDirectory,
      label: label,
      request: request,
    );
    await _postProcessLinkedBinary(request);
  }

  List<String> _buildDriverLinkArguments(
    NativeTargetRequest request, {
    required List<String> objectFiles,
    required List<String> expandedFrameworkDirs,
    required bool useSwiftDriver,
    required p.Context paths,
  }) {
    final triple = toolchain.buildPlatform.buildTriple(
      request.minimumOsVersion,
    );
    final args = <String>[];
    if (useSwiftDriver) {
      args.addAll(['-sdk', toolchain.sdkPath, '-target', triple]);
      if (toolchain.swiftResourceDir case final resourceDir?) {
        args.addAll(['-resource-dir', resourceDir]);
      }
      args.add('-use-ld=${toolchain.ld64Lld}');
      if (request.useObjectRuntimeAutolinking &&
          request.swiftFiles.isNotEmpty &&
          request.swiftCompilationMode == SwiftCompilationMode.twoStep) {
        args.addAll(['-runtime-compatibility-version', 'none']);
        if (request.orderedRuntimeInputs.isEmpty) {
          args.add('-lSystem');
        } else {
          for (final input in [...request.orderedRuntimeInputs, '-lSystem']) {
            args.addAll(['-Xlinker', input]);
          }
        }
      }
      if (request.productKind == NativeTargetProductKind.framework ||
          request.productKind == NativeTargetProductKind.dynamicLibrary) {
        args.add('-emit-library');
      }
    } else {
      args.addAll([
        '-target',
        triple,
        '-arch',
        'arm64',
        '-isysroot',
        toolchain.sdkPath,
        '-fuse-ld=${toolchain.ld64Lld}',
      ]);
      if (request.productKind == NativeTargetProductKind.framework ||
          request.productKind == NativeTargetProductKind.dynamicLibrary) {
        args.add('-shared');
      }
    }

    args.addAll([
      '-Xlinker',
      '-arch',
      '-Xlinker',
      'arm64',
      '-Xlinker',
      '-platform_version',
      '-Xlinker',
      toolchain.buildPlatform.linkerPlatform,
      '-Xlinker',
      request.minimumOsVersion,
      '-Xlinker',
      toolchain.sdkVersion,
    ]);

    if (toolchain.compilerRtLibrary case final rt?) {
      if (useSwiftDriver) {
        args.addAll(['-Xlinker', rt]);
      } else {
        args.add(rt);
      }
    }

    if (_shouldLinkObjc(request)) {
      args.addAll(['-Xlinker', '-ObjC']);
    }

    for (final rpath in _resolvedRuntimeSearchPaths(request)) {
      args.addAll(['-Xlinker', '-rpath', '-Xlinker', rpath]);
    }

    _appendDriverProductFlags(args, request, paths: paths);

    args.addAll(objectFiles);

    for (final dir in request.librarySearchPaths) {
      args.addAll(['-L', dir]);
    }
    for (final dir in expandedFrameworkDirs) {
      args.addAll(['-F', dir]);
    }

    for (final framework in _frameworks(request)) {
      args.addAll(['-framework', _frameworkName(framework, paths)]);
    }
    for (final framework in request.weakFrameworks) {
      args.addAll([
        '-Xlinker',
        '-weak_framework',
        '-Xlinker',
        _frameworkName(framework, paths),
      ]);
    }
    for (final framework in request.neededFrameworks) {
      args.addAll([
        '-Xlinker',
        '-F',
        '-Xlinker',
        paths.dirname(framework),
        '-Xlinker',
        '-needed_framework',
        '-Xlinker',
        _frameworkName(framework, paths),
      ]);
    }

    for (final library in _libraries(request)) {
      if (library.startsWith('-l') || _isPathLibrary(library)) {
        args.add(library);
      } else {
        args.add('-l$library');
      }
    }

    if (useSwiftDriver &&
        (request.forceLinkCpp ||
            request.cxxFiles.isNotEmpty ||
            request.objcxxFiles.isNotEmpty) &&
        !_alreadyLinksCxx(request)) {
      args.add('-lc++');
    }

    for (final inputPath in request.linkerInputPaths) {
      args.addAll(['-Xlinker', inputPath]);
    }

    args.addAll(
      _normalizeLinkerFlags(
        request.otherLdFlags,
        useSwiftDriver: useSwiftDriver,
      ),
    );
    args.addAll(['-o', request.outputBinaryPath]);
    return args;
  }

  Future<void> _runLinkWithDiagnostics(
    String executable,
    List<String> args, {
    required String spillDir,
    required String toolName,
    required String? workingDirectory,
    required String label,
    required NativeTargetRequest request,
  }) async {
    Future<void> invoke() => _runChecked(
      executable,
      args,
      spillDir: spillDir,
      toolName: toolName,
      workingDirectory: workingDirectory,
      label: label,
    );

    final sdkBundle = toolchain.sdkBundlePath;
    if (request.explainTbdFailures && sdkBundle != null) {
      await TbdLinkerDiagnostic.explainFailures(
        bundle: sdkBundle,
        wrap: _error,
        invoke,
      );
    } else {
      await invoke();
    }
  }

  Future<void> _postProcessLinkedBinary(NativeTargetRequest request) async {
    final fs = runner.host.fileSystem;
    final outputFile = fs.file(request.outputBinaryPath);
    if (!outputFile.existsSync()) {
      throw _error(
        'Expected linked Mach-O binary at ${request.outputBinaryPath}, but it '
        'was not created.',
      );
    }
    if (request.validateMachO64Header) {
      MachOValidator(fs).validate64BitExecutable(request.outputBinaryPath);
    }
    if (request.matchAppleDylibList) {
      final names = ExplicitDylibNames(
        sdkPath: toolchain.sdkPath,
        fileSystem: fs,
        paths: runner.host.paths.context,
      );
      final matched = matchAppleDylibList(
        await outputFile.readAsBytes(),
        explicit: names.resolve([
          ..._normalizeLinkerFlags(request.otherLdFlags, useSwiftDriver: false),
          ...request.linkOrder,
          for (final framework in [
            ...request.linkedFrameworks,
            ...request.weakFrameworks,
            ...request.neededFrameworks,
          ]) ...[
            '-framework',
            _frameworkName(framework, runner.host.paths.context),
          ],
          for (final library in request.linkedLibraries)
            if (_isPathLibrary(library) || library.startsWith('-l'))
              library
            else
              '-l$library',
          ...request.linkerInputPaths,
          // The order in which Xcode's clang driver appends them.
          ...const ['-framework', 'Foundation', '-lobjc'],
          if (request.forceLinkCpp ||
              request.cxxFiles.isNotEmpty ||
              request.objcxxFiles.isNotEmpty)
            '-lc++',
          '-lSystem',
        ]),
        readStub: names.readStub,
        movedSwiftLibraries: names.swiftLibraries(),
      );
      if (matched != null) await outputFile.writeAsBytes(matched, flush: true);
    }
    if (runner.host.paths.context.style == p.Style.windows) {
      final output = fs.file(request.outputBinaryPath);
      final bytes = await output.readAsBytes();
      if (repairWindowsSwiftRpath(bytes)) {
        await output.writeAsBytes(bytes, flush: true);
      }
    }
    if (request.alignMachOLinkedit) {
      await AppleNativeHelpers.alignMachOFile(
        request.outputBinaryPath,
        fileSystem: fs,
        log: runner.log,
      );
    }
    runner.makeExecutable(request.outputBinaryPath);
  }

  /// On Windows, swift-driver writes the `/usr/lib/swift` runtime search path
  /// as `\usr\lib\swift`, which dyld cannot resolve. Fixes it in place and
  /// returns whether [bytes] changed.
  @visibleForTesting
  static bool repairWindowsSwiftRpath(Uint8List bytes) {
    const lcRpath = 0x8000001c;
    const broken = r'\usr\lib\swift';
    if (bytes.length < MachOConstants.headerSize64 ||
        ByteData.sublistView(bytes).getUint32(0, Endian.little) !=
            MachOConstants.magic64) {
      return false;
    }
    final file = MachOFile.parse(
      bytes,
      invalid: (message) => throw FormatException(message),
    );
    var changed = false;
    for (final command in file.commands) {
      if (command.type != lcRpath || command.size <= 12) continue;
      final start =
          command.offset +
          file.data.getUint32(command.offset + 8, Endian.little);
      final path = file.nullTerminatedString(
        start,
        command.offset + command.size,
        'rpath is not null-terminated',
      );
      if (path != broken) continue;
      bytes.setAll(start, broken.replaceAll(r'\', '/').codeUnits);
      changed = true;
    }
    return changed;
  }

  static void _appendDriverProductFlags(
    List<String> args,
    NativeTargetRequest request, {
    required p.Context paths,
  }) {
    if (request.deadStrip) {
      for (final flag in _deadStripFlags) {
        args.addAll(['-Xlinker', flag]);
      }
    }
    switch (request.productKind) {
      case NativeTargetProductKind.application:
      case NativeTargetProductKind.staticLibrary:
        break;
      case NativeTargetProductKind.framework:
        args.addAll([
          '-Xlinker',
          '-install_name',
          '-Xlinker',
          '@rpath/${request.productName}.framework/${request.productName}',
        ]);
      case NativeTargetProductKind.dynamicLibrary:
        final dylibFilename = paths.basename(request.outputBinaryPath);
        args.addAll([
          '-Xlinker',
          '-install_name',
          '-Xlinker',
          '@rpath/$dylibFilename',
        ]);
      case NativeTargetProductKind.appExtension:
        // As Xcode links every extension, one with a Swift `@main` (WidgetKit,
        // ExtensionKit) included: NSExtensionMain sets the process up and then
        // calls `main`. Started at `main` itself, ExtensionFoundation traps.
        args.addAll([
          '-Xlinker',
          '-application_extension',
          '-Xlinker',
          '-e',
          '-Xlinker',
          '_NSExtensionMain',
        ]);
    }
  }

  static bool _shouldLinkObjc(NativeTargetRequest request) {
    if (request.linkObjcFlag case final explicit?) return explicit;
    return request.linksSwift ||
        request.swiftFiles.isNotEmpty ||
        request.objcFiles.isNotEmpty ||
        request.objcxxFiles.isNotEmpty;
  }

  static List<String> _resolvedRuntimeSearchPaths(NativeTargetRequest request) {
    final rpaths = <String>[];
    final seen = <String>{};

    void addRpath(String rpath) {
      if (rpath.isNotEmpty && seen.add(rpath)) {
        rpaths.add(rpath);
      }
    }

    for (final rpath in request.runtimeSearchPaths) {
      addRpath(rpath);
    }

    switch (request.productKind) {
      case NativeTargetProductKind.application:
        addRpath('@executable_path/Frameworks');
      case NativeTargetProductKind.appExtension:
        addRpath('@executable_path/../../Frameworks');
      case NativeTargetProductKind.framework:
      case NativeTargetProductKind.dynamicLibrary:
        addRpath('@executable_path/Frameworks');
        addRpath('@loader_path/Frameworks');
      case NativeTargetProductKind.staticLibrary:
        break;
    }

    return rpaths;
  }

  static List<String> _frameworks(NativeTargetRequest request) => [
    ...request.linkedFrameworks,
    ...request.autolinkedFrameworks,
    if (request.matchAppleDylibList &&
        !request.linkedFrameworks.contains('Foundation'))
      'Foundation',
  ];

  static List<String> _libraries(NativeTargetRequest request) => [
    ...request.linkedLibraries,
    if (request.matchAppleDylibList &&
        !request.linkedLibraries.contains('objc'))
      'objc',
  ];

  static String _frameworkName(String raw, p.Context paths) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('.framework')) {
      return paths.basenameWithoutExtension(trimmed);
    }
    return trimmed;
  }

  static bool _isPathLibrary(String lib) =>
      lib.endsWith('.a') ||
      lib.endsWith('.dylib') ||
      lib.endsWith('.tbd') ||
      lib.contains('/') ||
      lib.contains(r'\');

  static bool _isLibraryOrFramework(NativeTargetProductKind kind) =>
      kind == NativeTargetProductKind.framework ||
      kind == NativeTargetProductKind.staticLibrary ||
      kind == NativeTargetProductKind.dynamicLibrary;

  static String _normalizeCLanguageStandard(String raw) {
    final trimmed = raw.trim().toLowerCase();
    return switch (trimmed) {
      'compiler-default' => 'gnu11',
      'ansi' => 'c89',
      _ => trimmed,
    };
  }

  static String _normalizeCxxLanguageStandard(String raw) {
    final trimmed = raw.trim().toLowerCase();
    return switch (trimmed) {
      'compiler-default' => 'gnu++17',
      _ => trimmed,
    };
  }

  static bool _alreadyLinksCxx(NativeTargetRequest request) {
    for (final lib in request.linkedLibraries) {
      final trimmed = lib.trim();
      if (trimmed == 'c++' || trimmed == '-lc++' || trimmed == 'libc++.tbd') {
        return true;
      }
    }
    return request.orderedRuntimeInputs.contains('-lc++') ||
        request.otherLdFlags.contains('-lc++');
  }

  static List<String> _normalizeLinkerFlags(
    List<String> flags, {
    required bool useSwiftDriver,
  }) {
    if (!useSwiftDriver) return flags;
    const directTwoArg = <String>{
      '-F',
      '-L',
      '-l',
      '-framework',
      '-Xclang-linker',
    };
    const linkerTwoArg = <String>{
      '-weak_framework',
      '-force_load',
      '-rpath',
      '-e',
      '-install_name',
      '-undefined',
      '-u',
      '-exported_symbols_list',
      '-unexported_symbols_list',
      '-exported_symbol',
      '-unexported_symbol',
      '-reexported_symbols_list',
      '-allowable_client',
      '-sub_library',
      '-sub_umbrella',
      '-reexport_framework',
      '-reexport_library',
      '-weak_library',
      '-lazy_framework',
      '-lazy_library',
      '-needed_framework',
      '-needed_library',
      '-upward_framework',
      '-upward_library',
      '-compatibility_version',
      '-current_version',
      '-bundle_loader',
      '-umbrella',
      '-client_name',
      '-filelist',
      '-dependency_info',
      '-map',
      '-order_file',
      '-pagezero_size',
      '-segalign',
      '-stack_size',
      '-dyld_env',
      '-add_ast_path',
      '-init',
      '-arch',
      '-syslibroot',
    };
    const linkerThreeArg = <String>{'-alias'};
    const linkerFourArg = <String>{
      '-sectcreate',
      '-platform_version',
      '-segprot',
    };
    const directSingleFlags = <String>{
      '-emit-library',
      '-static-stdlib',
      '-static-executable',
      '-nostdlib',
      '-no-stdlib-rpath',
      '-g',
      '-v',
    };

    final normalized = <String>[];
    for (var i = 0; i < flags.length; i++) {
      final flag = flags[i];
      if (flag.startsWith('-Wl,')) {
        for (final part in flag.substring(4).split(',')) {
          if (part.isNotEmpty) {
            normalized.addAll(['-Xlinker', part]);
          }
        }
        continue;
      }
      if (flag == '-Xlinker' && i + 1 < flags.length) {
        normalized.addAll(['-Xlinker', flags[++i]]);
        continue;
      }
      if (directTwoArg.contains(flag) && i + 1 < flags.length) {
        normalized.addAll([flag, flags[++i]]);
        continue;
      }
      if (linkerFourArg.contains(flag) && i + 3 < flags.length) {
        normalized.addAll([
          '-Xlinker',
          flag,
          '-Xlinker',
          flags[++i],
          '-Xlinker',
          flags[++i],
          '-Xlinker',
          flags[++i],
        ]);
        continue;
      }
      if (linkerThreeArg.contains(flag) && i + 2 < flags.length) {
        normalized.addAll([
          '-Xlinker',
          flag,
          '-Xlinker',
          flags[++i],
          '-Xlinker',
          flags[++i],
        ]);
        continue;
      }
      if (linkerTwoArg.contains(flag) && i + 1 < flags.length) {
        normalized.addAll(['-Xlinker', flag, '-Xlinker', flags[++i]]);
        continue;
      }
      if (directSingleFlags.contains(flag) ||
          flag.startsWith('-F') ||
          flag.startsWith('-L') ||
          flag.startsWith('-l') ||
          flag.startsWith('-use-ld=') ||
          flag.startsWith('-sanitize')) {
        normalized.add(flag);
        continue;
      }
      if (flag.startsWith('-')) {
        normalized.addAll(['-Xlinker', flag]);
        continue;
      }
      normalized.add(flag);
    }
    return normalized;
  }

  Future<void> _runChecked(
    String executable,
    List<String> rawArguments, {
    required String spillDir,
    required String toolName,
    required String? workingDirectory,
    required String label,
  }) async {
    final spiller = toolchain.commandLineSpiller;
    final arguments = spiller == null
        ? rawArguments
        : await spiller.spillIfNeeded(
            rawArguments,
            scratchDirectory: spillDir,
            toolName: toolName,
          );
    runner.log.logTrace('$label: $executable ${arguments.join(' ')}');
    if (_runCommand case final customRunner?) {
      await customRunner(
        executable,
        arguments,
        toolName: toolName,
        label: label,
        workingDirectory: workingDirectory,
      );
      return;
    }
    final result = await runner.run(
      executable,
      arguments,
      workingDirectory: workingDirectory,
    );
    if (result.exitCode != 0) {
      final details = [
        if (result.stderr.trim().isNotEmpty) result.stderr.trim(),
        if (result.stdout.trim().isNotEmpty) result.stdout.trim(),
      ].join('\n');
      throw _error(
        '$label failed (exit ${result.exitCode}) running $executable'
        '${details.isEmpty ? '' : ':\n$details'}',
      );
    }
  }
}
