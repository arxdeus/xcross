// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/manifest_dependencies.dart';
import 'package:xcross/src/shared/swiftpm/module_warmup.dart';
import 'package:xcross/src/target/shared/flutter/flutter_target_build_policy.dart';

@internal
const String flutterFrameworkPackageName = 'FlutterFramework';
@internal
const String pluginsProductName = 'FlutterPluginsGenerated';

@internal
final class SwiftPmManifest<T extends PlatformHostInterface> {
  SwiftPmManifest({required this.targetPolicy});
  final FlutterTargetBuildPolicy<T> targetPolicy;

  static bool sharesFlutterFramework(String manifest, String plugin) =>
      swiftPmDeclaresDynamicLibrary(
        manifest,
        SwiftPmFilesystem.hyphenate(plugin),
      ) &&
      SwiftPmManifestDependencies.consumedProducts(
        manifest,
        flutterFrameworkPackageName,
      ).contains(flutterFrameworkPackageName);

  static String flutterFrameworkManifest({String? sharedSource}) {
    final emptyWrapper =
        sharedSource != null &&
        sharedSource
            .split('\n')
            .every(
              (line) => line.trim().isEmpty || line.trimLeft().startsWith('//'),
            );
    final folding = emptyWrapper
        ? ', .unsafeFlags(["-Xlinker", "--icf=all"], .when(configuration: .release))'
        : '';
    return sharedSource != null
        ? '''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "$flutterFrameworkPackageName",
    platforms: [.iOS("12.0")],
    products: [
        .library(name: "$flutterFrameworkPackageName", type: .dynamic, targets: ["$flutterFrameworkPackageName"])
    ],
    targets: [
        .target(name: "$flutterFrameworkPackageName", linkerSettings: [.linkedFramework("Foundation")$folding])
    ]
)
'''
        : '''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "$flutterFrameworkPackageName",
    products: [
        .library(name: "$flutterFrameworkPackageName", targets: ["$flutterFrameworkPackageName"])
    ],
    targets: [
        .binaryTarget(name: "$flutterFrameworkPackageName", path: "Flutter.xcframework")
    ]
)
''';
  }

  /// `Plugins/Package.swift` contents — aggregates every plugin's SPM package
  /// into one static library product depending on [frameworkDir]'s
  /// `FlutterFramework` package plus every entry in [plugins].
  static String pluginsManifest(
    List<IosPlugin> plugins,
    String frameworkDir, {
    required IosDeploymentTarget deploymentTarget,
    Map<String, String>? pluginPackageDirs,
    bool moduleWarmup = false,
  }) {
    final dependencies = StringBuffer()
      ..writeln(
        '        .package(name: "$flutterFrameworkPackageName", '
        'path: "${SwiftPmFilesystem.swiftPath(frameworkDir)}"),',
      );
    for (final plugin in plugins) {
      final packageDir =
          pluginPackageDirs?[plugin.name] ?? plugin.swiftPackageDir;
      dependencies.writeln(
        '        .package(name: "${plugin.name}", '
        'path: "${SwiftPmFilesystem.swiftPath(packageDir)}"),',
      );
    }

    final targetDependencies = StringBuffer()
      ..writeln(
        '                .product(name: "$flutterFrameworkPackageName", '
        'package: "$flutterFrameworkPackageName"),',
      );
    for (final plugin in plugins) {
      targetDependencies.writeln(
        '                .product(name: "${SwiftPmFilesystem.hyphenate(plugin.name)}", '
        'package: "${plugin.name}"),',
      );
    }

    // Standalone: nothing depends on it and it depends on nothing, so it only
    // builds when asked for by name (see `SwiftPmModuleWarmup`).
    final warmupTarget = moduleWarmup
        ? '''
        .target(
            name: "$moduleWarmupTargetName",
            swiftSettings: [
                .unsafeFlags([${SwiftPmModuleWarmup.swiftFlags.map((flag) => '"$flag"').join(', ')}])
            ]
        ),
'''
        : '';

    return '''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "$pluginsProductName",
    platforms: [
        .iOS("${deploymentTarget.version}")
    ],
    products: [
        .library(name: "$pluginsProductName", type: .static, targets: ["$pluginsProductName"]),
        .library(name: "${pluginsProductName}LinkPlan", type: .dynamic, targets: ["$pluginsProductName"])
    ],
    dependencies: [
$dependencies    ],
    targets: [
$warmupTarget        .target(
            name: "$pluginsProductName",
            dependencies: [
$targetDependencies            ]
        )
    ]
)
''';
  }

