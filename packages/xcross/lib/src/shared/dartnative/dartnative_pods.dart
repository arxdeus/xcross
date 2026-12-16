// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/cocoapods/pod_install.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/cocoapods/installed_pods.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';

Future<FlutterPodArtifacts> buildDartNativePods<
  T extends PlatformHostInterface
>(FlutterBuildContext<T> context, String xcframework) async {
  final runtime = context.runtime;
  final fs = runtime.host.fileSystem;
  final directory = p.join(context.projectRoot, 'ios');
  requireDartNativeBinding(fs, context.projectRoot);
  if (!fs.file(p.join(directory, 'Podfile')).existsSync()) {
    throw FlutterBuildError(
      'Missing ios/Podfile. Restore the DartNative Podfile to install dartnative_ios.',
    );
  }
  await runtime.runner.log.logStep('Installing CocoaPods', () async {
    await ensureDartNativeRoot(fs, directory, context.flutterRoot);
    await installPods(runner: runtime.runner, directory: directory);
  });
  final pods = await buildInstalledPodProducts(
    context,
    directory: directory,
    xcframework: xcframework,
    enginePod: 'DartNativeCore',
    outputName: 'xcross-dartnative-pods',
  );
  return FlutterPodArtifacts(
    products: pods.products,
    registrant: null,
    registration: PluginRegistration.empty,
    bundles: pods.bundles,
    resources: pods.resources,
  );
}

/// The upstream podhelper resolves the paths and installs the FFI bindings.
void requireDartNativeBinding(HostFileSystemInterface fs, String projectRoot) {
  final dn = fs.file(p.join(projectRoot, '.dn-plugins-dependencies'));
  final file = dn.existsSync()
      ? dn
      : fs.file(p.join(projectRoot, '.flutter-plugins-dependencies'));
  if (file.existsSync()) {
    final Object? manifest;
    try {
      manifest = jsonDecode(file.readAsStringSync());
    } on FormatException catch (e) {
      throw FlutterBuildError('${file.path}: invalid JSON: $e');
    }
    if (manifest case {'plugins': {'ios': final List<Object?> entries}}) {
      for (final entry in entries) {
        if (entry case {
          'name': 'dartnative_ios',
          'path': String(),
        } when entry['native_build'] != false) {
          return;
        }
      }
    }
  }
  throw FlutterBuildError(
    'Missing dartnative_ios binding. Add dartnative_ios to pubspec.yaml and run `dn pub get`.',
  );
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
