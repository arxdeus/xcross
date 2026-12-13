// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/models/internal/resolved_flutter_asset.dart';

/// Runs the app's Dart asset transformers before bundling or shader compilation.
@internal
final class FlutterAssetTransformer<T extends PlatformHostInterface> {
  FlutterAssetTransformer({
    required this.runner,
    required this.dart,
    required this.buildMode,
    required this.projectRoot,
  });

  final ProcessRunner<T> runner;
  final String dart;
  final FlutterBuildMode buildMode;
  final String projectRoot;

  /// Keeps intermediate files alive only until [consume] finishes. Like
  /// flutter_tools, give the first transformer a copy, never the source file.
  Future<void> process(
    ResolvedFlutterAsset asset, {
    required Future<void> Function(String) consume,
  }) async {
    if (asset.transformers.isEmpty) {
      await consume(asset.source);
      return;
    }

    final fileSystem = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final temp = await fileSystem
        .directory(runner.host.paths.temporaryRoot)
        .createTemp('xcross-asset-');
    try {
      final name = paths.basename(asset.source);
      final extension = paths.extension(asset.source);
      String stage(int index) =>
          paths.join(temp.path, '$name-transformOutput$index$extension');

      var input = stage(0);
      await fileSystem.file(asset.source).copy(input);
      for (var index = 0; index < asset.transformers.length; index++) {
        final output = stage(index + 1);
        await _run(
          asset.transformers[index],
          key: asset.key,
          input: input,
          output: output,
        );
        input = output;
      }
      await consume(input);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<void> _run(
    PubspecAssetTransformer transformer, {
    required String key,
    required String input,
    required String output,
  }) async {
    final label = 'Asset transformer "${transformer.package}" for "$key"';
    try {
      final result = await runner.run(
        dart,
        [
          'run',
          transformer.package,
          '--input=$input',
          '--output=$output',
          ...transformer.args,
        ],
        workingDirectory: projectRoot,
        environment: {'FLUTTER_BUILD_MODE': buildMode.name},
      );
      if (result.exitCode != 0 ||
          !runner.host.fileSystem.file(output).existsSync()) {
        final reason = result.exitCode != 0
            ? 'exited with code ${result.exitCode}'
            : 'did not produce an output file';
        throw FlutterBuildError(
          '$label $reason.\n'
          'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
        );
      }
    } on ProcessException catch (error) {
      throw FlutterBuildError('$label could not start: $error');
    }
  }
}
