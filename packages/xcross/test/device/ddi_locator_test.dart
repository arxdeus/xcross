// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/target/iphone/device/ddi_locator.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('xcross-ddi-locator-test-');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  void writeDdi(String directory, {bool withSignature = true}) {
    Directory(directory).createSync(recursive: true);
    File(p.join(directory, DdiLocator.imageName)).writeAsStringSync('dmg');
    if (withSignature) {
      File(
        p.join(directory, '${DdiLocator.imageName}.signature'),
      ).writeAsStringSync('sig');
    }
  }

  PlatformHostInterface hostFor({
    required String configRoot,
    Map<String, String> environment = const {},
    HostFileSystemInterface? fileSystem,
  }) {
    if (Platform.isWindows) {
      return WindowsHost(
        environment: {'APPDATA': configRoot, ...environment},
        fileSystem: fileSystem,
      );
    }
    if (Platform.isMacOS) {
      return MacOSHost(
        environment: {'HOME': configRoot, ...environment},
        fileSystem: fileSystem,
      );
    }
    return LinuxHost(
      environment: {'XDG_CONFIG_HOME': configRoot, ...environment},
      fileSystem: fileSystem,
    );
  }

  test('searches explicitDir, then XCROSS_DDI_DIR, then configRoot', () {
    final explicitRoot = p.join(temp.path, 'explicit');
    final envRoot = p.join(temp.path, 'env');
    final configBase = p.join(temp.path, 'config');
    final hostWithEnv = hostFor(
      configRoot: configBase,
      environment: {'XCROSS_DDI_DIR': envRoot},
    );
    final defaultRoot = p.join(
      hostWithEnv.paths.configRoot,
      'xcross',
      'DeviceSupport',
    );

    writeDdi(p.join(explicitRoot, '16.4'));
    writeDdi(p.join(envRoot, '16.4'));
    writeDdi(p.join(defaultRoot, '16.4'));

    final locator = DdiLocator(host: hostWithEnv);

    expect(
      locator.find('16.4', explicitDir: explicitRoot)?.image,
      p.join(explicitRoot, '16.4', DdiLocator.imageName),
    );
    expect(
      locator.find('16.4')?.image,
      p.join(envRoot, '16.4', DdiLocator.imageName),
    );

    final fallbackLocator = DdiLocator(host: hostFor(configRoot: configBase));
    expect(
      fallbackLocator.find('16.4')?.image,
      p.join(defaultRoot, '16.4', DdiLocator.imageName),
    );
  });

  test('ignores empty or whitespace explicitDir (--ddi "")', () {
    final configBase = p.join(temp.path, 'config');
    final host = hostFor(configRoot: configBase);
    final defaultRoot = p.join(
      host.paths.configRoot,
      'xcross',
      'DeviceSupport',
    );
    writeDdi(p.join(defaultRoot, '16.4'));

    final locator = DdiLocator(host: host);

    expect(
      locator.find('16.4', explicitDir: '')?.image,
      p.join(defaultRoot, '16.4', DdiLocator.imageName),
    );
    expect(
      locator.find('16.4', explicitDir: '   ')?.image,
      p.join(defaultRoot, '16.4', DdiLocator.imageName),
    );
  });

  test(
    'uses HostEnvironmentInterface.lookup (case-insensitive on Windows)',
    () {
      final envRoot = p.join(temp.path, 'win-ddi');
      writeDdi(p.join(envRoot, '16.4'));

      final host = WindowsHost(
        environment: {
          'xcross_ddi_dir': r'C:\win-ddi',
          'APPDATA': r'C:\appdata',
        },
        fileSystem: WindowsMappedTestFileSystem(
          virtualRoot: r'C:\win-ddi',
          realRoot: envRoot,
        ),
      );
      final locator = DdiLocator(host: host);

      expect(
        locator.find('16.4')?.image,
        r'C:\win-ddi\16.4\DeveloperDiskImage.dmg',
      );
    },
  );

  test('sorts version folders numerically so 16.10 beats 16.9', () {
    final root = p.join(temp.path, 'ddi');
    writeDdi(p.join(root, '16.9'));
    writeDdi(p.join(root, '16.10'));
    writeDdi(p.join(root, '16.2'));
    writeDdi(p.join(root, '16'));

    final locator = DdiLocator(host: hostFor(configRoot: temp.path));

    expect(
      locator.find('16.5', explicitDir: root)?.image,
      p.join(root, '16.10', DdiLocator.imageName),
    );
  });

  test('prefers exact minor version, then build suffix, then other minor', () {
    final root = p.join(temp.path, 'ddi');
    writeDdi(p.join(root, '16.4 (20E247)'));
    writeDdi(p.join(root, '16.10'));
    writeDdi(p.join(root, '15.7'));

    final locator = DdiLocator(host: hostFor(configRoot: temp.path));

    expect(
      locator.find('16.4', explicitDir: root)?.image,
      p.join(root, '16.4 (20E247)', DdiLocator.imageName),
    );
    expect(
      locator.find('16.4.1', explicitDir: root)?.image,
      p.join(root, '16.4 (20E247)', DdiLocator.imageName),
    );

    writeDdi(p.join(root, '16.4'));
    expect(
      locator.find('16.4', explicitDir: root)?.image,
      p.join(root, '16.4', DdiLocator.imageName),
    );
    expect(
      locator.find('16.4.1', explicitDir: root)?.image,
      p.join(root, '16.4', DdiLocator.imageName),
    );
  });

  test('accepts image directly in root and ignores incomplete pairs', () {
    final root = p.join(temp.path, 'direct');
    writeDdi(root, withSignature: false);
    writeDdi(p.join(root, '16.4'));

    final locator = DdiLocator(host: hostFor(configRoot: temp.path));
    expect(
      locator.find('16.4', explicitDir: root)?.image,
      p.join(root, '16.4', DdiLocator.imageName),
    );

    writeDdi(root);
    expect(
      locator.find('16.4', explicitDir: root)?.image,
      p.join(root, DdiLocator.imageName),
    );
  });

  test('returns null when only another major version exists', () {
    final root = p.join(temp.path, 'ddi');
    writeDdi(p.join(root, '15.7'));

    final locator = DdiLocator(host: hostFor(configRoot: temp.path));
    expect(locator.find('16.4', explicitDir: root), isNull);
  });

  test(
    testOn: '!windows',
    'matches symlinked version folders and ignores dangling symlinks',
    () {
      final root = p.join(temp.path, 'ddi');
      final realTarget = p.join(temp.path, 'xcode-support', '16.4 (20E247)');
      writeDdi(realTarget);
      Directory(root).createSync(recursive: true);
      Link(p.join(root, '16.4')).createSync(realTarget);
      Link(p.join(root, '16.5')).createSync(p.join(temp.path, 'missing'));

      final locator = DdiLocator(host: hostFor(configRoot: temp.path));
      expect(
        locator.find('16.4', explicitDir: root)?.image,
        p.join(root, '16.4', DdiLocator.imageName),
      );
      expect(
        locator.find('16.5', explicitDir: root)?.image,
        p.join(root, '16.4', DdiLocator.imageName),
      );
    },
  );

  test('skips unreadable roots on FileSystemException and falls back', () {
    final readableRoot = p.join(temp.path, 'fallback');
    writeDdi(p.join(readableRoot, '16.4'));

    final host = hostFor(
      configRoot: temp.path,
      environment: {'XCROSS_DDI_DIR': readableRoot},
      fileSystem: UnreadableRootTestFileSystem(
        unreadableRoot: p.join(temp.path, 'unreadable'),
      ),
    );
    final locator = DdiLocator(host: host);

    expect(
      locator.find('16.4', explicitDir: p.join(temp.path, 'unreadable'))?.image,
      p.join(readableRoot, '16.4', DdiLocator.imageName),
    );
  });
}