  /// `GeneratedPluginRegistrant.swift` contents — imports and registers each
  /// plugin that has a non-null `pluginClassIos`. Plugins with no class
  /// (facade/pure-Dart/FFI-only packages) remain SwiftPM target dependencies,
  /// but need no module import or registration call.
  String registrantSource(
    List<IosPlugin> plugins, {
    String registrantSymbol = GeneratedPluginsConstants.registrantSymbol,
    bool verbose = false,
    bool individualRegistrants = false,
    Map<String, String> stagedPackageDirs = const {},
  }) {
    final imports = StringBuffer();
    final blocks = <String>[];
    for (final plugin in plugins) {
      final pluginClass = plugin.pluginClassIos;
      if (pluginClass == null) continue;
      final registrations = StringBuffer();
      imports.writeln('import ${plugin.podModule ?? plugin.name}');
      final registration = StringBuffer();
      if (verbose) {
        registration.writeln('''
    NSLog("[xcross] registering plugin ${plugin.name} ($pluginClass)")
    if let registrar = registry.registrar(forPlugin: "$pluginClass") {
        $pluginClass.register(with: registrar)
        registered += 1
        NSLog("[xcross] registered plugin ${plugin.name} ($pluginClass)")
    } else {
        failures.append("${plugin.name} ($pluginClass): registrar unavailable")
        NSLog("[xcross] failed plugin ${plugin.name} ($pluginClass): registrar unavailable")
    }''');
      } else {
        registration.writeln('''
    if let registrar = registry.registrar(forPlugin: "$pluginClass") {
        $pluginClass.register(with: registrar)
    }''');
      }
      final availableFrom = plugin.pluginClassIosAvailabilityIn(
        policy: targetPolicy,
        stagedPackage: stagedPackageDirs[plugin.name],
      );
      if (availableFrom == null) {
        registrations.write(registration);
      } else {
        registrations.writeln('''
    if #available(iOS $availableFrom, *) {''');
        registrations.write(registration);
        registrations.writeln('    } else {');
        if (verbose) {
          registrations.writeln(
            '''
        failures.append("${plugin.name} ($pluginClass): requires iOS $availableFrom")
        NSLog("[xcross] skipped plugin ${plugin.name} ($pluginClass): requires iOS $availableFrom")''',
          );
        }
        registrations.writeln('    }');
      }
      blocks.add(registrations.toString());
    }

    final pluginCount = individualRegistrants ? 1 : blocks.length;
    final diagnosticsStart = verbose
        ? '    var registered = 0\n'
              '    var failures: [String] = []\n'
        : '';
    final diagnosticsEnd = verbose
        ? '    NSLog("[xcross] plugin registration summary: '
              '$pluginCount attempted, \\(registered) registered, '
              '\\(failures.count) failed")\n'
              '    for failure in failures {\n'
              '        NSLog("[xcross] plugin registration failure: '
              '\\(failure)")\n'
              '    }\n'
        : '';

    // Runner links the static archive directly. The internal C thunk resolves
    // at link time without exporting Swift API. LinkPlan only supplies flags.
    String thunk(String symbol, String name, String body) =>
        '''
@MainActor
@_cdecl("$symbol")
internal func $name(_ registry: FlutterPluginRegistry) {
$diagnosticsStart$body$diagnosticsEnd}
''';
    const function = 'xcrossRegisterGeneratedPlugins';
    final functions = individualRegistrants
        ? [
            for (final (index, body) in blocks.indexed)
              thunk(
                PluginRegistration.symbol(registrantSymbol, index),
                '${function}_$index',
                body,
              ),
          ].join('\n')
        : thunk(registrantSymbol, function, blocks.join());
    return '''
//
// Generated file. Do not edit.
//
import Flutter
import UIKit
$imports
$functions''';
  }
}
