// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/composition/cli/ios_app_build_command.dart';
import 'package:xcross/src/shared/dartnative/dartnative_pack_operation.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_info_reader.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';

@internal
final class DartNativeCommand<T extends PlatformHostInterface>
    extends Command<void> {
  DartNativeCommand(XcrossRuntime<T> runtime, Pymd pymd) {
    addSubcommand(DartNativeBuildCommand(runtime, pymd));
  }

  @override
  String get name => 'dartnative';

  @override
  String get description => 'Build DartNative iOS apps without Xcode.';
}

@internal
final class DartNativeBuildCommand<T extends PlatformHostInterface>
    extends IosAppBuildCommand<T> {
  DartNativeBuildCommand(super.runtime, super.pymd);

  @override
  String get description => 'Build a DartNative iOS .app without Xcode.';

  @override
  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  ) => DartNativePackOperation.pack(
    runtime: buildRuntime,
    projectRoot: projectRoot,
    options: buildOptions,
  );
}

@internal
String? detectDartNativeFramework(
  HostFileSystemInterface fs,
  p.Context paths,
  String root,
) {
  try {
    final direct = PubspecInfoReader(fs, paths).directDependenciesSync(root);
    return isDartNativeProject(direct) ? 'dartnative' : null;
  } on Object {
    // Inspection already reports malformed or unreadable pubspecs.
    return null;
  }
}
