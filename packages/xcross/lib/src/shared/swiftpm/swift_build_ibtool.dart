// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/interface_builder/xib_compiler.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_destination.dart';

/// Handles Swift Build's Interface Builder discovery and CompileXIB tasks.
@internal
Future<int> runSwiftBuildIbtool(
  ProcessRunner<PlatformHostInterface> runner,
  List<String> arguments,
) async {
  final host = runner.host;
  final paths = host.paths;
  final log = runner.log.output;
  if (arguments.contains('--version')) {
    // Swift Build looks up the version by executable basename, including .exe.
    final tool = paths.executableName(swiftBuildIbtoolName);
    log.stdout(
      PropertyListSerialization.stringWithPropertyList({
        'com.apple.$tool.version': {
          'bundle-version': '1',
          'short-bundle-version': '1.0',
        },
      }),
    );
    return 0;
  }

  String? option(String flag) {
    final index = arguments.indexOf(flag);
    return index < 0 || index + 1 >= arguments.length
        ? null
        : arguments[index + 1];
  }

  final output = option('--compile');
  final input = arguments.lastOrNull;
  final module = option('--module');
  final minimum = option('--minimum-deployment-target');
  if (input == null ||
      !input.toLowerCase().endsWith('.xib') ||
      output == null ||
      !output.toLowerCase().endsWith('.nib') ||
      module == null ||
      minimum == null) {
    log.stderr(
      'error: Unsupported Interface Builder command: ${arguments.join(' ')}',
    );
    return 1;
  }
  File file(String path) => host.fileSystem.file(paths.ioPath(path));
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
  final target = file(output);
  await target.parent.create(recursive: true);
  await target.writeAsBytes(nib);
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
