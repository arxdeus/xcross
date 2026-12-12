// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_toolchain.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';

/// Supported Xcode native product types compiled by [NativeTargetCompiler].
@internal
enum NativeTargetProductKind {
  application,
  framework,
  staticLibrary,
  dynamicLibrary,
  appExtension,
}

/// Complete compilation and linking request for a single Xcode/native target.
@internal
final class NativeTargetRequest {
  const NativeTargetRequest({
    required this.targetName,
    required this.productName,
    required this.moduleName,
    required this.productKind,
    required this.minimumOsVersion,
    required this.configuration,
    required this.intermediatesDir,
    required this.outputBinaryPath,
    this.moduleOutputDir,
    this.swiftFiles = const [],
    this.objcFiles = const [],
    this.objcxxFiles = const [],
    this.cFiles = const [],
    this.cxxFiles = const [],
    this.bridgingHeader,
    this.swiftVersion,
    this.objcArcEnabled = true,
    this.modulesEnabled = true,
    this.alwaysSearchUserPaths = false,
    this.headerSearchPaths = const [],
    this.userHeaderSearchPaths = const [],
    this.frameworkSearchPaths = const [],
    this.swiftIncludePaths = const [],
    this.librarySearchPaths = const [],
    this.preprocessorDefinitions = const [],
    this.swiftConditions = const [],
    this.otherCFlags = const [],
    this.otherCxxFlags = const [],
    this.otherSwiftFlags = const [],
    this.otherLdFlags = const [],
    this.linkedLibraries = const [],
    this.linkedFrameworks = const [],
    this.weakFrameworks = const [],
    this.runtimeSearchPaths = const [],
    this.macroServerArguments = const [],
    this.cLanguageStandard,
    this.cxxLanguageStandard,
    this.workingDirectory,
    this.linkObjcFlag = false,
    this.linksSwift = false,
  });

  final String targetName;
  final String productName;
  final String moduleName;
  final NativeTargetProductKind productKind;
  final String minimumOsVersion;
  final SwiftConfiguration configuration;
  final String intermediatesDir;
  final String outputBinaryPath;
  final String? moduleOutputDir;
  final List<String> swiftFiles;
  final List<String> objcFiles;
  final List<String> objcxxFiles;
  final List<String> cFiles;
  final List<String> cxxFiles;
  final String? bridgingHeader;
  final String? swiftVersion;
  final bool objcArcEnabled;
  final bool modulesEnabled;
  final bool alwaysSearchUserPaths;
  final List<String> headerSearchPaths;
  final List<String> userHeaderSearchPaths;
  final List<String> frameworkSearchPaths;
  final List<String> swiftIncludePaths;
  final List<String> librarySearchPaths;
  final List<String> preprocessorDefinitions;
  final List<String> swiftConditions;
  final List<String> otherCFlags;
  final List<String> otherCxxFlags;
  final List<String> otherSwiftFlags;
  final List<String> otherLdFlags;
  final List<String> linkedLibraries;
  final List<String> linkedFrameworks;
  final List<String> weakFrameworks;
  final List<String> runtimeSearchPaths;
  final List<String> macroServerArguments;
  final String? cLanguageStandard;
  final String? cxxLanguageStandard;
  final String? workingDirectory;
  final bool linkObjcFlag;
  final bool linksSwift;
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
  NativeTargetCompiler({required this.runner, required this.toolchain});

  final ProcessRunner<T> runner;
  final SwiftToolchain<T> toolchain;

