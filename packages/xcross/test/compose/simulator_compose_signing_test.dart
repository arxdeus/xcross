// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/host/linux/compose/linux_compose_host.dart';
import 'package:xcross/src/host/macos/compose/macos_compose_host.dart';
import 'package:xcross/src/host/windows/compose/windows_compose_host.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/compose/compose_host.dart';
import 'package:xcross/src/target/simulator/compose/simulator_compose_target.dart';

import '../apple/support/linkable_macho_fixture.dart';
import '../host_operations_fixtures.dart';

@internal
final class ForwardSlashFileSystem implements HostFileSystemInterface {
  const ForwardSlashFileSystem();

  String _native(String path) => path.replaceAll(r'\', '/');

  @override
  File file(String path) => File(_native(path));
  @override
  Directory directory(String path) => Directory(_native(path));
  @override
  Link link(String path) => Link(_native(path));
  @override
  void makeExecutable(String path) {}
  @override
  void setPermissions(String path, int mode) {}
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      link(destination).create(target);
}

void main() {
  bool hasCodeSignature(Uint8List bytes) {
    final file = MachOFile.parse(
      bytes,
      invalid: (msg) => throw StateError(msg),
    );
    return file.commands.any((c) => c.type == 0x1d);
  }

  Uint8List dylibBytes() {
    final bytes = linkableMachO();
    ByteData.sublistView(bytes).setUint32(12, 0x6, Endian.little);
    return bytes;
  }

  for (final hostKind in ['macos', 'linux', 'windows']) {
    test(
      'SimulatorComposeTarget signs frameworks, dylibs, and Runner in-process on $hostKind without codesign',
      testOn: hostKind == 'windows' ? null : '!windows',
      () async {
        final root = Directory.systemTemp.createTempSync('sim-compose-sign-');
        addTearDown(() => root.deleteSync(recursive: true));

        final SimulatorComposeTarget<PlatformHostInterface> target;
        if (hostKind == 'macos') {
          final host = MacOSHost(
            architecture: 'arm64',
            temporaryDirectory: root.path,
          );
          target = SimulatorComposeTarget(
            SimulatorTarget(host),
            MacOSComposeHost(host),
          );
        } else if (hostKind == 'linux') {
          final host = LinuxHost(
            architecture: 'x64',
            temporaryDirectory: root.path,
          );
          target = SimulatorComposeTarget(
            SimulatorTarget(host),
            LinuxComposeHost(host),
          );
        } else {
          final host = WindowsHost(
            architecture: 'x64',
            temporaryDirectory: root.path,
            fileSystem: Platform.isWindows
                ? null
                : const ForwardSlashFileSystem(),
          );
          target = SimulatorComposeTarget(
            SimulatorTarget(host),
            WindowsComposeHost(host, runningExecutable: '/unused-xcross'),
          );
        }

        final fs = target.host.fileSystem;
        final paths = target.host.paths.context;
        final appDir = paths.join(root.path, 'Example.app');
        final fwDir = paths.join(appDir, 'Frameworks', 'Shared.framework');
        final dylibPath = paths.join(
          appDir,
          'Frameworks',
          'libswiftCompatibilitySpan.dylib',
        );
        fs.directory(fwDir).createSync(recursive: true);

        void writePlist(String dir, String id, String exec) {
          final xml = PropertyListSerialization.stringWithPropertyList({
            'CFBundleIdentifier': id,
            'CFBundleExecutable': exec,
          });
          fs.file(paths.join(dir, 'Info.plist')).writeAsStringSync(xml);
        }

        writePlist(appDir, 'com.example.compose', 'Runner');
        writePlist(fwDir, 'com.example.shared', 'Shared');
        final runnerPath = paths.join(appDir, 'Runner');
        final fwBinPath = paths.join(fwDir, 'Shared');
        fs.file(runnerPath).writeAsBytesSync(linkableMachO());
        fs.file(fwBinPath).writeAsBytesSync(dylibBytes());
        fs.file(dylibPath).writeAsBytesSync(dylibBytes());
        fs
            .file(paths.join(appDir, 'Frameworks', 'README'))
            .writeAsStringSync('x');

        final composeHost = target.toolchainHost;
        expect(composeHost, isA<ComposeHost<PlatformHostInterface>>());

        await target.finishBundle(
          appDir,
          fixtureRunner(target.host, log: fixtureLog()),
        );

        for (final signedPath in [runnerPath, fwBinPath, dylibPath]) {
          expect(
            hasCodeSignature(fs.file(signedPath).readAsBytesSync()),
            isTrue,
          );
        }
        expect(
          fs
              .file(paths.join(appDir, 'Frameworks', 'README'))
              .readAsStringSync(),
          'x',
        );
      },
    );
  }
}