@internal
final class UnreadableRootTestFileSystem implements HostFileSystemInterface {
  const UnreadableRootTestFileSystem({required this.unreadableRoot});

  final String unreadableRoot;

  @override
  File file(String path) => File(path);

  @override
  Directory directory(String path) =>
      path == unreadableRoot ? UnreadableDirectory(path) : Directory(path);

  @override
  Link link(String path) => Link(path);

  @override
  void makeExecutable(String path) {}

  @override
  void setPermissions(String path, int mode) {}

  @override
  Future<void> createArchiveLink(String destination, String target) =>
      Link(destination).create(target);
}

@internal
final class UnreadableDirectory implements Directory {
  UnreadableDirectory(this.path);

  @override
  final String path;

  @override
  bool existsSync() => true;

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => throw FileSystemException('Permission denied', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class WindowsMappedTestFileSystem implements HostFileSystemInterface {
  const WindowsMappedTestFileSystem({
    required this.virtualRoot,
    required this.realRoot,
  });

  final String virtualRoot;
  final String realRoot;

  String _map(String path) {
    final normalized = path.replaceAll(r'\', '/');
    final prefix = virtualRoot.replaceAll(r'\', '/');
    if (normalized == prefix) return realRoot;
    if (normalized.startsWith('$prefix/')) {
      final tail = normalized.substring(prefix.length + 1).split('/');
      return p.joinAll([realRoot, ...tail]);
    }
    return path;
  }

  @override
  File file(String path) => File(_map(path));

  @override
  Directory directory(String path) => Directory(_map(path));

  @override
  Link link(String path) => Link(_map(path));

  @override
  void makeExecutable(String path) {}

  @override
  void setPermissions(String path, int mode) {}

  @override
  Future<void> createArchiveLink(String destination, String target) =>
      Link(_map(destination)).create(target);
}
