// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/asset_catalog/assets_car_writer.dart';
import 'package:xcross/src/shared/apple/interface_builder/xib_compiler.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_dependency_info.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_destination.dart';

/// Swift Build uses the same discovery and partial plist protocol for its
/// Interface Builder and asset catalog compilers.
@internal
Future<int> runSwiftBuildResourceTool(
  SwiftBuildResourceTool tool,
  ProcessRunner<PlatformHostInterface> runner,
  List<String> arguments,
) async {
  final host = runner.host;
  final paths = host.paths;
  final log = runner.log.output;
  if (arguments.contains('--version')) {
    // Swift Build looks up the version by executable basename, including .exe.
    final name = paths.executableName(tool.executable);
    log.stdout(
      PropertyListSerialization.stringWithPropertyList({
        'com.apple.$name.version': {
          'bundle-version': '1',
          'short-bundle-version': '1.0',
        },
      }),
    );
    return 0;
  }

  String? option(String flag) {
    final index = arguments.indexOf(flag);
    if (index < 0 || index + 1 >= arguments.length) return null;
    final value = arguments[index + 1];
    return value.isEmpty || value.startsWith('--') ? null : value;
  }

  File file(String path) => host.fileSystem.file(paths.ioPath(path));
  Future<void> write(String path, List<int> bytes) async {
    final target = file(path);
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes);
  }

  int unsupported() {
    final kind = switch (tool) {
      SwiftBuildResourceTool.ibtool => 'Interface Builder',
      SwiftBuildResourceTool.actool => 'asset catalog',
    };
    log.stderr('error: Unsupported $kind command: ${arguments.join(' ')}');
    return 1;
  }

  final output = option('--compile');
  final minimum = option('--minimum-deployment-target');
  if (output == null || minimum == null) return unsupported();

  switch (tool) {
    case SwiftBuildResourceTool.ibtool:
      final input = arguments.last;
      final module = option('--module');
      if (!input.toLowerCase().endsWith('.xib') ||
          !output.toLowerCase().endsWith('.nib') ||
          module == null) {
        return unsupported();
      }
      final result = const XibCompiler().compile(
        await file(input).readAsString(),
        module: module,
        deploymentTarget: minimum,
      );
      final nib = result.nib;
      if (nib == null) {
        log.stderr('$input: error: ${result.unsupported.join(', ')}');
        return 1;
      }
      await write(output, nib);
    case SwiftBuildResourceTool.actool:
      final inputs = [
        for (final arg in arguments)
          if (arg.toLowerCase().endsWith('.xcassets')) arg,
      ];
      if (inputs.isEmpty) return unsupported();
      for (final input in inputs) {
        if (!host.fileSystem.directory(paths.ioPath(input)).existsSync()) {
          log.stderr('$input: error: Asset catalog not found');
          return 1;
        }
      }
      void warn(String message) => log.stderr('warning: $message');
      final catalog = AssetCatalogReader(
        host.fileSystem,
        paths.context,
      ).readMerged(inputs.map(paths.ioPath).toList(), onWarning: warn);
      // LinkAssetCatalog copies the selected variant into the package bundle.
      // Always replace its declared Assets.car, even for an empty catalog.
      final car = paths.context.join(output, 'Assets.car');
      final bytes = const AssetsCarWriter().write(
        catalog,
        readFile: (path) => file(path).readAsBytesSync(),
        deploymentTarget: minimum,
        onSkipped: (name, reason) => warn('Skipping $name: $reason'),
        onWarning: warn,
      );
      await write(car, bytes);
      if (option('--export-dependency-info') case final path?) {
        await write(
          path,
          swiftBuildDependencyInfo(inputs: inputs, output: car),
        );
      }
  }
  if (option('--output-partial-info-plist') case final path?) {
    final partial = file(path);
    await partial.parent.create(recursive: true);
    await partial.writeAsString(
      PropertyListSerialization.stringWithPropertyList(
        const <String, Object>{},
      ),
    );
  }
  return 0;
}
