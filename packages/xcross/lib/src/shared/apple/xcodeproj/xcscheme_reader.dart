// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xml/xml.dart';

/// A `<BuildableReference>` inside an Xcode `.xcscheme`.
@internal
@immutable
final class XcschemeBuildableReference {
  const XcschemeBuildableReference({
    this.buildableIdentifier,
    this.blueprintIdentifier,
    this.buildableName,
    this.blueprintName,
    this.referencedContainer,
  });

  final String? buildableIdentifier;

  /// Object id of the referenced target in its `project.pbxproj`.
  final String? blueprintIdentifier;

  /// Output product name (for example `MyApp.app` or `libCore.a`).
  final String? buildableName;

  /// Target name inside the referenced container.
  final String? blueprintName;

  /// Raw container URI (for example `container:MyApp.xcodeproj` or `container:`).
  final String? referencedContainer;

  /// Alias for [blueprintName].
  String? get targetName => blueprintName;

  /// Resolves [referencedContainer] against [baseDirectory] when it names an
  /// `.xcodeproj`, returning null otherwise.
  ///
  /// When [referencedContainer] is `"container:"` (empty subpath), resolves to
  /// [schemeContainer] (or [baseDirectory] when omitted) if it names an
  /// `.xcodeproj`.
  String? resolveContainerProjectPath(
    String baseDirectory,
    p.Context paths, {
    String? schemeContainer,
  }) {
    final container = referencedContainer;
    if (container == null || !container.startsWith('container:')) return null;
    final relative = container.substring('container:'.length);
    final segments = relative.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) {
      final candidate = paths.normalize(schemeContainer ?? baseDirectory);
      return paths.extension(candidate).toLowerCase() == '.xcodeproj'
          ? candidate
          : null;
    }
    final resolved = paths.normalize(
      paths.joinAll([baseDirectory, ...segments]),
    );
    return paths.extension(resolved).toLowerCase() == '.xcodeproj'
        ? resolved
        : null;
  }
}

/// One `<BuildActionEntry>` inside `<BuildAction>`.
@internal
@immutable
final class XcschemeBuildActionEntry {
  const XcschemeBuildActionEntry({
    required this.buildForTesting,
    required this.buildForRunning,
    required this.buildForProfiling,
    required this.buildForArchiving,
    required this.buildForAnalyzing,
    this.buildableReference,
  });

  final bool buildForTesting;
  final bool buildForRunning;
  final bool buildForProfiling;
  final bool buildForArchiving;
  final bool buildForAnalyzing;
  final XcschemeBuildableReference? buildableReference;
}

/// The `<BuildAction>` section of an `.xcscheme`.
@internal
@immutable
final class XcschemeBuildAction {
  const XcschemeBuildAction({
    required this.buildImplicitDependencies,
    required this.parallelizeBuildables,
    required this.entries,
  });

  final bool buildImplicitDependencies;
  final bool parallelizeBuildables;
  final List<XcschemeBuildActionEntry> entries;
}

/// The `<LaunchAction>` section of an `.xcscheme`.
@internal
@immutable
final class XcschemeLaunchAction {
  const XcschemeLaunchAction({this.buildConfiguration, this.runnable});

  /// Build configuration configured on `<LaunchAction>`, or null if omitted.
  final String? buildConfiguration;

  /// `<BuildableProductRunnable>`'s `<BuildableReference>`, when present.
  final XcschemeBuildableReference? runnable;

  /// Target name of the launch runnable, when present.
  String? get runnableTargetName => runnable?.blueprintName;

  /// Blueprint object id of the launch runnable, when present.
  String? get runnableBlueprintId => runnable?.blueprintIdentifier;
}

/// The `<ArchiveAction>` section of an `.xcscheme`.
@internal
@immutable
final class XcschemeArchiveAction {
  const XcschemeArchiveAction({this.buildConfiguration});

  /// Build configuration configured on `<ArchiveAction>`, or null if omitted.
  final String? buildConfiguration;
}

/// Parsed representation of an Xcode `.xcscheme` file.
@internal
@immutable
final class Xcscheme {
  const Xcscheme({
    required this.name,
    required this.path,
    required this.containerPath,
    required this.isShared,
    required this.buildAction,
    this.launchAction,
    this.archiveAction,
    this.testBuildConfiguration,
    this.profileBuildConfiguration,
    this.analyzeBuildConfiguration,
  });

