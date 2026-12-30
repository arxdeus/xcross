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
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cocoapods/pod_aggregate.dart';
import 'package:xcross/src/shared/cocoapods/pod_binaries.dart';
import 'package:xcross/src/shared/cocoapods/pod_module_maps.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swiftpm/clang_modules.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

part 'pod_compile_headers.dart';

/// Archive only the native dependencies of the selected CocoaPods aggregate.
Future<PodProducts> buildPods<T extends PlatformHostInterface>({
  required SwiftAppTarget<T> platform,
  required ProcessRunner<T> runner,
  required NativeTargetCompiler<T> compiler,
  required String directory,
  required String appTarget,
  required String configuration,
  required String minimumOs,
  required String output,
  PbxProject? installedProject,
  String enginePod = 'Flutter',
  List<String> frameworkSearchPaths = const [],
  List<String> macroArgs = const [],
}) async {
  final fs = runner.host.fileSystem;
  final paths = runner.host.paths.context;
  final root = paths.absolute(directory, 'Pods');
  final file = paths.join(root, 'Pods.xcodeproj', 'project.pbxproj');
  final project =
      installedProject ?? PbxProjectReader(fs, paths).parseFile(file);
  if (project == null) {
    throw XcrossError('Cannot read CocoaPods project: $file');
  }
  final aggregate = podAggregate(project, appTarget);
  if (aggregate == null) {
    throw XcrossError('Cannot select Pods-$appTarget in $file');
  }
  final binaries = podBinaries(
    platform: platform,
    project: project,
    root: root,
    aggregateId: aggregate.id,
    enginePod: enginePod,
    configuration: configuration,
  );
  final out = paths.absolute(output);
  final modulesDir = paths.join(out, 'modules');
  final include = paths.join(out, 'include');
  fs.directory(modulesDir).createSync(recursive: true);
  final headers = {
    include,
    paths.join(root, 'Headers', 'Public'),
    ...binaries.headerPaths,
  };
  // Where each module's public headers are flattened. Their real files import
  // each other by name across folders, which resolves only there. Searched
  // last, so a pod's own headers win over another pod's of the same name.
  final flattened = <String>[];
  final libraries = <String>[];
  final modules = <String, String>{};
  final maps = [...binaries.moduleMaps];
  final frameworks = {...frameworkSearchPaths, ...binaries.frameworkPaths};
  final sdk = compiler.toolchain.buildPlatform.sdkName;
  final sdkHeaders = _headerNames(
    fs,
    paths,
    paths.join(compiler.toolchain.sdkPath, 'usr', 'include'),
  );
  // A pod header named like the SDK's must not answer <time.h>, or the SDK
  // modules import the pod's and become cyclic.
  bool shadowsSdk(String dir) =>
      _headerNames(fs, paths, dir).any(sdkHeaders.contains);
  final flags = <String>[];
  final linkedFrameworks = <String>{};
  var usesCpp = false;
  for (final id in project.topologicalBuildOrder(aggregate.id)) {
    final target = project.targetById(id)!;
    final name = target.string('name') ?? id;
    if (name == enginePod ||
        project.productTypeOf(target) == PbxProductType.bundle) {
      continue;
    }
    final eval = XcconfigEvaluation(
      configuration: configuration,
      sdk: sdk,
      arch: 'arm64',
      defaults: {
        'SRCROOT': root,
        'SOURCE_ROOT': root,
        'PROJECT_DIR': root,
        'PODS_ROOT': root,
        'TARGET_NAME': name,
        'PRODUCT_NAME': name,
        'BUILD_DIR': out,
        'BUILT_PRODUCTS_DIR': out,
        'CONFIGURATION': configuration,
        'EFFECTIVE_PLATFORM_NAME': '-$sdk',
        'SDKROOT': compiler.toolchain.sdkPath,
      },
      overrides: {'PODS_ROOT': root, 'PODS_CONFIGURATION_BUILD_DIR': out},
      bindEagerly: false,
    );
    final reader = XcconfigFileReader(eval, fs, paths);
    for (final layer in project.configurationLayers(
      target,
      preferredConfiguration: configuration,
      paths: paths,
    )) {
      if (layer.xcconfig case final path?) {
        await reader.read(path, optional: false);
      }
      for (final entry in layer.settings.entries) {
        final value = entry.value;
        // The aggregate archive clears flags intended for the host app.
        // Keep those inherited from its base xcconfig for the final link.
        if (id == aggregate.id && entry.key == 'OTHER_LDFLAGS' && value == '') {
          continue;
        }
        eval.apply('${entry.key} = ${value is List ? value.join(' ') : value}');
      }
    }
    final settings = eval.resolved();
    List<String> list(String key) =>
        SwiftBuildHelpers.splitSettingList(settings[key]);
    List<String> search(String key) => SwiftBuildHelpers.expandSearchPaths(
      list(key),
      fileSystem: fs,
      paths: paths,
      baseDir: root,
    );
    frameworks.addAll(search('FRAMEWORK_SEARCH_PATHS'));
    if (id == aggregate.id) {
      // The aggregate names local products as frameworks or -lFoo. Their
      // archives are already passed by path, but retain SDK dependencies.
      final local = {
        ...modules.keys,
        ...modules.values,
        'Flutter',
        enginePod,
        for (final library in binaries.libraries)
          paths
              .basenameWithoutExtension(library)
              .replaceFirst(RegExp('^lib'), ''),
      };
      final libraryPaths = search('LIBRARY_SEARCH_PATHS');
      final ld = list('OTHER_LDFLAGS');
      for (var i = 0; i < ld.length; i++) {
        final flag = ld[i];
        if ((flag == '-framework' || flag == '-weak_framework') &&
            i + 1 < ld.length) {
          final dep = ld[++i];
          if (!local.contains(dep)) {
            linkedFrameworks.add(dep);
            flags.addAll([flag, dep]);
          }
        } else if (flag.startsWith('-l') && flag.length > 2) {
          final name = flag.substring(2);
          if (local.contains(name)) continue;
          // Resolve only named archives in aggregate search order. Leave
          // SDK libraries (e.g. -lz) to the host linker.
          final archive = libraryPaths
              .map((dir) => paths.join(dir, 'lib$name.a'))
              .where((path) => fs.file(path).existsSync())
              .firstOrNull;
          if (archive == null) {
            flags.add(flag);
          } else {
            libraries.add(archive);
            local.add(name);
          }
        } else {
          flags.add(flag);
        }
      }
      continue;
    }
    final sources = project.sourcesForTarget(id, paths: paths, fileSystem: fs);
    List<String> files(Set<String> extensions) =>
        sources.where((s) => extensions.contains(paths.extension(s))).toList();
    final swift = files({'.swift'});
    final objc = files({'.m'});
    final objcxx = files({'.mm', '.M'});
    final c = files({'.c'});
    final cpp = files({'.cc', '.cpp', '.cxx', '.C'});
    if ([swift, objc, objcxx, c, cpp].every((l) => l.isEmpty)) continue;
    usesCpp |= cpp.isNotEmpty || objcxx.isNotEmpty;
    final module =
        (settings['PRODUCT_MODULE_NAME'] ?? settings['PRODUCT_NAME'] ?? name)
            .replaceAll(RegExp('[^a-zA-Z0-9_]'), '_');
    final work = paths.join(out, 'intermediates', module);
    final podHeaders = project.headersForTarget(id, paths: paths);
    final distribution = settings['BUILD_LIBRARY_FOR_DISTRIBUTION'] == 'YES';
    final map = _prepareHeaders(
      fs,
      paths,
      root,
      include,
      module,
      work,
      podHeaders,
      project.copyFilesPhasesForTarget(id, paths: paths),
      settings['MODULEMAP_FILE'],
      swift.isNotEmpty,
      sdkHeaders: sdkHeaders,
      distribution: distribution,
    );
    // The implicit folders stand in for Xcode's header maps, so a pod that
    // turns those off gets only the search paths it declares. Folders that
    // shadow the SDK resolve quoted includes only.
    final headerMap = settings['USE_HEADERMAP'] != 'NO';
    final moduleDir = paths.join(include, module);
    final quoted = <String>{};
    final ownDirs = <String>{};
    if (headerMap) {
      for (final dir in {
        moduleDir,
        for (final s in sources) paths.dirname(s),
        for (final h in podHeaders) paths.dirname(h.resolvedPath),
      }) {
        (shadowsSdk(dir) ? quoted : ownDirs).add(dir);
      }
    }
    if (map != null) {
      maps.add(map);
      if (ownDirs.contains(moduleDir)) flattened.add(moduleDir);
    }
    final prefix = settings['GCC_PREFIX_HEADER'];
    final cFlags = _compileFlags(list('OTHER_CFLAGS'));
    final cxxFlags = _compileFlags(list('OTHER_CPLUSPLUSFLAGS'));
    final cxxModulesRequested =
        cFlags.contains('-fcxx-modules') || cxxFlags.contains('-fcxx-modules');
    // Like Xcode, keep C++ and ObjC++ includes textual unless a pod opts in.
    // Importing them as modules hides macros from FlexLayout's Yoga headers
    // and builds umbrellas that are not self-contained, such as BoringSSL's.
    if (!cxxModulesRequested) {
      cxxFlags.insert(0, '-fno-cxx-modules');
    }
    final result = await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: name,
        productName: module,
        moduleName: module,
        productKind: NativeTargetProductKind.staticLibrary,
        minimumOsVersion: minimumOs,
        intermediatesDir: work,
        // Share SDK modules across all Pods in this configuration.
        moduleCacheDirOverride: paths.join(out, 'module-cache'),
        moduleOutputDir: modulesDir,
        outputBinaryPath: paths.join(out, 'lib$module.a'),
        workingDirectory: root,
        configuration: configuration.toLowerCase().startsWith('debug')
            ? NativeBuildConfiguration.debug
            : NativeBuildConfiguration.release,
        swiftFiles: swift,
        objcFiles: objc,
        objcxxFiles: objcxx,
        cFiles: c,
        cxxFiles: cpp,
        parseAsLibrary: true,
        swiftVersion: settings['SWIFT_VERSION'],
        objcArcEnabled: settings['CLANG_ENABLE_OBJC_ARC'] != 'NO',
        headerSearchPaths: {
          ...headers,
          if (ownDirs.contains(moduleDir)) moduleDir,
          paths.join(root, 'Headers', 'Private', name),
          ...search('HEADER_SEARCH_PATHS'),
          ...ownDirs,
          ...flattened,
        }.toList(),
        userHeaderSearchPaths: {
          ...search('USER_HEADER_SEARCH_PATHS'),
          ...quoted,
        }.toList(),
        frameworkSearchPaths: frameworks.toList(),
        swiftIncludePaths: [modulesDir, ...search('SWIFT_INCLUDE_PATHS')],
        moduleMapFiles: [...maps],
        preprocessorDefinitions: {
          'COCOAPODS=1',
          ...list('GCC_PREPROCESSOR_DEFINITIONS'),
        }.toList(),
        swiftConditions: {
          'COCOAPODS',
          ...list('SWIFT_ACTIVE_COMPILATION_CONDITIONS'),
        }.toList(),
        otherSwiftFlags: [
          if (map != null) '-import-underlying-module',
          if (distribution) '-enable-library-evolution',
          ..._compileFlags(list('OTHER_SWIFT_FLAGS')),
        ],
        otherCFlags: [
          // LLVM reports as an error what Apple Clang only warns about. First,
          // so a pod's own flags still win.
          '-Wno-error=incompatible-pointer-types',
          // As Xcode does for a target with a module: its own headers stay
          // textual instead of loading as the module being built.
          if (map != null) '-fmodule-name=$module',
          if (prefix != null && prefix.isNotEmpty) ...[
            '-include',
            paths.normalize(paths.join(root, prefix)),
          ],
          ...cFlags,
        ],
        otherCxxFlags: cxxFlags,
        compilerFlagsBySource: _sourceFlags(project, target, paths),
        cLanguageStandard: settings['GCC_C_LANGUAGE_STANDARD'],
        cxxLanguageStandard: settings['CLANG_CXX_LANGUAGE_STANDARD'],
        macroServerArguments: macroArgs,
      ),
    );
    libraries.add(result.binaryPath);
    // Like Xcode, let dependents @import the Swift half of a mixed framework.
    // Only now: the pod's own Swift imports this map before the header exists.
    if (swift.isNotEmpty && map != null && paths.isWithin(include, map)) {
      final header = '$module-Swift.h';
      final file = fs.file(map);
      file.writeAsStringSync(
        '${file.readAsStringSync()}\n'
        'module $module.Swift {\n  header "$header"\n  requires objc\n}\n',
      );
    }
    modules[name] = module;
  }
  // Preserve aggregate weak links and add only missing framework pairs.
  for (var i = 0; i < binaries.linkFlags.length; i += 2) {
    final name = binaries.linkFlags[i + 1];
    modules.putIfAbsent(name, () => name);
    if (linkedFrameworks.add(name)) flags.addAll(['-framework', name]);
  }
  for (final map in binaries.moduleMaps) {
    for (final name in SwiftPmClangModules.topLevelModuleNames(
      fs.file(map).readAsStringSync(),
    )) {
      modules.putIfAbsent(name, () => name);
    }
  }
  return PodProducts(
    embedFrameworks: binaries.embedFrameworks,
    libraries: [...libraries, ...binaries.libraries],
    modulesDir: modulesDir,
    moduleMaps: maps,
    headerPaths: [...headers, ...flattened],
    frameworkPaths: frameworks.toList(),
    modules: modules,
    linkFlags: [...flags, if (usesCpp && !flags.contains('-lc++')) '-lc++'],
  );
}

