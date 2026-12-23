// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dart_ios/pod_products.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/cocoapods/installed_pods.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

Future<DartIosPodArtifacts> buildDartNativePods<
  T extends PlatformHostInterface
>(DartIosBuildContext<T> context, String xcframework) async {
  final runtime = context.runtime;
  final fs = runtime.host.fileSystem;
  final directory = p.join(context.projectRoot, 'ios');
  await requireDartNativeBinding(fs, context.projectRoot);
  await runtime.runner.log.logStep('Installing CocoaPods', () async {
    await ensureDartNativeRoot(fs, directory, context.flutterRoot);
    // dn delegates plugin installation to flutter_tools/bin/podhelper.rb,
    // including its POSIX directory commands that fail in Windows cmd.exe.
    await installFlutterPods(
      runner: runtime.runner,
      directory: directory,
      xcframework: xcframework,
    );
  });
  final pods = await buildInstalledPodProducts(
    context,
    directory: directory,
    xcframework: xcframework,
    enginePod: 'DartNativeCore',
    outputName: 'xcross-dartnative-pods',
  );
  return DartIosPodArtifacts(
    products: pods.products,
    registrant: null,
    registration: PluginRegistration.empty,
    bundles: pods.bundles,
    resources: pods.resources,
    buildExtensionPods: pods.buildExtensionPods,
  );
}

/// The upstream podhelper resolves the paths and installs the FFI bindings.
Future<void> requireDartNativeBinding(
  HostFileSystemInterface fs,
  String projectRoot,
) async {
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
          'path': final String path,
        } when entry['native_build'] != false) {
          // An empty plugin graph can remove the DN manifest while leaving
          // legacy metadata behind. Check the package the podhelper would use.
          final resolved = await findPackageConfigAndUri(
            Uri.directory(p.absolute(projectRoot)),
            loader: (uri) async {
              final config = fs.file(p.fromUri(uri));
              return config.existsSync() ? await config.readAsBytes() : null;
            },
          );
          final root = resolved?.config['dartnative_ios']?.root;
          if (root != null &&
              path.isNotEmpty &&
              p.equals(p.fromUri(root), p.absolute(projectRoot, path))) {
            return;
          }
          break;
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
