// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/composition/cli/doctor_sections.dart';
import 'package:xcross/src/composition/cli/ios_app_build_command.dart';
import 'package:xcross/src/composition/cli/ios_app_install_command.dart';
import 'package:xcross/src/composition/cli/ios_app_run_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/dartnative/dartnative_doctor.dart';
import 'package:xcross/src/shared/dartnative/dartnative_hot_reload.dart';
import 'package:xcross/src/shared/dartnative/dartnative_pack_operation.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_checks.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/models/hot_reload_config.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_info_reader.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';

@internal
final class DartNativeCommand<T extends PlatformHostInterface>
    extends Command<void> {
  DartNativeCommand(
    XcrossRuntime<T> runtime,
    Pymd pymd,
    DeviceSockets sockets, {
    required DoctorSections<T> doctor,
  }) {
    addSubcommand(DartNativeBuildCommand(runtime, pymd));
    addSubcommand(DartNativeInstallCommand(runtime, pymd));
    addSubcommand(DartNativeRunCommand(runtime, pymd, sockets: sockets));
    final build = doctor.features.flutterRuntime;
    addSubcommand(
      DoctorCommand(
        framework: 'DartNative',
        log: runtime.log,
        sections: [
          DoctorSection(
            'DartNative project',
            () => dartNativeProjectChecks(build, doctor.projectRoot),
          ),
          DoctorSection('DartNative SDK', () => dartNativeSdkChecks(build)),
          DoctorSection('iOS toolchain', doctor.dartIosToolchain),
          DoctorSection(
            'CocoaPods',
            () => dartNativePodChecks(build, doctor.projectRoot),
          ),
          DoctorSection('Deployment', doctor.environment.deployment),
        ],
      ),
    );
  }

  @override
  String get name => 'dn';

  @override
  String get description =>
      'Build, install, run, and diagnose DartNative iOS apps without Xcode.';
}

@internal
final class DartNativeBuildCommand<T extends PlatformHostInterface>
    extends IosAppBuildCommand<T>
    with DartNativePack<T> {
  DartNativeBuildCommand(super.runtime, super.pymd);

  @override
  String get description => 'Build a DartNative iOS .app without Xcode.';

  @override
  String get signingHint =>
      'use --sign, xcross dn run, or an external re-signer';
}

@internal
final class DartNativeInstallCommand<T extends PlatformHostInterface>
    extends IosAppInstallCommand<T>
    with DartNativePack<T> {
  DartNativeInstallCommand(super.runtime, super.pymd);

  @visibleForTesting
  DartNativeInstallCommand.withSeams(
    super.runtime,
    super.pymd, {
    required super.pack,
    required super.installDevice,
  }) : super.withSeams();

  @override
  String get description =>
      'Build, sign, and install a persistent DartNative iOS app on a device.';
}

@internal
final class DartNativeRunCommand<T extends PlatformHostInterface>
    extends IosAppRunCommand<T>
    with DartNativePack<T> {
  DartNativeRunCommand(super.runtime, super.pymd, {required super.sockets});

  @visibleForTesting
  DartNativeRunCommand.withSeams(
    super.runtime,
    super.pymd, {
    required super.sockets,
    required super.pack,
    required super.runDevice,
    super.precheck,
  }) : super.withSeams();

  @override
  String get description =>
      'Build, install, and run a DartNative app on an iPhone with debug hot reload.';

  @override
  Future<HotReloadConfig?> hotReloadConfig(
    FlutterBuildRuntime<T> buildRuntime,
    PackResult pack,
    FlutterBuildOptions buildOptions, {
    required bool verbose,
  }) => dartNativeHotReload(
    runtime: buildRuntime,
    pack: pack,
    target: buildOptions.target,
    verbose: verbose,
  );
}

@internal
mixin DartNativePack<T extends PlatformHostInterface> {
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
