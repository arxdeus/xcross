import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/cli/basic/doctor_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';

import '../device/test_log_output.dart';

void main() {
  late List<int> bytes;
  late Log log;

  setUp(() {
    bytes = [];
    final events = NdjsonEvents(bytes.addAll);
    log = Log(output: events.logOutput, events: events);
  });

  List<Map<String, Object?>> decoded() => [
    for (final line in const LineSplitter().convert(utf8.decode(bytes)))
      (jsonDecode(line) as Map).cast<String, Object?>(),
  ];

  test(
    'reports CLI failures as coded events and keeps text mode unchanged',
    () {
      XcrossCli.reportFailure(
        log,
        'error: [device.not_found] No iPhone is connected.\n'
        'hint: Connect it and tap Trust.',
      );
      expect(decoded().single, {
        'v': 1,
        'type': 'error',
        'code': 'device.not_found',
        'message': 'No iPhone is connected.',
        'hint': 'Connect it and tap Trust.',
      });

      final output = TestLogOutput();
      XcrossCli.reportFailure(Log(output: output), 'error: boom');
      expect(output.messages, ['error: boom']);
    },
  );

  test('doctor reports each check to machine consumers', () async {
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        DoctorCommand(
          framework: 'Flutter',
          log: log,
          sections: [
            DoctorSection(
              'Device service',
              () async => const [
                DoctorCheck.success('usbmuxd', 'Found', path: '/run/usbmuxd'),
                DoctorCheck.warning('Developer disk image', 'Not found'),
              ],
            ),
          ],
        ),
      );
    await runner.run(['doctor']);
    expect(decoded().where((event) => event['type'] == 'check'), [
      {
        'v': 1,
        'type': 'check',
        'section': 'Device service',
        'name': 'usbmuxd',
        'status': 'success',
        'message': 'Found',
        'path': '/run/usbmuxd',
      },
      {
        'v': 1,
        'type': 'check',
        'section': 'Device service',
        'name': 'Developer disk image',
        'status': 'warning',
        'message': 'Not found',
        'path': null,
      },
    ]);
  });
}
