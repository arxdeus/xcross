// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/flutter/native_host_tools.dart';
import 'package:xcross/src/shared/dart_ios/native_assets.dart';
import 'package:xcross/src/shared/flutter/build/internal/flutter_tool_workspace.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

@internal
final class IosNativeAssetsBuilder<T extends PlatformHostInterface>
    extends DartIosNativeAssets<T> {
  IosNativeAssetsBuilder({
    required super.engineCache,
    required super.hooks,
    required super.nativeAssetFrameworks,
    required super.renderer,
    required super.runner,
    required super.tools,
    required super.projectRoot,
    required this.flutterRoot,
    required super.deploymentTarget,
    this.entrypoint = 'lib/main.dart',
    this.dartDefines = const [],
    super.debugSymbols,
  }) {
    if (flutterRoot != engineCache.flutterRoot) {
      throw ArgumentError(
        'Native assets collaborators must share one target and host',
      );
    }
  }

  IosNativeAssetsBuilder.forBuild(super.context, super.engine)
    : flutterRoot = context.flutterRoot,
      entrypoint = context.options.target,
      dartDefines = context.dartDefines,
      super.forBuild();

  final String flutterRoot;
  final String entrypoint;
  final List<String> dartDefines;

  Future<IosNativeAssetsBuildResult> build() => stage(
    outputName: 'xcross-native-assets',
    assemble: (output, assets, {iosSdk, path}) async {
      if (iosSdk == null) await engineCache.ensureArtifactsAvailable();
      final workspace = await FlutterToolWorkspace.create(
        flutterRoot: flutterRoot,
        engineCache: engineCache,
      );
      try {
        if (iosSdk != null) {
          await _runFlutterAssemble(output, path!, iosSdk, workspace);
        } else {
          await runner.runChecked(
            workspace.dart,
            [
              workspace.flutterToolsSnapshot,
              ...assembleArguments(output: assets),
            ],
            workingDirectory: projectRoot,
            environment: {'FLUTTER_ROOT': workspace.flutterRoot},
            inheritStdio: runner.log.isVerbose,
            label: 'Flutter asset bundle',
          );
        }
      } finally {
        await workspace.dispose();
      }
    },
  );

  /// Flutter assemble inputs shared by the bundle and native-hook targets.
  /// Using assemble also preserves explicit FLUTTER_APP_FLAVOR overrides,
  /// which the higher-level `build bundle` command rejects.
  @visibleForTesting
  List<String> assembleArguments({required String output, String? iosSdk}) => [
    ...iosSdkAssembleFlags(
      output: output,
      buildMode: engineCache.mode.name,
      entrypoint: entrypoint,
      deploymentTarget: deploymentTarget,
      dartDefines: dartDefines,
      iosSdk: iosSdk,
    ),
    if (iosSdk != null)
      'debug_ios_bundle_flutter_assets'
    else
      'copy_flutter_bundle',
  ];

  Future<void> _runFlutterAssemble(
    String output,
    String path,
    String iosSdk,
    FlutterToolWorkspace workspace,
  ) async {
    final diagnostic = switch (engineCache.hostTools) {
      final NativeAssetLaunchDiagnostics policy =>
        policy.nativeAssetLaunchDiagnostic(workspace.flutterRoot),
      _ => null,
    };
    try {
      await runner.runChecked(
        workspace.dart,
        [
          workspace.flutterToolsSnapshot,
          ...assembleArguments(output: output, iosSdk: iosSdk),
        ],
        workingDirectory: projectRoot,
        // Flutter's hook runner sanitizes its environment. Tool shims therefore
        // embed resolved paths rather than reading xcross-specific variables.
        environment: {'FLUTTER_ROOT': workspace.flutterRoot, 'PATH': path},
        inheritStdio: runner.log.isVerbose && diagnostic == null,
        captureAndEcho: runner.log.isVerbose && diagnostic != null,
        label: 'Flutter native assets',
      );
    } on CliError catch (error) {
      if (diagnostic != null &&
          error.message.toLowerCase().contains(
            diagnostic.outputFragment.toLowerCase(),
          )) {
        throw FlutterBuildError('${diagnostic.hint}\n\n${error.message}');
      }
      rethrow;
    }
  }
}
