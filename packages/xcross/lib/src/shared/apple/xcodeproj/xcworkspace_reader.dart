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

/// A resolved `<FileRef>` entry inside an Xcode workspace.
@internal
@immutable
final class XcworkspaceReference {
  const XcworkspaceReference({
    required this.location,
    required this.resolvedPath,
    required this.isXcodeProject,
  });

  /// Raw XML `location` attribute (for example `group:App/App.xcodeproj`).
  final String location;

  /// Normalized host path resolved against the workspace and enclosing groups.
  final String resolvedPath;

  /// Whether [resolvedPath] points to an `.xcodeproj` container.
  final bool isXcodeProject;
}

/// An unsupported workspace item or location detected in `contents.xcworkspacedata`.
@internal
@immutable
final class XcworkspaceUnsupportedItem {
  const XcworkspaceUnsupportedItem({
    required this.kind,
    required this.message,
    this.location,
  });

  /// Element name or location-error kind (for example `fileSystemSynchronizedGroup`).
  final String kind;

  /// Raw `location` or `path` attribute when available.
  final String? location;

  /// Human-readable description suitable for diagnostics and warnings.
  final String message;
}

/// Parsed contents of an `.xcworkspace/contents.xcworkspacedata` file.
@internal
@immutable
final class XcworkspaceData {
  const XcworkspaceData({
    required this.workspacePath,
    required this.xcodeprojPaths,
    required this.fileReferences,
    required this.unsupportedItems,
  });

  /// Normalized path of the `.xcworkspace` (or `project.xcworkspace`) directory.
  final String workspacePath;

  /// Ordered, deduplicated `.xcodeproj` paths referenced by the workspace.
  final List<String> xcodeprojPaths;

  /// Every resolved `<FileRef>` in document order.
  final List<XcworkspaceReference> fileReferences;

  /// Workspace-level unsupported items (such as `fileSystemSynchronizedGroup`
  /// or `developer:` locations).
  final List<XcworkspaceUnsupportedItem> unsupportedItems;

  bool get hasUnsupportedItems => unsupportedItems.isNotEmpty;
}

