// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:standard_message_codec/standard_message_codec.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/models/internal/resolved_flutter_asset.dart';

/// Physical SDK bundle path. AssetManifest.bin uses logical keys instead.
@internal
String encodedAssetPath(String key) => Uri(pathSegments: key.split('/')).path;

/// Runs the app's Dart asset transformers before bundling or shader compilation.
@internal
final class FlutterAssetTransformer<T extends PlatformHostInterface> {
  FlutterAssetTransformer({
    required this.runner,
    required this.dart,
    required this.buildMode,
    required this.projectRoot,
    this.assembleAssets,
  });

  final ProcessRunner<T> runner;
  final String dart;
  final FlutterBuildMode buildMode;
  final String projectRoot;
  final Future<String> Function()? assembleAssets;

  late final Future<Map<String, String>> _assembled = _assembledAssets();

  /// The native build is incremental. Only reuse files named by the current
  /// manifest, never leftover output from a previous platform or flavor.
  Future<Map<String, String>> _assembledAssets() async {
    final assemble = assembleAssets;
    if (assemble == null) return const {};
    final directory = await assemble();
    final paths = runner.host.paths.context;
    final manifest = runner.host.fileSystem.file(
      paths.join(directory, 'AssetManifest.bin'),
    );
    if (!manifest.existsSync()) return const {};
    final bytes = await manifest.readAsBytes();
    final entries = const StandardMessageCodec().decodeMessage(
      ByteData.sublistView(bytes),
    );
    if (entries is! Map) return const {};
    return {
      for (final variants in entries.values)
        if (variants is List<Object?>)
          for (final variant in variants)
            if (variant case {'asset': final String key})
              key: paths.joinAll([
                directory,
                ...encodedAssetPath(key).split('/'),
              ]),
    };
  }

  /// Keeps intermediate files alive only until [consume] finishes. Like
  /// flutter_tools, give the first transformer a copy, never the source file.
  Future<void> process(
    ResolvedFlutterAsset asset, {
    required Future<void> Function(String) consume,
    bool shader = false,
  }) async {
    if (asset.transformers.isEmpty) {
      await consume(asset.source);
      return;
    }

    final fileSystem = runner.host.fileSystem;
    if (asset.canReuseAssembly) {
      final outputs = await _assembled;
      final output = outputs[asset.key];
      if (output != null) {
        // Flutter compiles shaders for the auxiliary target. Use its
        // transformed source, not a potentially non-Metal runtime stage.
        final input = shader ? '$output.transformed' : output;
        if (fileSystem.file(input).existsSync()) {
          await consume(input);
          return;
        }
      }
    }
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
