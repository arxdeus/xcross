// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/gen_snapshot/ios_gen_snapshot_mode.dart';

/// Locates the iOS AOT compiler (`gen_snapshot`) for a Flutter SDK whose
/// device engine for [mode] is in [engineDirectory].
@internal
typedef IosAotCompilerLocator =
    Future<String> Function({
      required String flutterRoot,
      required String engineDirectory,
      required IosGenSnapshotMode mode,
      bool sdkOnly,
    });

/// Compiles an AOT kernel into `App.framework/App` the way `flutter build
/// ios` does: `gen_snapshot --snapshot_kind=app-aot-macho-dylib` writes the
/// final Mach-O dylib, with no assembler or linker step.
@internal
final class FlutterAotSnapshotter<T extends PlatformHostInterface> {
  FlutterAotSnapshotter({
    required this.runtime,
    required this.compiler,
    this.minimumOsVersion = fallbackMinimumOsVersion,
  });

  /// Use the same engine directory and artifact policy for the compiler as
  /// for the embedded framework. JIT builds need no AOT host tools.
  static Future<FlutterAotSnapshotter<H>?> forEngine<
    H extends PlatformHostInterface
  >(FlutterBuildRuntime<H> runtime, IosEngineCache<H> engine) async {
    final mode = engine.mode.genSnapshotMode;
    if (mode == null) return null;
    final locate = runtime.aotCompilers;
    if (locate == null) {
      throw FlutterBuildError(
        '${engine.mode.name} builds need the iOS AOT compiler, which '
        'this xcross host does not provide.',
      );
    }
    return FlutterAotSnapshotter(
      runtime: runtime,
      compiler: await locate(
        flutterRoot: engine.flutterRoot,
        engineDirectory: engine.engineDirectory,
        mode: mode,
        sdkOnly: engine.sdkOnly,
      ),
      minimumOsVersion:
          engine.engineMinimumOsVersion ?? fallbackMinimumOsVersion,
    );
  }

  final FlutterBuildRuntime<T> runtime;

  /// The `gen_snapshot` executable for the build mode.
  final String compiler;

  /// `--macho-min-os-version`. flutter_tools passes Flutter's iOS deployment
  /// floor, not the app's deployment target; the engine's `Flutter.framework`
  /// records that floor as `MinimumOSVersion`.
  final String minimumOsVersion;

  /// Flutter's iOS deployment floor, for engines whose `Info.plist` lacks
  /// `MinimumOSVersion`.
  static const fallbackMinimumOsVersion = '15.0';

  /// Writes `<appFramework>/App` from [appDill] and its dSYM next to
  /// [appFramework]. The relocatable object goes to [objectFile]; its path
  /// is recorded in the dylib's debug map, so keep it stable for
  /// reproducible output.
  Future<void> compile({
    required String appDill,
    required String appFramework,
    required String objectFile,
    String? splitDebugInfo,
    bool obfuscate = false,
  }) async {
    final binary = p.join(appFramework, 'App');
    await runtime.host.fileSystem
        .directory(appFramework)
        .create(recursive: true);
    if (splitDebugInfo != null) {
      await runtime.host.fileSystem
          .directory(splitDebugInfo)
          .create(recursive: true);
    }
    await runtime.runner.log.logStep(
      'Compiling Dart to native code',
      () => runtime.runner.runChecked(
        compiler,
        arguments(
          appDill: appDill,
          binary: binary,
          objectFile: objectFile,
          minimumOsVersion: minimumOsVersion,
          splitDebugInfo: splitDebugInfo,
          obfuscate: obfuscate,
        ),
        inheritStdio: runtime.runner.log.isVerbose,
        label: 'gen_snapshot',
      ),
    );
    if (!runtime.host.fileSystem.file(binary).existsSync()) {
      throw FlutterBuildError('gen_snapshot did not produce $binary');
    }
    await _extractDebugSymbols(binary, '$appFramework.dSYM');
  }

  /// Writes the dSYM, then strips local symbols, as flutter_tools does after
  /// every profile and release snapshot. The App stays unstripped (bigger,
  /// with build paths in its debug map) without `llvm-strip`.
  Future<void> _extractDebugSymbols(String binary, String dsym) async {
    await runtime.debugSymbols.extract(binary, dsym);
    final strip = await runtime.toolchain.locateLlvmTool('llvm-strip');
    if (strip == null) {
      runtime.runner.log.logWarn(
        'llvm-strip not found; App.framework keeps its local symbols. '
        'Install LLVM to strip it like flutter build ios.',
      );
      return;
    }
    await runtime.runner.runChecked(strip, [
      '-x',
      binary,
      '-o',
      binary,
    ], label: 'llvm-strip');
  }

  /// `gen_snapshot` arguments in flutter_tools' order (`base/build.dart`).
  @visibleForTesting
  static List<String> arguments({
    required String appDill,
    required String binary,
    required String objectFile,
    String minimumOsVersion = fallbackMinimumOsVersion,
    String? splitDebugInfo,
    bool obfuscate = false,
  }) => [
    '--deterministic',
    '--snapshot_kind=app-aot-macho-dylib',
    '--macho=$binary',
    '--macho-object=$objectFile',
    '--macho-min-os-version=$minimumOsVersion',
    '--macho-rpath=@executable_path/Frameworks,@loader_path/Frameworks',
    '--macho-install-name=@rpath/App.framework/App',
    if (splitDebugInfo != null) ...[
      '--dwarf-stack-traces',
      '--resolve-dwarf-paths',
      '--save-debugging-info=${p.join(splitDebugInfo, 'app.ios-arm64.symbols')}',
    ],
    if (obfuscate) '--obfuscate',
    appDill,
  ];
}
