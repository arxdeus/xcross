// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';

@internal
typedef FlutterBuildRequest<T extends PlatformHostInterface> =
    DartIosBuildRequest<T>;

@internal
typedef FlutterBuildContext<T extends PlatformHostInterface> =
    DartIosBuildContext<T>;

@internal
typedef FlutterPodArtifacts = DartIosPodArtifacts;

@internal
typedef FlutterCompiledArtifacts = DartIosCompiledArtifacts;

@internal
typedef FlutterLinkedArtifacts = DartIosLinkedArtifacts;

@internal
abstract interface class FlutterResolveStep<T extends PlatformHostInterface> {
  Future<FlutterBuildContext<T>> resolve(FlutterBuildRequest<T> request);
}

@internal
abstract interface class FlutterCompileStep<T extends PlatformHostInterface> {
  Future<FlutterCompiledArtifacts> compile();
}

@internal
abstract interface class FlutterLinkStep<T extends PlatformHostInterface> {
  Future<FlutterLinkedArtifacts> link(FlutterCompiledArtifacts compiled);
}

@internal
abstract interface class FlutterAssembleStep<T extends PlatformHostInterface> {
  Future<String> assemble(FlutterLinkedArtifacts linked);
}
