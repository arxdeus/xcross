// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/flutter/project/runner_build_settings.dart';

/// Which executable a Flutter build ships as `Runner`.
@internal
enum RunnerMode {
  /// xcross's generic Objective-C runner.
  shim,

  /// The project's own Runner target sources (`XCROSS_RUNNER=project`).
  project;

  /// Environment variable that opts into [shim].
  static const environmentKey = 'XCROSS_RUNNER';

  /// Parses [rawValue] (`XCROSS_RUNNER`), returning [project] by default and
  /// surfacing any unrecognized non-empty value as `invalidValue` so the
  /// caller can emit a coded warning instead of silently ignoring typos.
  static ({RunnerMode mode, String? invalidValue}) parse(String? rawValue) {
    final trimmed = rawValue?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return (mode: project, invalidValue: null);
    }
    return switch (trimmed.toLowerCase()) {
      'project' => (mode: project, invalidValue: null),
      'shim' => (mode: shim, invalidValue: null),
      _ => (mode: project, invalidValue: trimmed),
    };
  }
}

/// The application target's sources as Xcode would compile them, minus
/// `GeneratedPluginRegistrant.m` (xcross supplies its own implementation,
/// because plugins are built as one Swift package, not as CocoaPods).
@internal
@immutable
final class ProjectRunnerSources {
  const ProjectRunnerSources({
    required this.swift,
    required this.objc,
    required this.headerDirectories,
    required this.moduleName,
    required this.usesImplicitEngine,
    required this.registersPluginsAtLaunch,
    required this.sceneDelegateHasCode,
    required this.definesSceneDelegateClass,
    this.bridgingHeader,
    this.deadCodeStripping,
    this.privateExtern,
    this.linkObjc = false,
    this.chainedFixups,
    this.assetCatalogs = const [],
  });

