// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/launch_storyboard_compiler.dart';

@internal
@immutable
final class RunnerStoryboard {
  const RunnerStoryboard({required this.directory, required this.compiled});

  final String directory;
  final CompiledStoryboard compiled;
}

/// Result of building the ObjC Runner shim: the xcframework used and the
/// linked Runner binary path.
@internal
@immutable
final class RunnerBinary {
  const RunnerBinary({
    required this.xcframework,
    required this.runnerBinary,
    required this.sdkName,
    this.sdkPath,
    this.sceneDelegateClass,
    this.mainStoryboard,
    this.moduleName,
  });

  final String xcframework;
  final String runnerBinary;
  final String sdkName;

  /// The platform SDK the Runner was linked against, whose
  /// `SystemVersion.plist` (and the Xcode `version.plist` beside it) supply
  /// the `DT*` provenance keys Xcode stamps into Info.plist.
  final String? sdkPath;

  /// The scene delegate to declare when the project's Runner sources were
  /// compiled. Null keeps the project's own with [mainStoryboard], and means
  /// the generic runner shim's delegate without it.
  final String? sceneDelegateClass;
  final RunnerStoryboard? mainStoryboard;
  final String? moduleName;
}
