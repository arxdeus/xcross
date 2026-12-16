// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dart_ios/native_runner_link.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

@internal
final class DartNativeLinker<T extends PlatformHostInterface> {
  DartNativeLinker(this.context, this.xcframework, {this.projectRunnerBuilder});

  final DartIosBuildContext<T> context;
  final String xcframework;
  final ProjectRunnerBuilder<T>? projectRunnerBuilder;

  Future<DartIosLinkedArtifacts> link(DartIosCompiledArtifacts compiled) async {
    final runtime = context.runtime;
    final paths = runtime.host.paths.context;
    final ProjectRunnerSources sources;
    try {
      sources = ProjectRunnerSources.discover(
        context.projectRoot,
        fileSystem: runtime.host.fileSystem,
        paths: paths,
        projects: runtime.projects,
        sdk: runtime.target.buildPlatform.sdkName,
        baseConfiguration: xcodeBaseConfiguration(context.options.buildMode),
        flavor: context.options.flavor,
      );
    } on Exception catch (error) {
      throw FlutterBuildError(
        'DartNative Runner: source discovery failed: $error',
      );
    }
    if (sources.isEmpty) {
      throw FlutterBuildError('DartNative requires Runner project sources.');
    }
    final native = NativeRunnerLink(
      context,
      compiled,
      xcframework,
      outputPrefix: 'xcross-dartnative',
      projectRunnerBuilder: projectRunnerBuilder,
    );
    final String binary;
    try {
      // The app supplies its own delegates. dn_* entry points are resolved
      // through DynamicLibrary.process(), including in release builds.
      binary = await native.compile(
        sources,
        generateRunnerSupport: false,
        linkPodRegistrant: false,
        exportSymbols: true,
        swiftIncludePaths: [
          for (final map
              in compiled.pods?.products.moduleMaps ?? const <String>[])
            if (!map.contains('.framework${paths.separator}'))
              paths.dirname(map),
        ],
      );
    } on Exception catch (error) {
      runtime.runner.log.logTrace(
        'DartNative Runner: full build output:\n$error',
      );
      throw FlutterBuildError(
        'DartNative Runner: project compilation failed:\n${ProjectRunner.firstErrors('$error').join('\n')}',
      );
    }
    await native.updateSymbols(binary);
    final linked = await native.finish(binary);
    return linked;
  }
}
