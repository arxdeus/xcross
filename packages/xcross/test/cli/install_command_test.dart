// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/install_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../device/test_log_output.dart';

void main() {
  late Directory temp;
  late List<Map<String, Object?>> installs;
  late TestLogOutput logOutput;
  late List<String> madeExecutable;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('xcross-install-test-');
    installs = [];
    logOutput = TestLogOutput();
    madeExecutable = [];
  });
  tearDown(() => temp.deleteSync(recursive: true));

  CommandRunner<void> runner({
    Future<void> Function(String appPath, void Function() onInstalled)?
    onDeviceCall,
  }) => CommandRunner<void>('xcross', 'test')
    ..addCommand(
      InstallCommand(
        fileSystem: NativeInstallFileSystem(madeExecutable),
        paths: p.context,
        temporaryRoot: temp.path,
        log: Log(output: logOutput),
        installOnDevice:
            ({
              required appPath,
              required bundleId,
              required selector,
              required mode,
              required ddiDirectory,
              required launch,
              required resign,
              required onInstalled,
            }) async {
              installs.add({
                'app': p.basename(appPath),
                'appPath': appPath,
                'bundleId': bundleId,
                'selector': selector,
                'mode': mode,
                'ddiDirectory': ddiDirectory,
                'launch': launch,
                'resign': resign,
                'executable': File(p.join(appPath, 'Runner')).existsSync(),
                'binaryPlist':
                    String.fromCharCodes(
                      File(
                        p.join(appPath, 'Info.plist'),
                      ).readAsBytesSync().take(8),
                    ) ==
                    'bplist00',
              });
              if (onDeviceCall != null) {
                await onDeviceCall(appPath, onInstalled);
              }
            },
      ),
    );

  Uint8List binaryInfo(String id) => Uint8List.sublistView(
    PropertyListSerialization.dataWithPropertyList({'CFBundleIdentifier': id}),
  );

  String writeIpa(
    Map<String, List<int>> entries, {
    String name = 'in.ipa',
    Set<String> executable = const {},
    Map<String, String> symlinks = const {},
  }) {
    final archive = Archive();
    for (final MapEntry(:key, :value) in entries.entries) {
      final entry = ArchiveFile.bytes(key, value);
      if (executable.contains(key)) entry.mode = 0x1ed;
      archive.add(entry);
    }
    for (final MapEntry(:key, :value) in symlinks.entries) {
      archive.add(ArchiveFile.symlink(key, value));
    }
    final file = File(p.join(temp.path, name))
      ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    return file.path;
  }

  Matcher installError() => throwsA(isA<XcrossError>());

  test('an IPA is extracted and handed to the device install', () async {
    final ipa = writeIpa(
      {
        'Payload/Runner.app/Info.plist': binaryInfo('com.example.ipa'),
        'Payload/Runner.app/Runner': [0xcf, 0xfa, 0xed, 0xfe],
      },
      executable: {'Payload/Runner.app/Runner'},
    );
    await runner().run([
      'install',
      ipa,
      '--udid',
      'U1',
      '--usb',
      '--ddi',
      '/custom/ddi',
      '--no-launch',
    ]);
    expect(installs.single, {
      'app': 'Runner.app',
      'appPath': isA<String>(),
      'bundleId': 'com.example.ipa',
      'selector': 'U1',
      'mode': DeviceSearchMode.usb,
      'ddiDirectory': '/custom/ddi',
      'launch': false,
      'resign': true,
      'executable': true,
      'binaryPlist': false,
    });
    expect(
      madeExecutable.map(p.basename),
      contains('Runner'),
      reason: 'executable bit forwarded via HostFileSystemInterface',
    );
    expect(
      temp.listSync().where(
        (e) => p.basename(e.path).startsWith('xcross-install-'),
      ),
      isEmpty,
      reason: 'work folder removed',
    );
  });

  test('standard device flags (-d, --wifi, default mode) are parsed', () async {
    final ipa = writeIpa({
      'Payload/Runner.app/Info.plist': binaryInfo('com.example.flags'),
      'Payload/Runner.app/Runner': [0xcf, 0xfa, 0xed, 0xfe],
    });

    await runner().run(['install', ipa, '-d', 'MyPhone', '--wifi']);
    expect(installs.last['selector'], 'MyPhone');
    expect(installs.last['mode'], DeviceSearchMode.wifi);

    await runner().run(['install', ipa]);
    expect(installs.last['selector'], isNull);
    expect(installs.last['mode'], DeviceSearchMode.all);
  });

  test(
    'onInstalled deletes the temporary work directory before launch',
    () async {
      final ipa = writeIpa({
        'Payload/Runner.app/Info.plist': binaryInfo('com.example.cleanup'),
        'Payload/Runner.app/Runner': [0xcf, 0xfa, 0xed, 0xfe],
      });
      var existedDuringInstall = false;
      var existedAfterCallback = true;

      await runner(
        onDeviceCall: (appPath, onInstalled) async {
          existedDuringInstall = Directory(appPath).existsSync();
          onInstalled();
          existedAfterCallback = Directory(appPath).existsSync();
        },
      ).run(['install', ipa]);

      expect(existedDuringInstall, isTrue);
      expect(existedAfterCallback, isFalse);
    },
  );

  test(
    '--no-resign installs the bundle byte-identical (binary plist kept)',
    () async {
      final ipa = writeIpa({
        'Payload/Runner.app/Info.plist': binaryInfo('com.example.signed'),
        'Payload/Runner.app/Runner': [0xcf, 0xfa, 0xed, 0xfe],
      });
      await runner().run(['install', ipa, '--no-resign']);
      expect(installs.single['resign'], isFalse);
      expect(installs.single['binaryPlist'], isTrue);
      expect(installs.single['bundleId'], 'com.example.signed');
    },
  );

  test('warns when re-signing an app containing SC_Info', () async {
    final ipa = writeIpa({
      'Payload/Runner.app/Info.plist': binaryInfo('com.example.encrypted'),
      'Payload/Runner.app/SC_Info/Runner.sinf': [1, 2, 3],
    });
    await runner().run(['install', ipa]);
    expect(
      logOutput.messages.any((line) => line.contains('SC_Info')),
      isTrue,
      reason: 'should warn when re-signing an App Store encrypted bundle',
    );

    logOutput.messages.clear();
    await runner().run(['install', ipa, '--no-resign']);
    expect(logOutput.messages.any((line) => line.contains('SC_Info')), isFalse);
  });

  test(
    'a .app is copied (even with trailing slashes), never modified in place',
    () async {
      final app = Directory(p.join(temp.path, 'My.app'))..createSync();
      File(p.join(app.path, 'Info.plist')).writeAsStringSync(
        PropertyListSerialization.stringWithPropertyList({
          'CFBundleIdentifier': 'com.example.app',
        }),
      );
      File(p.join(app.path, 'Target.txt')).writeAsStringSync('hello');

      await runner().run(['install', '${app.path}//']);

      expect(installs.single['bundleId'], 'com.example.app');
      expect(installs.single['launch'], isTrue);
      expect(app.listSync(followLinks: false), hasLength(2));
    },
  );

  test(
    'a .app copy preserves symlinks so --no-resign keeps CodeResources intact',
    () async {
      final app = Directory(p.join(temp.path, 'Linked.app'))..createSync();
      File(p.join(app.path, 'Info.plist')).writeAsStringSync(
        PropertyListSerialization.stringWithPropertyList({
          'CFBundleIdentifier': 'com.example.linked',
        }),
      );
      File(p.join(app.path, 'Target.txt')).writeAsStringSync('hello');
      try {
        Link(p.join(app.path, 'Alias.txt')).createSync('Target.txt');
      } on FileSystemException {
        markTestSkipped('host does not allow creating symlinks');
        return;
      }

      var copiedIsLink = false;
      String? copiedTarget;
      await runner(
        onDeviceCall: (appPath, _) async {
          final link = Link(p.join(appPath, 'Alias.txt'));
          copiedIsLink =
              FileSystemEntity.typeSync(link.path, followLinks: false) ==
              FileSystemEntityType.link;
          if (copiedIsLink) copiedTarget = link.targetSync();
        },
      ).run(['install', '${app.path}//', '--no-resign']);

      expect(installs.single['bundleId'], 'com.example.linked');
      expect(copiedIsLink, isTrue);
      expect(copiedTarget, 'Target.txt');
    },
  );

  group('IPA archive hardening', () {
    test('fails loudly on path traversal entries', () async {
      final ipa = writeIpa({
        'Payload/Runner.app/Info.plist': binaryInfo('com.example.ipa'),
        'Payload/Runner.app/../../evil': [1],
      });
      await expectLater(runner().run(['install', ipa]), installError());
      expect(File(p.join(temp.path, 'evil')).existsSync(), isFalse);
      expect(installs, isEmpty);
    });

    test('fails loudly on Windows drive letter segments', () async {
      final ipa = writeIpa({
        'Payload/Runner.app/Info.plist': binaryInfo('com.example.ipa'),
        'Payload/Runner.app/C:/evil.txt': [1],
      });
      await expectLater(runner().run(['install', ipa]), installError());
      expect(installs, isEmpty);
    });

    test('fails loudly on NTFS alternate data stream colon segments', () async {
      final ipa = writeIpa({
        'Payload/Runner.app/Info.plist': binaryInfo('com.example.ipa'),
        r'Payload/Runner.app/file.txt:$DATA': [1],
      });
      await expectLater(runner().run(['install', ipa]), installError());
      expect(installs, isEmpty);
    });

    test('fails loudly on trailing dot/space traversal segments', () async {
      final ipa = writeIpa({
        'Payload/Runner.app/Info.plist': binaryInfo('com.example.ipa'),
        'Payload/Runner.app/.. /evil.txt': [1],
      });
      await expectLater(runner().run(['install', ipa]), installError());
      expect(installs, isEmpty);
    });

    test('fails loudly on symlink entries inside an IPA', () async {
      final ipa = writeIpa(
        {'Payload/Runner.app/Info.plist': binaryInfo('com.example.ipa')},
        symlinks: {'Payload/Runner.app/link': 'Info.plist'},
      );
      await expectLater(runner().run(['install', ipa]), installError());
      expect(installs, isEmpty);
    });

    test('fails loudly on corrupt or non-zip IPA files', () async {
      final bad = File(p.join(temp.path, 'notazip.ipa'))
        ..writeAsBytesSync([0x01, 0x02, 0x03, 0x04]);
      await expectLater(runner().run(['install', bad.path]), installError());
      expect(installs, isEmpty);
    });

    test('fails on unsupported input and IPAs without one app', () async {
      await expectLater(
        runner().run(['install', p.join(temp.path, 'missing.ipa')]),
        installError(),
      );
      await expectLater(
        runner().run([
          'install',
          writeIpa({
            'Payload/readme.txt': [1],
          }, name: 'zero.ipa'),
        ]),
        installError(),
      );
      await expectLater(
        runner().run([
          'install',
          writeIpa({
            'Payload/One.app/Info.plist': binaryInfo('com.example.one'),
            'Payload/Two.app/Info.plist': binaryInfo('com.example.two'),
          }, name: 'two.ipa'),
        ]),
        installError(),
      );
      await expectLater(
        runner().run(['install']),
        throwsA(isA<UsageException>()),
      );
      expect(installs, isEmpty);
    });
  });
}

/// dart:io-backed host file system for this test.
@internal
final class NativeInstallFileSystem implements HostFileSystemInterface {
  const NativeInstallFileSystem(this.madeExecutable);

  final List<String> madeExecutable;

  @override
  File file(String path) => File(path);
  @override
  Directory directory(String path) => Directory(path);
  @override
  Link link(String path) => Link(path);
  @override
  void makeExecutable(String path) => madeExecutable.add(path);
  @override
  void setPermissions(String path, int mode) {}
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      Link(destination).create(target);
}