/// Pure-Dart XML reader for Xcode `contents.xcworkspacedata` files.
@internal
final class XcworkspaceReader {
  XcworkspaceReader(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Reads and parses the workspace at [workspacePath] (either the
  /// `.xcworkspace` directory or its `contents.xcworkspacedata` file).
  ///
  /// Throws [XcrossError] when the file is missing and [FormatException] when
  /// the XML is malformed.
  XcworkspaceData read(String workspacePath) {
    final normalized = paths.normalize(workspacePath);
    final isContentsFile =
        paths.basename(normalized).toLowerCase() == 'contents.xcworkspacedata';
    final workspaceDir = isContentsFile
        ? paths.dirname(normalized)
        : normalized;
    final contentsPath = isContentsFile
        ? normalized
        : paths.join(workspaceDir, 'contents.xcworkspacedata');
    final file = fileSystem.file(contentsPath);
    if (!file.existsSync()) {
      throw XcrossError('Workspace data file not found: $contentsPath');
    }
    return parseXml(
      file.readAsStringSync(),
      workspacePath: workspaceDir,
      paths: paths,
    );
  }

  /// Reads and parses [workspacePath], returning null when missing or invalid.
  XcworkspaceData? tryRead(String workspacePath) {
    try {
      return read(workspacePath);
    } on XcrossError {
      return null;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// Parses raw `contents.xcworkspacedata` [xml] located at [workspacePath].
  ///
  /// Throws [FormatException] when [xml] is malformed or its root element is
  /// not `<Workspace>`.
  static XcworkspaceData parseXml(
    String xml, {
    required String workspacePath,
    required p.Context paths,
  }) {
    final XmlDocument document;
    try {
      document = XmlDocument.parse(xml);
    } on XmlException catch (error) {
      throw FormatException('Malformed xcworkspacedata XML: ${error.message}');
    }
    final root = document.rootElement;
    if (root.name.local != 'Workspace') {
      throw FormatException(
        'Expected <Workspace> root element, found <${root.name.local}>',
      );
    }

    final normalizedWorkspace = paths.normalize(workspacePath);
    final isEmbedded =
        paths.basename(normalizedWorkspace).toLowerCase() ==
            'project.xcworkspace' &&
        paths.extension(paths.dirname(normalizedWorkspace)).toLowerCase() ==
            '.xcodeproj';
    final containerRoot = isEmbedded
        ? paths.dirname(paths.dirname(normalizedWorkspace))
        : paths.dirname(normalizedWorkspace);
    final selfRoot = isEmbedded
        ? paths.dirname(normalizedWorkspace)
        : normalizedWorkspace;

    final xcodeprojPaths = <String>[];
    final seenProjects = <String>{};
    final fileReferences = <XcworkspaceReference>[];
    final unsupportedItems = <XcworkspaceUnsupportedItem>[];

    void walk(XmlElement parent, String currentGroupDir) {
      for (final child in parent.childElements) {
        switch (child.name.local) {
          case 'FileRef':
            final location = child.getAttribute('location');
            if (location == null || location.trim().isEmpty) {
              unsupportedItems.add(
                const XcworkspaceUnsupportedItem(
                  kind: 'missingLocation',
                  message:
                      'Workspace <FileRef> is missing a location attribute.',
                ),
              );
              continue;
            }
            final resolved = _resolveLocation(
              location,
              currentGroupDir: currentGroupDir,
              containerRoot: containerRoot,
              selfRoot: selfRoot,
              paths: paths,
              unsupportedItems: unsupportedItems,
            );
            if (resolved == null) continue;
            final isProject =
                paths.extension(resolved).toLowerCase() == '.xcodeproj';
            fileReferences.add(
              XcworkspaceReference(
                location: location,
                resolvedPath: resolved,
                isXcodeProject: isProject,
              ),
            );
            if (isProject && seenProjects.add(paths.canonicalize(resolved))) {
              xcodeprojPaths.add(resolved);
            }
          case 'Group':
            final location = child.getAttribute('location');
            final nextGroupDir = location == null || location.trim().isEmpty
                ? currentGroupDir
                : _resolveLocation(
                        location,
                        currentGroupDir: currentGroupDir,
                        containerRoot: containerRoot,
                        selfRoot: selfRoot,
                        paths: paths,
                        unsupportedItems: unsupportedItems,
                      ) ??
                      currentGroupDir;
            walk(child, nextGroupDir);
          default:
            final location =
                child.getAttribute('location') ?? child.getAttribute('path');
            unsupportedItems.add(
              XcworkspaceUnsupportedItem(
                kind: child.name.local,
                location: location,
                message:
                    'Unsupported workspace-level element '
                    '<${child.name.local}>'
                    '${location == null ? '' : ' ($location)'}.',
              ),
            );
        }
      }
    }

    walk(root, containerRoot);
    return XcworkspaceData(
      workspacePath: normalizedWorkspace,
      xcodeprojPaths: xcodeprojPaths,
      fileReferences: fileReferences,
      unsupportedItems: unsupportedItems,
    );
  }

  static String? _resolveLocation(
    String rawLocation, {
    required String currentGroupDir,
    required String containerRoot,
    required String selfRoot,
    required p.Context paths,
    required List<XcworkspaceUnsupportedItem> unsupportedItems,
  }) {
    final colon = rawLocation.indexOf(':');
    if (colon < 0) {
      unsupportedItems.add(
        XcworkspaceUnsupportedItem(
          kind: 'invalidLocation',
          location: rawLocation,
          message:
              'Workspace location "$rawLocation" does not specify a scheme.',
        ),
      );
      return null;
    }
    final scheme = rawLocation.substring(0, colon).trim().toLowerCase();
    final subpath = rawLocation.substring(colon + 1);
    switch (scheme) {
      case 'group':
        return _joinXmlRelative(currentGroupDir, subpath, paths);
      case 'container':
        return _joinXmlRelative(containerRoot, subpath, paths);
      case 'self':
        return _joinXmlRelative(selfRoot, subpath, paths);
      case 'absolute':
        if (subpath.isEmpty) {
          unsupportedItems.add(
            XcworkspaceUnsupportedItem(
              kind: 'invalidLocation',
              location: rawLocation,
              message: 'Workspace absolute: location has an empty path.',
            ),
          );
          return null;
        }
        return paths.normalize(subpath);
      case 'developer':
        unsupportedItems.add(
          XcworkspaceUnsupportedItem(
            kind: 'developerLocation',
            location: rawLocation,
            message:
                'Unsupported workspace developer: location "$rawLocation".',
          ),
        );
        return null;
      default:
        unsupportedItems.add(
          XcworkspaceUnsupportedItem(
            kind: 'unsupportedLocation',
            location: rawLocation,
            message:
                'Unsupported workspace location scheme "$scheme" in '
                '"$rawLocation".',
          ),
        );
        return null;
    }
  }

  static String _joinXmlRelative(
    String base,
    String relative,
    p.Context paths,
  ) {
    if (relative.isEmpty) return paths.normalize(base);
    final segments = relative.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return paths.normalize(base);
    return paths.normalize(paths.joinAll([base, ...segments]));
  }
}
