// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/target/iphone/device/legacy_device_launcher.dart';

import 'test_log_output.dart';

void main() {
  test('mounts the supplied image, then launches through DVT', () async {
    final commands = <List<String>>[];
    final launcher = LegacyDeviceLauncher(
      run: (args, {timeout}) async {
        commands.add(args);
        return const CapturedProcess(0, '', '');
      },
      log: testLog(),
    );

    final launched = await launcher.launch(
      udid: 'U16',
      bundleId: 'com.example.app',
      osVersion: '16.7',
      ddi: (image: '/ddi/DeveloperDiskImage.dmg', signature: '/ddi/image.sig'),
    );

    expect(launched, isTrue);
    expect(commands, [
      [
        'mounter',
        'mount-developer',
        '/ddi/DeveloperDiskImage.dmg',
        '/ddi/image.sig',
        '--udid',
        'U16',
      ],
      ['developer', 'dvt', 'launch', '--udid', 'U16', '--', 'com.example.app'],
    ]);
  });

  test(
    'without an image, reports tap-to-open guidance without xcross logs',
    () async {
      final commands = <List<String>>[];
      final output = TestLogOutput();
      final launcher = LegacyDeviceLauncher(
        run: (args, {timeout}) async {
          commands.add(args);
          return const CapturedProcess(0, '', '');
        },
        log: Log(output: output),
      );

      expect(
        await launcher.launch(
          udid: 'U16',
          bundleId: 'com.example.app',
          osVersion: '16.7',
          ddi: null,
        ),
        isFalse,
      );
      expect(commands, isEmpty);
      expect(output.messages.join('\n'), contains('iOS 16.7'));
      expect(output.messages.join('\n'), isNot(contains('xcross logs')));
    },
  );

  test('an already mounted image completes the step without failing', () async {
    final commands = <List<String>>[];
    final output = AnsiTestLogOutput();
    final launcher = LegacyDeviceLauncher(
      run: (args, {timeout}) async {
        commands.add(args);
        if (args.first == 'mounter') throw TunnelError('AlreadyMounted');
        return const CapturedProcess(0, '', '');
      },
      log: Log(output: output),
    );

    expect(
      await launcher.launch(
        udid: 'U16',
        bundleId: 'com.example.app',
        osVersion: '16.7',
        ddi: (image: '/ddi/image.dmg', signature: '/ddi/image.sig'),
      ),
      isTrue,
    );
    expect(commands, hasLength(2));
    expect(
      output.messages.join('\n'),
      isNot(contains('✗')),
      reason: 'AlreadyMounted must not print a failed step',
    );
  });
}

@internal
final class AnsiTestLogOutput implements LogOutput {
  final messages = <String>[];

  @override
  bool get supportsAnsi => true;

  @override
  int get terminalColumns => 80;

  @override
  void stdout(String message) => messages.add(message);

  @override
  void stderr(String message) => messages.add(message);

  @override
  void write(String message) => messages.add(message);
}
