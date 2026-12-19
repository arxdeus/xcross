// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_compatibility.dart';

/// Swift Build products for one configuration and destination.
@internal
final class SwiftBuildArtifacts {
  SwiftBuildArtifacts(this.products, this.fileSystem);

  final String products;
  final SwiftPmArtifactFileSystem fileSystem;

  static String productsDirectory(
    String scratch,
    IosDeploymentTarget target,
    SwiftPmBuildConfiguration configuration, {
    SwiftBuildCompatibility compatibility = SwiftBuildCompatibility.current,
  }) {
    final name = configuration == SwiftPmBuildConfiguration.debug
        ? 'Debug'
        : 'Release';
    return p.join(
      scratch,
      compatibility == SwiftBuildCompatibility.swift62
          ? target.swiftSdkTriple
          : 'out',
      'Products',
      '$name-${target.platform.sdkName}',
    );
  }

  String get output => p.dirname(p.dirname(products));
  String get scratch => p.dirname(output);

  /// Keep the generated Objective-C headers associated with their Swift
  /// modules. A textual import alone introduces a second copy of each type.
  List<String> interopArguments(
    IosDeploymentTarget target,
    Set<String> modules,
  ) {
    final directory = p.join(
      output,
      'Intermediates.noindex',
      'GeneratedModuleMaps-${target.platform.sdkName}',
    );
    final maps = [
      for (final module in modules)
        if (fileSystem
                .file(p.join(directory, '$module-Swift.h'))
                .existsSync() &&
            fileSystem
                .file(p.join(directory, '$module.modulemap'))
                .existsSync())
          p.join(directory, '$module.modulemap'),
    ];
    if (maps.isEmpty) return const [];
    return [
      for (final flag in [
        '-I$directory',
        for (final map in maps) '-fmodule-map-file=$map',
      ]) ...['-Xswiftc', '-Xcc', '-Xswiftc', flag],
    ];
  }

  /// Package identities and names, including the root package.
  Future<List<SwiftPmPackageReference>> packages() async {
    final manifest = fileSystem.file(p.join(scratch, 'manifest.pif'));
    if (!manifest.existsSync()) return const [];
    final Object? entries;
    try {
      entries = jsonDecode(await manifest.readAsString());
    } on FileSystemException {
      return const [];
    } on FormatException {
      return const [];
    }
    if (entries is! List<Object?>) return const [];
    const prefix = 'PACKAGE:';
    return [
      for (final entry in entries)
        if (entry case {
          'type': 'project',
          'contents': {
            'guid': final String guid,
            'projectName': final String name,
            'projectDirectory': final String directory,
          },
        } when guid.startsWith(prefix) && name.isNotEmpty)
          SwiftPmPackageReference(
            identity: guid.substring(prefix.length),
            name: name,
            directory: directory,
          ),
    ];
  }
}