  /// Compiles all source files in [request] and produces [request.outputBinaryPath].
  Future<NativeTargetOutput> compileAndLink(NativeTargetRequest request) async {
    final host = runner.host;
    final fs = host.fileSystem;
    final paths = host.paths.context;

    final objectsDir = paths.join(request.intermediatesDir, 'objects');
    final moduleCacheDir = paths.join(request.intermediatesDir, 'module-cache');
    final spillDir = paths.join(request.intermediatesDir, 'args');
    final generatedHeaderDir = paths.join(
      request.intermediatesDir,
      'generated-headers',
    );
    fs.directory(objectsDir).createSync(recursive: true);
    fs.directory(moduleCacheDir).createSync(recursive: true);
    fs.directory(spillDir).createSync(recursive: true);
    fs.directory(generatedHeaderDir).createSync(recursive: true);
    fs.file(request.outputBinaryPath).parent.createSync(recursive: true);

    final objectFiles = <String>[];
    String? swiftModulePath;
    String? generatedHeaderPath;

    final hasObjcSources =
        request.objcFiles.isNotEmpty || request.objcxxFiles.isNotEmpty;
    final hasAnyCStyleSources =
        hasObjcSources ||
        request.cFiles.isNotEmpty ||
        request.cxxFiles.isNotEmpty;

    final expandedFrameworkDirs = _allFrameworkSearchDirs(request);

    if (request.swiftFiles.isNotEmpty) {
      final (swiftObjs, emittedModule, emittedHeader) = await _compileSwift(
        request,
        objectsDir: objectsDir,
        moduleCacheDir: moduleCacheDir,
        spillDir: spillDir,
        generatedHeaderDir: generatedHeaderDir,
        expandedFrameworkDirs: expandedFrameworkDirs,
        needsObjcHeader:
            hasAnyCStyleSources || _isLibraryOrFramework(request.productKind),
        needsSwiftModule:
            hasAnyCStyleSources ||
            request.moduleOutputDir != null ||
            _isLibraryOrFramework(request.productKind),
      );
      objectFiles.addAll(swiftObjs);
      swiftModulePath = emittedModule;
      generatedHeaderPath = emittedHeader;
    }

    var objectIndex = 0;
    Future<void> compileCUnits(
      List<String> sources, {
      required String language,
      required bool useCxx,
      required bool objcArc,
    }) async {
      for (final source in sources) {
        final stem = paths.basename(source);
        final objPath = paths.join(objectsDir, '${objectIndex++}_$stem.o');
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

    if (objectFiles.isEmpty) {
      throw XcrossError(
        'Target "${request.targetName}" has no compilable Swift, Objective-C, '
        'C, or C++ sources.',
      );
    }

    if (request.productKind == NativeTargetProductKind.staticLibrary) {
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
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final triple = toolchain.target.buildPlatform.buildTriple(
      request.minimumOsVersion,
    );
    final swiftFiles = request.swiftFiles;
    final hasMainSwift = swiftFiles.any(
      (file) => paths.basename(file) == 'main.swift',
    );

    final emitModuleDir = request.moduleOutputDir ?? request.intermediatesDir;
    fs.directory(emitModuleDir).createSync(recursive: true);
    final swiftModulePath = needsSwiftModule
        ? paths.join(emitModuleDir, '${request.moduleName}.swiftmodule')
        : null;
    final objcHeaderPath = needsObjcHeader
        ? paths.join(generatedHeaderDir, '${request.moduleName}-Swift.h')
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
        '${request.moduleName}-output-file-map.json',
      );
      await fs
          .file(mapPath)
          .writeAsString(jsonEncode(outputFileMap), flush: true);
      args.addAll(['-output-file-map', mapPath]);
    }

    args.addAll([
      '-sdk',
      toolchain.sdkPath,
      '-target',
      triple,
      '-resource-dir',
      toolchain.swiftResourceDir,
      '-module-name',
      request.moduleName,
      '-module-cache-path',
      moduleCacheDir,
    ]);

    if (!hasMainSwift) {
      args.add('-parse-as-library');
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

    final swiftVersion = SwiftBuildHelpers.normalizeSwiftVersion(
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

    if (request.configuration == SwiftConfiguration.debug) {
      args.addAll(['-Onone', '-g']);
    } else {
      args.add('-O');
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
    if (toolchain.clangBuiltinsDir case final builtins?) {
      args.addAll(['-Xcc', '-isystem', '-Xcc', builtins]);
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
      toolchain.swiftc,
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
    final compiler = useCxx ? toolchain.clangxx : toolchain.clang;
    final triple = toolchain.target.buildPlatform.buildTriple(
      request.minimumOsVersion,
    );

    final args = <String>[
      '-x',
      language,
      '-target',
      triple,
      '-arch',
      'arm64',
      '-isysroot',
      toolchain.sdkPath,
    ];

    if (objcArc) {
      args.add('-fobjc-arc');
    } else if (language.startsWith('objective-c')) {
      args.add('-fno-objc-arc');
    }

    if (request.modulesEnabled) {
      args.addAll(['-fmodules', '-fmodule-cache-path=$moduleCacheDir']);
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

    if (request.configuration == SwiftConfiguration.debug) {
      args.addAll(['-O0', '-g']);
    } else {
      args.add('-Os');
    }

    for (final def in request.preprocessorDefinitions) {
      args.add(def.startsWith('-D') ? def : '-D$def');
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

    args.addAll(request.otherCFlags);
    if (useCxx) {
      args.addAll(request.otherCxxFlags);
    }

    args.addAll(['-c', sourcePath, '-o', outputObjPath]);

    await _runChecked(
      compiler,
      args,
      spillDir: spillDir,
      toolName: useCxx ? 'clang++' : 'clang',
      workingDirectory: request.workingDirectory,
      label: 'Compiling ${runner.host.paths.context.basename(sourcePath)}',
    );
  }

  Future<void> _archiveStaticLibrary(
    NativeTargetRequest request, {
    required List<String> objectFiles,
    required String spillDir,
  }) async {
    final outputFile = runner.host.fileSystem.file(request.outputBinaryPath);
    if (outputFile.existsSync()) {
      outputFile.deleteSync();
    }

    await _runChecked(
      toolchain.llvmAr,
      ['rcs', request.outputBinaryPath, ...objectFiles],
      spillDir: spillDir,
      toolName: 'llvm-ar',
      workingDirectory: request.workingDirectory,
      label: 'Archiving static library ${request.productName}',
    );
  }

  Future<void> _linkMachO(
    NativeTargetRequest request, {
    required List<String> objectFiles,
    required String spillDir,
    required List<String> expandedFrameworkDirs,
  }) async {
    final paths = runner.host.paths.context;
    final fs = runner.host.fileSystem;
    final triple = toolchain.target.buildPlatform.buildTriple(
      request.minimumOsVersion,
    );

    final useSwiftDriver = request.swiftFiles.isNotEmpty || request.linksSwift;
    final useCxxDriver =
        !useSwiftDriver &&
        (request.cxxFiles.isNotEmpty || request.objcxxFiles.isNotEmpty);
    final driver = useSwiftDriver
        ? toolchain.swiftc
        : (useCxxDriver ? toolchain.clangxx : toolchain.clang);

    final args = <String>[];
    if (useSwiftDriver) {
      args.addAll([
        '-sdk',
        toolchain.sdkPath,
        '-target',
        triple,
        '-resource-dir',
        toolchain.swiftResourceDir,
        '-use-ld=${toolchain.ld64Lld}',
      ]);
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
      toolchain.target.linkerPlatform,
      '-Xlinker',
      request.minimumOsVersion,
      '-Xlinker',
      toolchain.sdkVersion,
      '-Xlinker',
      '-dead_strip',
    ]);

    if (toolchain.compilerRtLibrary case final rt?) {
      args.add(rt);
    }

    final needsObjcFlag =
        request.linkObjcFlag ||
        request.linksSwift ||
        request.swiftFiles.isNotEmpty ||
        request.objcFiles.isNotEmpty ||
        request.objcxxFiles.isNotEmpty;
    if (needsObjcFlag) {
      args.addAll(['-Xlinker', '-ObjC']);
    }

    final rpaths = _resolvedRuntimeSearchPaths(request);
    for (final rpath in rpaths) {
      args.addAll(['-Xlinker', '-rpath', '-Xlinker', rpath]);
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
        args.addAll(['-Xlinker', '-application_extension']);
        final hasEntryPoint = SwiftBuildHelpers.hasExplicitEntryPoint(
          swiftFiles: request.swiftFiles,
          cStyleFiles: [
            ...request.objcFiles,
            ...request.objcxxFiles,
            ...request.cFiles,
            ...request.cxxFiles,
          ],
          fileSystem: fs,
          paths: paths,
        );
        if (!hasEntryPoint) {
          args.addAll(['-Xlinker', '-e', '-Xlinker', '_NSExtensionMain']);
        }
    }

    args.addAll(objectFiles);

    for (final dir in request.librarySearchPaths) {
      args.addAll(['-L', dir]);
    }
    for (final dir in expandedFrameworkDirs) {
      args.addAll(['-F', dir]);
    }

    for (final framework in request.linkedFrameworks) {
      final name = _frameworkName(framework, paths);
      args.addAll(['-framework', name]);
    }
    for (final framework in request.weakFrameworks) {
      final name = _frameworkName(framework, paths);
      args.addAll(['-Xlinker', '-weak_framework', '-Xlinker', name]);
    }

    for (final library in request.linkedLibraries) {
      if (library.startsWith('-l')) {
        args.add(library);
      } else if (_isPathLibrary(library)) {
        args.add(library);
      } else {
        args.add('-l$library');
      }
    }

    if (useSwiftDriver &&
        (request.cxxFiles.isNotEmpty || request.objcxxFiles.isNotEmpty) &&
        !_alreadyLinksCxx(request)) {
      args.add('-lc++');
    }

    args.addAll(
      _normalizeLinkerFlags(
        request.otherLdFlags,
        useSwiftDriver: useSwiftDriver,
      ),
    );
    args.addAll(['-o', request.outputBinaryPath]);

    await _runChecked(
      driver,
      args,
      spillDir: spillDir,
      toolName: useSwiftDriver ? 'swiftc-link' : 'clang-link',
      workingDirectory: request.workingDirectory,
      label: 'Linking ${request.productName}',
    );

    final outputFile = fs.file(request.outputBinaryPath);
    if (!outputFile.existsSync()) {
      throw XcrossError(
        'Expected linked Mach-O binary at ${request.outputBinaryPath}, but it '
        'was not created.',
      );
    }

    await SwiftBuildHelpers.alignMachOFile(
      request.outputBinaryPath,
      fileSystem: fs,
      log: runner.log,
    );
    runner.makeExecutable(request.outputBinaryPath);
  }

  List<String> _allFrameworkSearchDirs(NativeTargetRequest request) {
    final paths = runner.host.paths.context;
    final dirs = <String>[];
    final seen = <String>{};

    void addDir(String dir) {
      if (dir.isEmpty) return;
      final normalized = paths.normalize(dir);
      if (seen.add(normalized)) dirs.add(normalized);
    }

    for (final dir in request.frameworkSearchPaths) {
      addDir(dir);
    }
    for (final fw in [...request.linkedFrameworks, ...request.weakFrameworks]) {
      if (fw.endsWith('.framework') || fw.contains('/') || fw.contains(r'\')) {
        addDir(paths.dirname(fw));
      }
    }
    if (toolchain.subframeworksDir case final subfw?) {
      addDir(subfw);
    }
    return dirs;
  }

  List<String> _resolvedRuntimeSearchPaths(NativeTargetRequest request) {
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

  String _frameworkName(String raw, p.Context paths) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('.framework')) {
      return paths.basenameWithoutExtension(trimmed);
    }
    return trimmed;
  }

  bool _isPathLibrary(String lib) =>
      lib.endsWith('.a') ||
      lib.endsWith('.dylib') ||
      lib.endsWith('.tbd') ||
      lib.contains('/') ||
      lib.contains(r'\');

  bool _isLibraryOrFramework(NativeTargetProductKind kind) =>
      kind == NativeTargetProductKind.framework ||
      kind == NativeTargetProductKind.staticLibrary ||
      kind == NativeTargetProductKind.dynamicLibrary;

  String _normalizeCLanguageStandard(String raw) {
    final trimmed = raw.trim().toLowerCase();
    return switch (trimmed) {
      'compiler-default' => 'gnu11',
      'ansi' => 'c89',
      _ => trimmed,
    };
  }

  String _normalizeCxxLanguageStandard(String raw) {
    final trimmed = raw.trim().toLowerCase();
    return switch (trimmed) {
      'compiler-default' => 'gnu++17',
      _ => trimmed,
    };
  }

  bool _alreadyLinksCxx(NativeTargetRequest request) {
    for (final lib in request.linkedLibraries) {
      final trimmed = lib.trim();
      if (trimmed == 'c++' || trimmed == '-lc++' || trimmed == 'libc++.tbd') {
        return true;
      }
    }
    return request.otherLdFlags.any((f) => f == '-lc++');
  }

  List<String> _normalizeLinkerFlags(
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
    final arguments = await toolchain.commandLineSpiller.spillIfNeeded(
      rawArguments,
      scratchDirectory: spillDir,
      toolName: toolName,
    );
    runner.log.logTrace('$label: $executable ${arguments.join(' ')}');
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
      throw XcrossError(
        '$label failed (exit ${result.exitCode}) running $executable'
        '${details.isEmpty ? '' : ':\n$details'}',
      );
    }
  }
}
