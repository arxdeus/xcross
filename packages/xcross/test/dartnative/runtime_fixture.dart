// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/shared/posix_paths.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/target/iphone/flutter/iphone_flutter_target.dart';

import '../flutter/flutter_test_runtime.dart';
import '../support/test_file_system.dart';

/// Keep the Linux launcher policy but use the native temp directory syntax.
@internal
FlutterBuildRuntime<LinuxHost> dnRuntime(
  String root, {
  Map<String, String> environment = const {},
  HostProcessInterface? processes,
  String? launcherTarget,
  IosAotCompilerLocator? aotCompilers,
}) {
  final paths = PosixPaths(
    environment: environment,
    context: p.Context(current: root),
    temporaryDirectory: Directory.systemTemp.path,
  );
  final host = LinuxHost(
    architecture: 'arm64',
    environment: environment,
    paths: paths,
    processes: processes,
    fileSystem: DnFixtureFiles(paths, launcherTarget),
  );
  return testFlutterRuntime(
    IPhoneFlutterTarget(IPhoneTarget(host)),
    aotCompilers: aotCompilers,
  );
}

@internal
final class DnFixtureFiles implements HostFileSystemInterface {
  DnFixtureFiles(this.paths, this.launcherTarget);
  final PosixPaths paths;
  final String? launcherTarget;
  static const io = IoFileSystem();
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      io.createArchiveLink(paths.context.absolute(destination), target);

  @override
  File file(String path) {
    final absolute = paths.context.absolute(path);
    final target = launcherTarget;
    if (target != null &&
        absolute == paths.context.absolute('flutter', 'bin', 'dn')) {
      return DnLauncherLink(absolute, target);
    }
    return io.file(absolute);
  }

  @override
  Directory directory(String path) =>
      io.directory(paths.context.absolute(path));
  @override
  Link link(String path) => io.link(paths.context.absolute(path));
  @override
  void makeExecutable(String path) => io.makeExecutable(path);
  @override
  void setPermissions(String path, int mode) => io.setPermissions(path, mode);
}

@internal
final class DnLauncherLink implements File {
  DnLauncherLink(this.path, this.target);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
  @override
  final String path;
  final String target;
  @override
  bool existsSync() => File(target).existsSync();
  @override
  String resolveSymbolicLinksSync() => File(target).resolveSymbolicLinksSync();
}