  final String name;
  final String path;
  final String containerPath;
  final bool isShared;
  final XcschemeBuildAction buildAction;
  final XcschemeLaunchAction? launchAction;
  final XcschemeArchiveAction? archiveAction;
  final String? testBuildConfiguration;
  final String? profileBuildConfiguration;
  final String? analyzeBuildConfiguration;

  /// Build configuration declared on `<LaunchAction>`, without fallback defaults.
  String? get launchConfiguration => launchAction?.buildConfiguration;

  /// Build configuration declared on `<ArchiveAction>`, without fallback defaults.
  String? get archiveConfiguration => archiveAction?.buildConfiguration;

  /// Target name declared on `<LaunchAction>/<BuildableProductRunnable>`.
  String? get runnableTargetName => launchAction?.runnableTargetName;

  /// `<BuildActionEntry>` items enabled for running.
  List<XcschemeBuildActionEntry> get buildForRunningEntries => [
    for (final entry in buildAction.entries)
      if (entry.buildForRunning) entry,
  ];

  /// Scheme-declared configuration for a debug ([release] = false) or archive
  /// ([release] = true) build, returning null when the scheme does not declare one.
  String? configurationFor({required bool release}) =>
      release ? archiveConfiguration : launchConfiguration;
}

/// Pure-Dart XML parser and discovery reader for Xcode `.xcscheme` files.
@internal
final class XcschemeReader {
  XcschemeReader(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Reads and parses a single `.xcscheme` file at [xcschemePath].
  ///
  /// Throws [XcrossError] if the file does not exist and [FormatException] if
  /// the XML is malformed.
  Xcscheme readFile(
    String xcschemePath, {
    String containerPath = '',
    bool isShared = true,
  }) {
    final normalizedPath = paths.normalize(xcschemePath);
    final file = fileSystem.file(normalizedPath);
    if (!file.existsSync()) {
      throw XcrossError('Scheme file not found: $normalizedPath');
    }
    return parseXml(
      file.readAsStringSync(),
      name: paths.basenameWithoutExtension(normalizedPath),
      path: normalizedPath,
      containerPath: containerPath.isEmpty
          ? containerPath
          : paths.normalize(containerPath),
      isShared: isShared,
    );
  }

  /// Discovers and parses all schemes under [containerPath] (an `.xcodeproj`
  /// or `.xcworkspace`), scanning `xcshareddata/xcschemes/*.xcscheme` and
  /// `xcuserdata/*.xcuserdatad/xcschemes/*.xcscheme`.
  ///
  /// Within a single container, shared schemes take precedence over identically
  /// named user schemes.
  List<Xcscheme> readSchemesInContainer(String containerPath) {
    final normalizedContainer = paths.normalize(containerPath);
    final result = <Xcscheme>[];
    final seenNames = <String>{};

    void scanDirectory(String directoryPath, {required bool isShared}) {
      final dir = fileSystem.directory(directoryPath);
      if (!dir.existsSync()) return;
      final schemeFiles =
          dir
              .listSync(followLinks: false)
              .whereType<File>()
              .map(
                (file) => paths.normalize(
                  paths.join(directoryPath, paths.basename(file.path)),
                ),
              )
              .where(
                (filePath) =>
                    paths.extension(filePath).toLowerCase() == '.xcscheme',
              )
              .toList()
            ..sort((a, b) => paths.basename(a).compareTo(paths.basename(b)));
      for (final filePath in schemeFiles) {
        final name = paths.basenameWithoutExtension(filePath);
        if (!seenNames.add(paths.canonicalize(name))) continue;
        result.add(
          readFile(
            filePath,
            containerPath: normalizedContainer,
            isShared: isShared,
          ),
        );
      }
    }

    scanDirectory(
      paths.join(normalizedContainer, 'xcshareddata', 'xcschemes'),
      isShared: true,
    );

    final userDataPath = paths.join(normalizedContainer, 'xcuserdata');
    final userDataDir = fileSystem.directory(userDataPath);
    if (userDataDir.existsSync()) {
      final userDirs =
          userDataDir
              .listSync(followLinks: false)
              .whereType<Directory>()
              .map(
                (dir) => paths.normalize(
                  paths.join(userDataPath, paths.basename(dir.path)),
                ),
              )
              .where(
                (dirPath) =>
                    paths.extension(dirPath).toLowerCase() == '.xcuserdatad',
              )
              .toList()
            ..sort((a, b) => paths.basename(a).compareTo(paths.basename(b)));
      for (final userDir in userDirs) {
        scanDirectory(paths.join(userDir, 'xcschemes'), isShared: false);
      }
    }

    return result;
  }

  /// Discovers schemes across multiple [containerPaths] in order.
  ///
  /// When both an `.xcworkspace` and an `.xcodeproj` define a scheme with the
  /// same name referencing the same container/workspace, the workspace scheme
  /// takes precedence.
  List<Xcscheme> discoverSchemes(Iterable<String> containerPaths) {
    final seenContainers = <String>{};
    final schemes = <Xcscheme>[];
    for (final container in containerPaths) {
      final normalized = paths.normalize(container);
      if (!seenContainers.add(paths.canonicalize(normalized))) continue;
      schemes.addAll(readSchemesInContainer(normalized));
    }
    return _deduplicateWorkspaceSchemes(schemes);
  }

  List<Xcscheme> _deduplicateWorkspaceSchemes(List<Xcscheme> schemes) {
    final workspaceByName = <String, List<Set<String>>>{};
    for (final scheme in schemes) {
      if (!_isWorkspaceContainer(scheme.containerPath)) continue;
      final nameKey = paths.canonicalize(scheme.name);
      (workspaceByName[nameKey] ??= []).add(_referencedProjectKeys(scheme));
    }
    if (workspaceByName.isEmpty) return schemes;

    final filtered = <Xcscheme>[];
    for (final scheme in schemes) {
      if (_isWorkspaceContainer(scheme.containerPath)) {
        filtered.add(scheme);
        continue;
      }
      final nameKey = paths.canonicalize(scheme.name);
      final workspaceRefsList = workspaceByName[nameKey];
      if (workspaceRefsList == null) {
        filtered.add(scheme);
        continue;
      }
      final projectKey = paths.canonicalize(scheme.containerPath);
      final shadowedByWorkspace = workspaceRefsList.any(
        (refs) => refs.isEmpty || refs.contains(projectKey),
      );
      if (!shadowedByWorkspace) {
        filtered.add(scheme);
      }
    }
    return filtered;
  }

  bool _isWorkspaceContainer(String containerPath) =>
      paths.extension(containerPath).toLowerCase() == '.xcworkspace';

  Set<String> _referencedProjectKeys(Xcscheme scheme) {
    final baseDir = paths.dirname(scheme.containerPath);
    final refs = <String>{};
    void addRef(XcschemeBuildableReference? ref) {
      final resolved = ref?.resolveContainerProjectPath(
        baseDir,
        paths,
        schemeContainer: scheme.containerPath,
      );
      if (resolved != null) {
        refs.add(paths.canonicalize(resolved));
      }
    }

    addRef(scheme.launchAction?.runnable);
    for (final entry in scheme.buildAction.entries) {
      addRef(entry.buildableReference);
    }
    return refs;
  }

  /// Parses raw `.xcscheme` [xml].
  ///
  /// Throws [FormatException] when [xml] is malformed or its root element is
  /// not `<Scheme>`.
  static Xcscheme parseXml(
    String xml, {
    required String name,
    String path = '',
    String containerPath = '',
    bool isShared = true,
  }) {
    final XmlDocument document;
    try {
      document = XmlDocument.parse(xml);
    } on XmlException catch (error) {
      throw FormatException('Malformed xcscheme XML: ${error.message}');
    }
    final root = document.rootElement;
    if (root.name.local != 'Scheme') {
      throw FormatException(
        'Expected <Scheme> root element, found <${root.name.local}>',
      );
    }

    final buildEl = _firstChild(root, 'BuildAction');
    final launchEl = _firstChild(root, 'LaunchAction');
    final archiveEl = _firstChild(root, 'ArchiveAction');
    final testEl = _firstChild(root, 'TestAction');
    final profileEl = _firstChild(root, 'ProfileAction');
    final analyzeEl = _firstChild(root, 'AnalyzeAction');

    return Xcscheme(
      name: name,
      path: path,
      containerPath: containerPath,
      isShared: isShared,
      buildAction: _parseBuildAction(buildEl),
      launchAction: launchEl == null ? null : _parseLaunchAction(launchEl),
      archiveAction: archiveEl == null ? null : _parseArchiveAction(archiveEl),
      testBuildConfiguration: _nonEmptyAttribute(testEl, 'buildConfiguration'),
      profileBuildConfiguration: _nonEmptyAttribute(
        profileEl,
        'buildConfiguration',
      ),
      analyzeBuildConfiguration: _nonEmptyAttribute(
        analyzeEl,
        'buildConfiguration',
      ),
    );
  }

  static XcschemeBuildAction _parseBuildAction(XmlElement? element) {
    if (element == null) {
      return const XcschemeBuildAction(
        buildImplicitDependencies: true,
        parallelizeBuildables: true,
        entries: [],
      );
    }
    final entriesContainer = _firstChild(element, 'BuildActionEntries');
    final entries = <XcschemeBuildActionEntry>[
      if (entriesContainer != null)
        for (final entry in entriesContainer.childElements.where(
          (child) => child.name.local == 'BuildActionEntry',
        ))
          XcschemeBuildActionEntry(
            buildForTesting: _boolAttr(entry, 'buildForTesting'),
            buildForRunning: _boolAttr(entry, 'buildForRunning'),
            buildForProfiling: _boolAttr(entry, 'buildForProfiling'),
            buildForArchiving: _boolAttr(entry, 'buildForArchiving'),
            buildForAnalyzing: _boolAttr(entry, 'buildForAnalyzing'),
            buildableReference: _parseBuildableReference(
              _firstChild(entry, 'BuildableReference'),
            ),
          ),
    ];
    return XcschemeBuildAction(
      buildImplicitDependencies: _boolAttr(
        element,
        'buildImplicitDependencies',
        defaultValue: true,
      ),
      parallelizeBuildables: _boolAttr(
        element,
        'parallelizeBuildables',
        defaultValue: true,
      ),
      entries: entries,
    );
  }

  static XcschemeLaunchAction _parseLaunchAction(XmlElement element) {
    final runnableEl = _firstChild(element, 'BuildableProductRunnable');
    return XcschemeLaunchAction(
      buildConfiguration: _nonEmptyAttribute(element, 'buildConfiguration'),
      runnable: _parseBuildableReference(
        runnableEl == null
            ? null
            : _firstChild(runnableEl, 'BuildableReference'),
      ),
    );
  }

  static XcschemeArchiveAction _parseArchiveAction(XmlElement element) =>
      XcschemeArchiveAction(
        buildConfiguration: _nonEmptyAttribute(element, 'buildConfiguration'),
      );

  static XcschemeBuildableReference? _parseBuildableReference(
    XmlElement? element,
  ) {
    if (element == null) return null;
    return XcschemeBuildableReference(
      buildableIdentifier: _nonEmptyAttribute(element, 'BuildableIdentifier'),
      blueprintIdentifier: _nonEmptyAttribute(element, 'BlueprintIdentifier'),
      buildableName: _nonEmptyAttribute(element, 'BuildableName'),
      blueprintName: _nonEmptyAttribute(element, 'BlueprintName'),
      referencedContainer: _nonEmptyAttribute(element, 'ReferencedContainer'),
    );
  }

  static XmlElement? _firstChild(XmlElement parent, String localName) => parent
      .childElements
      .where((element) => element.name.local == localName)
      .firstOrNull;

  static String? _nonEmptyAttribute(XmlElement? element, String name) {
    final value = element?.getAttribute(name)?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  static bool _boolAttr(
    XmlElement element,
    String name, {
    bool defaultValue = false,
  }) {
    final value = element.getAttribute(name)?.trim().toUpperCase();
    if (value == null || value.isEmpty) return defaultValue;
    return value == 'YES' || value == 'TRUE' || value == '1';
  }
}
