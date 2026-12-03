// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io'; // studio: 050

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/update/install_layout.dart';
import 'package:xcross/src/shared/update/update_host_policy.dart';

@internal
final class WindowsUpdatePolicy implements UpdateHostPolicy {
  const WindowsUpdatePolicy(this.host, this.privileges);
  final WindowsHostInterface host;
  final HostPrivilegesInterface privileges;

  @override
  String releaseAsset() => switch (host.architecture) {
    'x64' => 'xcross-windows-x64.zip',
    'arm64' => 'xcross-windows-arm64.zip',
    _ => throw XcrossError(
      'no prebuilt xcross release for windows/${host.architecture}; build from source instead',
    ),
  };

  @override
  Future<FileSwapOperations> prepare(InstallLayout layout) async {
    if (!layout.isWritable) {
      await privileges.ensureElevated(
        deniedMessage:
            'Updating xcross in ${layout.binDir} requires Administrator.\nOpen PowerShell with "Run as administrator" and retry.',
      );
      if (!layout.isWritable) {
        throw XcrossError(
          'The installation directory is not writable: ${layout.binDir}',
        );
      }
    }
    return WindowsFileSwapOperations(host);
  }
}

@internal
final class WindowsFileSwapOperations
    implements FileSwapOperations, TreeSwapOperations {
  const WindowsFileSwapOperations(this.host);
  final PlatformHostInterface host;

  // studio: 050 — the simulator payload folder (libexec\sim).
  @override
  Future<bool> treeExists(String path) =>
      Future.value(host.fileSystem.directory(path).existsSync());

  @override
  Future<void> copyTree(String source, String target) async {
    final from = host.fileSystem.directory(source);
    final prefix = from.path.replaceAll(RegExp(r'[\\/]+$'), '');
    final paths = host.paths.context;
    await host.fileSystem.directory(target).create(recursive: true);
    for (final entity in from.listSync(recursive: true)) {
      final relative = entity.path
          .substring(prefix.length)
          .replaceFirst(RegExp(r'^[\\/]+'), '');
      final destination = paths.joinAll([
        target,
        ...relative.split(RegExp(r'[\\/]')),
      ]);
      if (entity is Directory) {
        await host.fileSystem.directory(destination).create(recursive: true);
      } else if (entity is File) {
        await host.fileSystem.file(destination).parent.create(recursive: true);
        await entity.copy(host.fileSystem.file(destination).path);
      }
    }
  }

  @override
  Future<void> moveTree(String source, String target) async {
    await host.fileSystem
        .directory(source)
        .rename(host.fileSystem.directory(target).path);
  }

  @override
  Future<void> deleteTree(String path) async {
    await host.fileSystem.directory(path).delete(recursive: true);
  }

  @override
  Future<bool> exists(String path) =>
      Future.value(host.fileSystem.file(path).existsSync());

  @override
  Future<void> copy(String source, String target) async {
    await host.fileSystem.file(source).copy(host.fileSystem.file(target).path);
  }

  @override
  Future<void> move(String source, String target) async {
    await host.fileSystem
        .file(source)
        .rename(host.fileSystem.file(target).path);
  }

  @override
  Future<void> delete(String path) async {
    await host.fileSystem.file(path).delete();
  }
}
