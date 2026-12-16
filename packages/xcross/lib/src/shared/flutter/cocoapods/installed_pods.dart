// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/apple_native_toolchain.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/cocoapods/pod_assets.dart';
import 'package:xcross/src/shared/cocoapods/pod_build.dart';
import 'package:xcross/src/shared/cocoapods/pod_install.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';

/// Install with the project's Podfile, including its own Flutter helper and
/// post_install hooks. Keep the compatibility layer scoped to this process.
Future<void> installFlutterPods<T extends PlatformHostInterface>({
  required ProcessRunner<T> runner,
  required String directory,
  required String xcframework,
}) async {
  final host = runner.host;
  final paths = host.paths.context;
  final tmp = await host.fileSystem
      .directory(host.paths.temporaryRoot)
      .createTemp('xcross-pod-');
  try {
    final lib = paths.join(host.paths.temporaryRoot, paths.basename(tmp.path));
    await host.fileSystem
        .file(paths.join(lib, 'xcross_flutter_helper.rb'))
        .writeAsString(_helper);
    String? env(String key) =>
        runner.environmentValue(runner.effectiveEnvironment, key);
    await installPods(
      runner: runner,
      directory: directory,
      environment: {
        'RUBYLIB': host.environment.joinPathList([lib, ?env('RUBYLIB')]),
        'RUBYOPT': ['-rxcross_flutter_helper', ?env('RUBYOPT')].join(' '),
        'XCROSS_FLUTTER_XCFRAMEWORK': xcframework.replaceAll(r'\', '/'),
      },
    );
  } finally {
    await tmp.delete(recursive: true);
  }
}

/// The upstream Podfile loads bin/podhelper.rb from this setting. Keep the
/// rest of the settings written by `dn pub get` intact when moving SDKs.
Future<void> ensureDartNativeRoot(
  HostFileSystemInterface fs,
  String directory,
  String root,
) async {
  final file = fs.file(p.join(directory, 'DartNative', 'Generated.xcconfig'));
  final text = file.existsSync() ? await file.readAsString() : '';
  final setting = 'DN_ROOT=$root';
  final pattern = RegExp(r'^DN_ROOT=[^\r\n]*', multiLine: true);
  final updated = pattern.hasMatch(text)
      ? text.replaceAll(pattern, setting)
      : '$setting\n$text';
  if (updated == text) return;
  await file.parent.create(recursive: true);
  await file.writeAsString(updated);
}

Future<FlutterPodArtifacts?> buildFlutterPods<T extends PlatformHostInterface>(
  FlutterBuildContext<T> context,
  List<IosPlugin> discovered,
) async {
  final runtime = context.runtime;
  final fs = runtime.host.fileSystem;
  final directory = p.join(context.projectRoot, 'ios');
  if (!fs.file(p.join(directory, 'Podfile')).existsSync()) return null;
  final mode = context.options.buildMode;
  final xcframework = runtime
      .engineCache(context.flutterRoot, mode: mode)
      .flutterXcframework;
  await runtime.runner.log.logStep('Installing CocoaPods', () async {
    if (context.dartNative) {
      await ensureDartNativeRoot(fs, directory, context.flutterRoot);
      await installPods(runner: runtime.runner, directory: directory);
    } else {
      await installFlutterPods(
        runner: runtime.runner,
        directory: directory,
        xcframework: xcframework,
      );
    }
  });
  final deployment = context.deploymentTarget;
  final sdk =
      runtime.sdkRepository.current() ??
      (throw FlutterBuildError('No Darwin Swift SDK installed.'));
  final iosSdk = runtime.sdkRepository.iosSdk(sdk, target: deployment.platform);
  final resources = darwinSwiftResourceDir(sdk.bundle);
  final compiler = NativeTargetCompiler<T>(
    runner: runtime.runner,
    createError: FlutterBuildError.new,
    toolchain: AppleNativeToolchain(
      buildPlatform: deployment.platform,
      sdkPath: iosSdk,
      sdkVersion: darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion,
      ld64Lld: await runtime.toolchain.resolveLd64Lld(),
      commandLineSpiller: runtime.commandLineSpiller,
      sdkBundlePath: sdk.swiftSdkPath,
      swiftc: await runtime.runner.locateTool('swiftc'),
      clang: await runtime.toolchain.resolveDarwinClang(iosSdk),
      clangxx: await runtime.toolchain.resolveDarwinClang(
        iosSdk,
        name: 'clang++',
      ),
      llvmAr:
          await runtime.toolchain.locateLlvmTool('llvm-ar') ??
          await runtime.runner.which('ar'),
      swiftResourceDir: resources,
      clangBuiltinsDir: darwinClangBuiltinsDir(resources, fs),
      subframeworksDir: darwinSubframeworksDir(iosSdk),
    ),
  );
  final output = runtime.policy.buildDirectory(
    context.projectRoot,
    'xcross-flutter-pods',
  );
  final build = fs.directory(output);
  if (build.existsSync()) await build.delete(recursive: true);
  final target =
      runtime.extensions.applicationTargetName(context.projectRoot) ?? 'Runner';
  // Both helpers declare a placeholder pod. The app links the engine itself.
  final enginePod = context.dartNative ? 'DartNativeCore' : 'Flutter';
  final products = await runtime.runner.log.logStep(
    'Compiling Pods.xcodeproj',
    () => buildPods(
      platform: runtime.policy.swiftAppTarget,
      runner: runtime.runner,
      compiler: compiler,
      directory: directory,
      appTarget: target,
      enginePod: enginePod,
      configuration: context.xcodeConfiguration,
      minimumOs: deployment.version,
      output: output,
      frameworkSearchPaths: [runtime.policy.selectEngineSlice(xcframework)],
    ),
  );
  final assets = podAssets(
    fileSystem: fs,
    directory: directory,
    appTarget: target,
    enginePod: enginePod,
    configuration: context.xcodeConfiguration,
    minimumOs: deployment.version,
  );
  // DartNative bindings expose FFI symbols, not Flutter plugin registrants.
  final candidates = context.dartNative ? const <IosPlugin>[] : discovered;
  final registration = PluginRegistration.discover(
    candidates,
    installedPods: products.modules.keys.toSet(),
  );
  final plugins = [
    for (final plugin in candidates)
      if (products.modules.containsKey(plugin.name) &&
          plugin.pluginClassIos != null)
        IosPlugin(
          name: plugin.name,
          fileSystem: fs,
          packageRoot: plugin.packageRoot,
          sharedDarwinSource: plugin.sharedDarwinSource,
          podModule: products.modules[plugin.name],
        ),
  ];
  String? registrant;
  if (plugins.isNotEmpty) {
    final source = runtime.plugins.staging.manifest.registrantSource(
      plugins,
      verbose: runtime.runner.log.isVerbose,
      registrantSymbol: GeneratedPluginsConstants.podRegistrantSymbol,
      individualRegistrants: registration.individual,
    );
    final path = p.join(output, 'XcrossPodRegistrant.swift');
    await fs.file(path).writeAsString(source);
    final result = await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: 'XcrossPodRegistrant',
        productName: 'XcrossPodRegistrant',
        productKind: NativeTargetProductKind.staticLibrary,
        minimumOsVersion: deployment.version,
        intermediatesDir: p.join(output, 'registrant'),
        moduleCacheDirOverride: p.join(output, 'module-cache'),
        outputBinaryPath: p.join(output, 'libXcrossPodRegistrant.a'),
        swiftFiles: [path],
        swiftVersion: '5',
        parseAsLibrary: true,
        frameworkSearchPaths: products.frameworkPaths,
        swiftIncludePaths: [products.modulesDir],
        headerSearchPaths: products.headerPaths,
        moduleMapFiles: products.moduleMaps,
        emitSwiftModuleAndHeader: false,
      ),
    );
    registrant = result.binaryPath;
  }
  return FlutterPodArtifacts(
    products: products,
    registrant: registrant,
    registration: registration,
    bundles: assets.bundles,
    resources: assets.resources,
  );
}

const _helper = '''
require 'fileutils'
# Flutter's podhelper locates engine artifacts relative to its own file.
# Off macOS the SDK can be read-only and the selected engine lives in xcross.
module XcrossFlutterEngine
  def expand_path(path, base = nil)
    if base.to_s.end_with?('/flutter_tools/bin/podhelper.rb') &&
       path.to_s.end_with?('/Flutter.xcframework')
      return ENV.fetch('XCROSS_FLUTTER_XCFRAMEWORK')
    end
    super
  end
end
File.singleton_class.prepend(XcrossFlutterEngine)

if Gem.win_platform?
  module XcrossFlutterDirectories
    private
    def system(*args, **opts)
      if caller_locations(1, 1).first.path.end_with?('/flutter_tools/bin/podhelper.rb') && args.length == 3
        case args.take(2)
        when ['rm', '-rf'] then FileUtils.rm_rf(args.last); return true
        when ['mkdir', '-p'] then FileUtils.mkdir_p(args.last); return true
        end
      end
      super
    end
  end
  Kernel.prepend(XcrossFlutterDirectories)
end
''';