  /// Reads the application target of `<projectRoot>/ios/*.xcodeproj`
  /// (Sources build phase plus Xcode 16 synchronized folders). Without a
  /// usable project file, every `.swift`/`.m`/`.mm`/`.c`/`.cpp` in
  /// `ios/Runner` is used.
  ///
  /// Build settings (`SWIFT_OBJC_BRIDGING_HEADER`, `PRODUCT_MODULE_NAME`) are
  /// resolved for the Xcode configuration matching [baseConfiguration] and
  /// [flavor].
  factory ProjectRunnerSources.discover(
    String projectRoot, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required PbxProjectReader projects,
    String baseConfiguration = 'Debug',
    String sdk = 'iphoneos',
    String? flavor,
  }) {
    final iosDir = paths.join(projectRoot, 'ios');
    final pbxprojPath = projects.findPbxproj(projectRoot);
    final project = pbxprojPath == null
        ? null
        : projects.parseFile(pbxprojPath);
    final target = project?.applicationTarget;
    final configuration =
        project?.configurationName(baseConfiguration, flavor) ??
        baseConfiguration;

    var files = <String>[
      if (project != null && target != null) ...{
        ...project.buildPhaseFiles(target, 'PBXSourcesBuildPhase'),
        ...project
            .synchronizedFiles(target, fileSystem: fileSystem)
            .where(PbxProject.isTargetSource),
      },
    ];
    if (files.isEmpty) {
      final runner = fileSystem.directory(paths.join(iosDir, 'Runner'));
      if (runner.existsSync()) {
        files = [
          for (final entity in runner.listSync())
            if (PbxProject.isTargetSource(entity.path)) entity.path,
        ]..sort();
      }
    }
    files = [
      for (final file in files)
        if (fileSystem.file(file).existsSync() &&
            paths.basenameWithoutExtension(file) != _registrant)
          file,
    ];

    final swift = [
      for (final file in files)
        if (paths.extension(file).toLowerCase() == '.swift') file,
    ];
    final objc = [
      for (final file in files)
        if (_cFamilyExtensions.contains(paths.extension(file).toLowerCase()))
          file,
    ];

    final texts = {
      for (final file in [...swift, ...objc])
        file: fileSystem.file(file).readAsStringSync(),
    };
    bool anySource(RegExp pattern) =>
        texts.values.any((text) => pattern.hasMatch(text));

    final settings = project == null || target == null
        ? const <String, String>{}
        : runnerBuildSettings(
            project: project,
            target: target,
            fileSystem: fileSystem,
            paths: paths,
            baseConfiguration: baseConfiguration,
            flavor: flavor,
            sdk: sdk,
          );
    String resolved(String key) {
      try {
        return expandBuildSettings(
          settings[key] ?? '',
          settings,
          preserveUnknown: true,
        ).trim();
      } on FormatException {
        return '';
      }
    }

    bool? flag(String key) => switch (resolved(key).toUpperCase()) {
      'YES' || 'TRUE' || '1' => true,
      'NO' || 'FALSE' || '0' => false,
      _ => null,
    };
    final ld = resolved('OTHER_LDFLAGS').split(RegExp(r'[\s,]+'));
    return ProjectRunnerSources(
      assetCatalogs: [
        if (swift.isNotEmpty &&
            project != null &&
            target != null &&
            flag('ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS') != false &&
            flag(
                  'ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS',
                ) !=
                false &&
            !swift.any(
              (file) => paths.basename(file) == 'GeneratedAssetSymbols.swift',
            ))
          for (final resource in project.resourcesForTarget(
            target.id,
            fileSystem: fileSystem,
            paths: paths,
          ))
            if (paths.extension(resource) == '.xcassets' &&
                fileSystem.directory(resource).existsSync())
              resource,
      ],
      deadCodeStripping: flag('DEAD_CODE_STRIPPING'),
      privateExtern: flag('GCC_SYMBOLS_PRIVATE_EXTERN'),
      linkObjc: ld.contains('-ObjC'),
      chainedFixups: switch (ld
          .where((f) => f == '-fixup_chains' || f == '-no_fixup_chains')
          .lastOrNull) {
        '-fixup_chains' => true,
        '-no_fixup_chains' => false,
        _ => null,
      },
      swift: swift,
      objc: objc,
      headerDirectories: {
        for (final file in [...swift, ...objc]) paths.dirname(file),
      }.toList(),
      bridgingHeader: _bridgingHeader(
        iosDir,
        project == null || target == null
            ? null
            : project.buildSetting(
                target,
                'SWIFT_OBJC_BRIDGING_HEADER',
                configuration: configuration,
              ),
        fileSystem: fileSystem,
        paths: paths,
      ),
      moduleName: _moduleName(
        project == null || target == null
            ? null
            : switch (project.buildSetting(
                target,
                'PRODUCT_MODULE_NAME',
                configuration: configuration,
              )) {
                final String name when !name.contains(r'$') => name,
                _ => target.string('name'),
              },
      ),
      usesImplicitEngine: anySource(
        RegExp('didInitializeImplicitFlutterEngine'),
      ),
      registersPluginsAtLaunch: anySource(
        RegExp(
          r'GeneratedPluginRegistrant\.register\(\s*with:\s*self\s*\)|'
          r'\[\s*GeneratedPluginRegistrant\s+registerWithRegistry:\s*self\s*\]',
        ),
      ),
      sceneDelegateHasCode: texts.entries.any(
        (entry) =>
            paths.basenameWithoutExtension(entry.key) == 'SceneDelegate' &&
            !isEmptySceneDelegate(entry.value),
      ),
      definesSceneDelegateClass: anySource(
        RegExp(
          r'@implementation\s+SceneDelegate\b|@objc\(\s*SceneDelegate\s*\)',
        ),
      ),
    );
  }

  /// `.swift` sources.
  final List<String> swift;

  /// `.m`, `.mm`, `.c`, and `.cpp` sources.
  final List<String> objc;

  /// Folders holding the sources (searched for their headers).
  final List<String> headerDirectories;

  /// `SWIFT_OBJC_BRIDGING_HEADER`, or `ios/Runner/Runner-Bridging-Header.h`.
  final String? bridgingHeader;

  /// Swift module name (`Runner`).
  final String moduleName;
  final bool? deadCodeStripping;
  final bool? privateExtern;
  final bool linkObjc;
  final bool? chainedFixups;
  final List<String> assetCatalogs;

  /// The app delegate registers plugins in `didInitializeImplicitFlutterEngine`
  /// (Flutter's UIScene template).
  final bool usesImplicitEngine;

  /// The app delegate registers plugins with `self` at launch (pre-UIScene
  /// template).
  final bool registersPluginsAtLaunch;

  /// The project's `SceneDelegate` has a non-empty body; xcross replaces it.
  final bool sceneDelegateHasCode;

  /// Whether the project defines an Objective-C class named `SceneDelegate`.
  /// A Swift `SceneDelegate` has its module in the runtime name instead.
  final bool definesSceneDelegateClass;

  /// The class of the scene delegate xcross generates, named as in Flutter's
  /// Objective-C projects unless the project has its own, which is linked too.
  String get generatedSceneDelegateClass =>
      definesSceneDelegateClass ? 'RunnerSceneDelegate' : 'SceneDelegate';

  bool get isEmpty => swift.isEmpty && objc.isEmpty;

  /// These sources with the app delegate at [original] replaced by the one at
  /// [replacement], which uses the implicit engine (Flutter's UIScene
  /// template).
  ProjectRunnerSources withAppDelegate(String original, String replacement) {
    List<String> replaced(List<String> files) => [
      for (final file in files)
        if (file == original) replacement else file,
    ];
    return ProjectRunnerSources(
      swift: replaced(swift),
      objc: replaced(objc),
      headerDirectories: headerDirectories,
      moduleName: moduleName,
      usesImplicitEngine: true,
      registersPluginsAtLaunch: false,
      sceneDelegateHasCode: sceneDelegateHasCode,
      definesSceneDelegateClass: definesSceneDelegateClass,
      bridgingHeader: bridgingHeader,
      deadCodeStripping: deadCodeStripping,
      privateExtern: privateExtern,
      linkObjc: linkObjc,
      chainedFixups: chainedFixups,
      assetCatalogs: assetCatalogs,
    );
  }

  /// Whether Swift provides top-level `main.swift` (so `swiftc` must omit
  /// `-parse-as-library`).
  bool get hasSwiftMainFile =>
      swift.any((source) => p.basenameWithoutExtension(source) == 'main');

  /// Whether a C/Objective-C/C++ file provides `main` (e.g. `main.m`).
  bool get hasObjcMainFile =>
      objc.any((source) => p.basenameWithoutExtension(source) == 'main');

  /// Whether any Swift or C-family source is named `main.*`.
  bool get hasMainFile => hasSwiftMainFile || hasObjcMainFile;

  /// Whether any C++ or Objective-C++ source requires linking `-lc++`.
  bool get usesCpp => objc.any(
    (source) =>
        const {'.mm', '.cpp'}.contains(p.extension(source).toLowerCase()),
  );

  static const _registrant = 'GeneratedPluginRegistrant';
  static const _cFamilyExtensions = {'.m', '.mm', '.c', '.cpp'};

  /// Whether [source] declares a `SceneDelegate` with nothing in it (the
  /// Flutter template), ignoring comments and imports.
  @visibleForTesting
  static bool isEmptySceneDelegate(String source) {
    final code = source
        .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
        .replaceAll(RegExp('//[^\n]*'), '');
    return RegExp(
          r'class\s+SceneDelegate\s*:\s*FlutterSceneDelegate\s*\{\s*\}',
        ).hasMatch(code) ||
        RegExp(r'@implementation\s+SceneDelegate\s*@end').hasMatch(code);
  }

  static String? _bridgingHeader(
    String iosDir,
    String? setting, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
  }) {
    final candidates = <String>[
      if (setting != null)
        setting.replaceFirst(
          RegExp(
            r'^(\$\(SRCROOT\)|\$\{SRCROOT\}|\$\(PROJECT_DIR\)|\$\{PROJECT_DIR\})/',
          ),
          '',
        ),
      'Runner/Runner-Bridging-Header.h',
    ];
    for (final candidate in candidates) {
      if (candidate.isEmpty || candidate.contains(r'$')) continue;
      final path = paths.isAbsolute(candidate)
          ? candidate
          : paths.normalize(paths.joinAll([iosDir, ...candidate.split('/')]));
      if (fileSystem.file(path).existsSync()) return path;
    }
    return null;
  }

  /// Xcode's module name for a target: non-identifier characters become `_`.
  static String _moduleName(String? name) {
    if (name == null || name.isEmpty || name.contains(r'$')) return 'Runner';
    final sanitized = name.replaceAll(RegExp('[^A-Za-z0-9_]'), '_');
    return RegExp('^[0-9]').hasMatch(sanitized) ? '_$sanitized' : sanitized;
  }
}
