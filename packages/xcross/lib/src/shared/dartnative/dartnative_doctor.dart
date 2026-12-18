// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/cocoapods/pod_install.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';

/// The SDK can be checked without a project, package resolution or license.
@internal
Future<List<DoctorCheck>> dartNativeSdkChecks<T extends PlatformHostInterface>(
  FlutterBuildRuntime<T> runtime,
) async {
  final String root;
  try {
    root = (await resolveDartNativeSdk(runtime)).root;
  } on Object catch (error) {
    return [DoctorCheck.failure('SDK', '$error')];
  }
  final paths = runtime.host.paths.context;
  final fs = runtime.host.fileSystem;
  final helper = paths.join(root, 'bin', 'podhelper.rb');
  final binding = paths.join(
    root,
    'bin',
    'cache',
    'pkg',
    'dartnative_ios',
    'ios',
    'dartnative_ios.xcframework',
  );
  final checks = [
    DoctorCheck.success('SDK', 'Found', path: root),
    if (!fs.file(helper).existsSync())
      DoctorCheck.failure(
        'Pod helper',
        'Missing bin/podhelper.rb. Check DN_ROOT or reinstall the DartNative SDK.',
        path: helper,
      ),
    if (fs.file(paths.join(binding, 'Info.plist')).existsSync())
      DoctorCheck.success('iOS bindings', 'Found', path: binding)
    else
      DoctorCheck.warning(
        'iOS bindings',
        'SDK binding not cached. Run `dn precache --ios --universal`, then `dn pub get`.',
        path: binding,
      ),
  ];
  // SDK-only resolution verifies stamps and device slices without downloading
  // stock artifacts or touching the shared cache. Debug needs no AOT compiler.
  for (final mode in FlutterBuildMode.values) {
    final label = 'iOS engine (${mode.name})';
    final IosEngineCache<T> engine;
    try {
      engine = dartNativeEngine(runtime, root, mode);
      await engine.ensureArtifactsAvailable();
    } on Object catch (error) {
      checks.add(
        mode.isJit
            ? DoctorCheck.failure(label, '$error')
            : DoctorCheck.warning(label, '$error'),
      );
      continue;
    }
    checks.add(
      DoctorCheck.success(label, 'Found', path: engine.engineDirectory),
    );
    if (mode.isJit) {
      final frontend = engine.frontendServer;
      final missing = [
        frontend,
        engine.frontendRuntime(frontend),
      ].where((path) => !fs.file(path).existsSync()).firstOrNull;
      checks.add(
        missing == null
            ? DoctorCheck.success('Hot reload', 'Found', path: frontend)
            : DoctorCheck.warning(
                'Hot reload',
                'Missing ${paths.basename(missing)}. Refresh the DartNative SDK.',
                path: missing,
              ),
      );
      continue;
    }
    final compilerLabel = 'AOT compiler (${mode.name})';
    try {
      final aot = await FlutterAotSnapshotter.forEngine(runtime, engine);
      checks.add(
        DoctorCheck.success(compilerLabel, 'Found', path: aot!.compiler),
      );
    } on Object catch (error) {
      checks.add(DoctorCheck.warning(compilerLabel, '$error'));
    }
  }
  return checks;
}

/// Unlike Flutter's optional pods, the Runner needs this launcher for FFI.
@internal
Future<List<DoctorCheck>> dartNativePodChecks<T extends PlatformHostInterface>(
  FlutterBuildRuntime<T> runtime,
  String projectRoot,
) async {
  final ios = runtime.host.paths.context.join(projectRoot, 'ios');
  final command = await resolvePodCommand(runtime.runner, ios);
  return [DoctorCheck.success(command.tool, 'Found', path: command.executable)];
}
