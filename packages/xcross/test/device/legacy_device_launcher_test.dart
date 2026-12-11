import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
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
    expect(commands.map((args) => args.first), ['mounter', 'developer']);
    expect(commands.last, containsAll(['dvt', 'launch', 'com.example.app']));
  });

  test('without an image, reports tap-to-open guidance', () async {
    final commands = <List<String>>[];
    final launcher = LegacyDeviceLauncher(
      run: (args, {timeout}) async {
        commands.add(args);
        return const CapturedProcess(0, '', '');
      },
      log: testLog(),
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
  });

  test('an already mounted image is accepted', () async {
    final commands = <List<String>>[];
    final launcher = LegacyDeviceLauncher(
      run: (args, {timeout}) async {
        commands.add(args);
        if (args.first == 'mounter') throw TunnelError('AlreadyMounted');
        return const CapturedProcess(0, '', '');
      },
      log: testLog(),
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
  });
}
