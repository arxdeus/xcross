// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dart_ios/native_assets.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/flutter/dart_defines.dart';

/// Only dn knows how to layer the SDK's precompiled framework and plugins
/// into the kernel. Compiling the pub packages as Dart sources would compile
/// their analyzer stubs instead of the implementation.
@internal
final class DartNativeBundle<T extends PlatformHostInterface> {
  DartNativeBundle(this.context);

  final DartIosBuildContext<T> context;

  Future<void> assemble(String assets, {String? iosSdk, String? path}) async {
    final runtime = context.runtime;
    final runner = runtime.runner;
    // runChecked traces argv. Don't echo license keys or their base64 form.
    final result = await runner.run(
      dartNativeLauncher(runtime, context.flutterRoot),
      arguments(assets, iosSdk: iosSdk),
      workingDirectory: context.projectRoot,
      environment: {'PATH': ?path},
    );
    if (result.exitCode != 0) {
      throw FlutterBuildError(
        'DartNative compilation failed (${result.exitCode}):\n${result.stdout}\n${result.stderr}'
            .trim(),
      );
    }
    if (result.stderr.trim().isNotEmpty) {
      runner.log.logWarn(result.stderr.trim());
    }
  }

  List<String> arguments(String assets, {String? iosSdk}) {
    final options = context.options;
    final mode = options.buildMode;
    // build bundle handles the configured license and demo token. Its
    // release target is assets-only. It accepts neither an iOS hook SDK
    // nor flavor overrides (even as an explicit FLUTTER_APP_FLAVOR).
    // dn reserves the whole prefix in build bundle and strips matching
    // keys during assemble when -dFlavor is present.
    final hasFlavorPrefix = options.dartDefines.any(
      (d) => d.startsWith(DartDefines.appFlavor),
    );
    // dn build bundle reads the manifest default itself. Keep that path for
    // default-flavor apps so they still receive the SDK's debug license.
    final defaultFlavor = context.request.pubspec.defaultFlavor;
    if (mode.isJit &&
        iosSdk == null &&
        !hasFlavorPrefix &&
        options.flavor == defaultFlavor) {
      final paths = context.runtime.host.paths.context;
      final output = paths.dirname(paths.dirname(assets));
      return [
        'build',
        'bundle',
        '--debug',
        '--target-platform=ios',
        '--no-pub',
        '--target=${options.target}',
        '--asset-dir=$assets',
        '--depfile=${paths.join(output, 'bundle.d')}',
        '--build-number=${context.versions.bundleVersion}',
        for (final define in options.dartDefines) '--dart-define=$define',
        '--dart-define=${DartDefines.buildName}=${context.versions.shortVersion}',
        '--dart-define=${DartDefines.buildNumber}=${context.versions.bundleVersion}',
      ];
    }
    // Request the SDK's kernel + asset target, not its Xcode-dependent iOS
    // app target. xcross owns gen_snapshot and the native iOS build.
    return [
      ...iosSdkAssembleFlags(
        output: assets,
        buildMode: mode.name,
        entrypoint: options.target,
        deploymentTarget: context.deploymentTarget,
        dartDefines: context.dartDefines,
        iosSdk: iosSdk,
      ),
      // -dFlavor instructs the SDK to replace even an explicit Dart define.
      // The native configuration and iOS assets still use options.flavor.
      if (options.flavor case final flavor? when !hasFlavorPrefix)
        '-dFlavor=$flavor',
      '-dDnAppId=${context.bundleId}',
      '-dTreeShakeIcons=${options.shakesIcons}',
      'copy_flutter_bundle',
    ];
  }

  /// Use the exact build id written next to these assets, never a glob or
  /// the newest kernel (which may belong to a different target or mode).
  Future<String> kernel(String assets, {String? sdkVmSnapshot}) async {
    final host = context.runtime.host;
    final fs = host.fileSystem;
    final paths = host.paths.context;
    final marker = fs.file(paths.join(assets, '.last_build_id'));
    final id = marker.existsSync() ? (await marker.readAsString()).trim() : '';
    final jit = context.options.buildMode.isJit;
    if (!jit && !RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(id)) {
      throw FlutterBuildError('dn did not produce a valid AOT build id.');
    }
    final kernel = jit
        ? paths.join(assets, 'kernel_blob.bin')
        : paths.join(
            context.projectRoot,
            '.dart_tool',
            'flutter_build',
            id,
            'app.dill',
          );

    _requireOutput(kernel);
    if (jit) {
      // DartNative 1.16 on Windows ships an empty vm_isolate_snapshot.bin.
      // Only this output may mirror a zero-byte SDK placeholder.
      _requireOutput(
        paths.join(assets, 'vm_snapshot_data'),
        sdkPlaceholder: sdkVmSnapshot,
      );
      _requireOutput(paths.join(assets, 'isolate_snapshot_data'));
    }
    _requireOutput(paths.join(assets, 'NativeAssetsManifest.json'));
    _requireOutput(paths.join(assets, 'AssetManifest.bin'));
    return kernel;
  }

  void _requireOutput(String path, {String? sdkPlaceholder}) {
    final fs = context.runtime.host.fileSystem;
    final output = fs.file(path);
    final exists = output.existsSync();
    if (exists && output.lengthSync() > 0) return;
    if (exists && sdkPlaceholder != null) {
      final source = fs.file(sdkPlaceholder);
      if (source.existsSync() && source.lengthSync() == 0) return;
    }
    throw FlutterBuildError('DartNative SDK did not produce $path.');
  }
}