// Lowercase on every host, because Windows finds block.h for <Block.h>.
Set<String> _headerNames(
  HostFileSystemInterface fs,
  p.Context paths,
  String dir,
) {
  final directory = fs.directory(dir);
  if (!directory.existsSync()) return const {};
  return {
    for (final entry in directory.listSync())
      if (paths.extension(entry.path) == '.h')
        paths.basename(entry.path).toLowerCase(),
  };
}

// CocoaPods writes a podspec's compiler_flags on individual PBXBuildFiles.
// For example, BoringSSL needs -DOPENSSL_NO_ASM and its symbol prefix, and
// FlexLayout's Yoga needs C++20 when the Pods project defaults to gnu++14.
Map<String, List<String>> _sourceFlags(
  PbxProject project,
  PbxObject target,
  p.Context paths,
) {
  final result = <String, List<String>>{};
  for (final phaseId in target.stringList('buildPhases')) {
    final phase = project.object(phaseId);
    if (phase == null || phase.isa != 'PBXSourcesBuildPhase') continue;
    for (final id in phase.stringList('files')) {
      final file = project.object(id);
      if (file == null) continue;
      final value = file.map('settings')['COMPILER_FLAGS'];
      if (value is! String) continue;
      final path = project.resolveFileReference(
        file.string('fileRef'),
        paths: paths,
      );
      if (path == null) continue;
      // One podspec entry covers every language, but clang rejects a C++
      // standard for C and Objective-C.
      final cxx = !const {'.c', '.m'}.contains(paths.extension(path));
      result[path] = [
        for (final flag in _compileFlags(
          SwiftBuildHelpers.splitSettingList(value),
        ))
          if (cxx || !_cxxStandard.hasMatch(flag)) flag,
      ];
    }
  }
  return result;
}

final _cxxStandard = RegExp(r'^-std=(?:c|gnu)\+\+');

// CocoaPods emits references to Xcode's derived module maps. The maps
// prepared for the static archives replace these for both clang and Swift.
List<String> _compileFlags(List<String> flags) {
  final result = <String>[];
  for (final flag in flags) {
    if (flag.startsWith('-fmodule-map-file=')) {
      if (result.lastOrNull == '-Xcc') result.removeLast();
    } else {
      result.add(flag);
    }
  }
  return result;
}
