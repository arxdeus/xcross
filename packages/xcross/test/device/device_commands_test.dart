// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cli/basic/inspect_command.dart';
import 'package:xcross/src/target/iphone/cli/basic/diagnostics/crashes_command.dart';
import 'package:xcross/src/target/iphone/cli/basic/diagnostics/logs_command.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/crash_reports.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/crash_tools.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/device_codes.dart';

import '../device_diagnostics_support/devicelog_schema.dart';
import '../device_diagnostics_support/fake_device_backend.dart';
import '../support/test_file_system.dart';

void main() {
  late Directory temp;
  late List<int> out;
  late StreamController<void> interrupts;
  final schema = loadDevicelogSchema();

  setUp(() {
    temp = Directory.systemTemp.createTempSync('xcross_device_cmds_');
    out = [];
    interrupts = StreamController<void>.broadcast();
  });
  tearDown(() async {
    await interrupts.close();
    temp.deleteSync(recursive: true);
  });

  String text() => utf8.decode(out);

  const appId = 'com.example.app';
  final apps = {
    appId: appEntry(
      executable: 'Runner',
      entitlements: {
        'aps-environment': 'development',
        'application-identifier': 'TEAMID1234.$appId',
      },
    ),
  };

  CommandRunner<void> runner(
    FakeDeviceBackend backend, {
    Duration pushCheckpoint = const Duration(seconds: 30),
  }) => CommandRunner<void>('xcross', 'test')
    ..addCommand(
      InspectCommand(
        fileSystem: const IoFileSystem(),
        write: (value) => out.addAll(utf8.encode(value)),
        subcommands: [
          LogsCommand(
            backend: backend,
            fileSystem: const IoFileSystem(),
            writeBytes: out.addAll,
            interrupts: () => interrupts.stream,
            pushCheckpoint: pushCheckpoint,
          ),
          CrashesCommand(
            backend: backend,
            fileSystem: const IoFileSystem(),
            paths: p.context,
            cacheRoot: temp.path,
            writeBytes: out.addAll,
          ),
        ],
      ),
    );

  group('xcross inspect logs', () {
    test('app lines stream across a relaunch', () async {
      final backend = FakeDeviceBackend(
        apps: apps,
        lines: [
          syslogLine(process: 'SpringBoard', message: 'noise'),
          syslogLine(process: 'Runner', message: 'first launch', pid: 10),
          'not json',
          syslogLine(process: 'Runner', message: 'after relaunch', pid: 11),
        ],
      );
      await runner(backend).run(['inspect', 'logs', '--app', appId]);
      final shown = text();
      expect(shown, startsWith('Waiting for Runner logs'));
      expect(shown, contains('Runner[10] N first launch'));
      expect(shown, contains('Runner[11] N after relaunch'));
      expect(shown, isNot(contains('noise')));
      expect(backend.calls, ['ensure:-', 'apps', 'syslog']);
    });

    test('filters and --save write the same lines', () async {
      final save = p.join(temp.path, 'nested', 'out.log');
      await runner(
        FakeDeviceBackend(
          lines: [
            syslogLine(process: 'apsd', message: 'Token ok', level: 'ERROR'),
            syslogLine(process: 'apsd', message: 'token low', level: 'INFO'),
            syslogLine(process: 'x', message: 'token', level: 'ERROR'),
          ],
        ),
      ).run([
        'inspect',
        'logs',
        '--process',
        'apsd',
        '--level',
        'error',
        '--grep',
        'TOKEN',
        '--save',
        save,
      ]);
      expect(text(), contains('Token ok'));
      expect(text(), isNot(contains('token low')));
      expect(File(save).readAsStringSync(), text());
    });

    test('an interrupt or --duration stops a live stream cleanly', () async {
      final backend = FakeDeviceBackend(
        keepOpen: true,
        lines: [syslogLine(process: 'apsd', message: 'hello')],
      );
      final run = runner(backend).run(['inspect', 'logs']);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      interrupts.add(null);
      await run;
      expect(backend.session!.stopped, isTrue);
      expect(text(), contains('hello'));

      out.clear();
      final timed = FakeDeviceBackend(keepOpen: true);
      await runner(timed).run(['inspect', 'logs', '--duration', '1']);
      expect(timed.session!.stopped, isTrue);
    });

    test('push diagnosis at the checkpoint and at the end', () async {
      final backend = FakeDeviceBackend(
        apps: apps,
        keepOpen: true,
        lines: [
          syslogLine(process: 'Runner', message: 'APNS device token received'),
        ],
      );
      final run = runner(
        backend,
        pushCheckpoint: const Duration(milliseconds: 50),
      ).run(['inspect', 'logs', '--app', appId, '--preset', 'push']);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      interrupts.add(null);
      await run;
      final shown = text();
      expect(
        RegExp('Push diagnosis for $appId').allMatches(shown),
        hasLength(2),
      );
      expect(shown, contains('verdict: registered_no_delivery'));
      expect(shown, contains('★ '));
    });

    test('--json emits schema-valid NDJSON events', () async {
      await runner(
        FakeDeviceBackend(
          apps: apps,
          lines: [syslogLine(process: 'Runner', message: 'push token م')],
        ),
      ).run(['inspect', 'logs', '--app', appId, '--preset', 'push', '--json']);
      final events = const LineSplitter().convert(text());
      expect(events.map((e) => (jsonDecode(e) as Map)['type']), [
        'notice',
        'devicelog',
        'diagnosis',
      ]);
      for (final event in events) {
        expect(event.codeUnits.every((u) => u <= 0x7e), isTrue);
        expect(schema.validate(jsonDecode(event)), isEmpty, reason: event);
      }
    });

    test('default output masks the device id and tokens', () async {
      await runner(
        FakeDeviceBackend(
          lines: [
            syslogLine(
              process: 'apsd',
              message: 'device 00008020-001A2B3C4D5E6F70 token ${'ab' * 32}',
            ),
          ],
        ),
      ).run(['inspect', 'logs']);
      expect(text(), isNot(contains('00008020')));
      expect(text(), isNot(contains('abab')));
      out.clear();
      await runner(
        FakeDeviceBackend(
          lines: [syslogLine(process: 'apsd', message: 'token ${'ab' * 32}')],
        ),
      ).run(['inspect', 'logs', '--show-sensitive']);
      expect(text(), contains('ab' * 32));
    });

    test('usage and coded errors', () async {
      await expectLater(
        runner(
          FakeDeviceBackend(),
        ).run(['inspect', 'logs', '--preset', 'push']),
        throwsA(isA<UsageException>()),
      );
      await expectLater(
        runner(
          FakeDeviceBackend(),
        ).run(['inspect', 'logs', '--app', 'missing.app']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            startsWith('[app.not_installed]'),
          ),
        ),
      );
      await expectLater(
        runner(
          FakeDeviceBackend(
            ensureError: DeviceFailure(DeviceCodes.notTrusted, 'locked'),
          ),
        ).run(['inspect', 'logs']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            startsWith('[device.not_trusted]'),
          ),
        ),
      );
      await expectLater(
        runner(
          FakeDeviceBackend(streamErrors: ['UserDeniedPairing']),
        ).run(['inspect', 'logs']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            startsWith('[device.not_trusted]'),
          ),
        ),
      );
      await expectLater(
        runner(
          FakeDeviceBackend(streamErrors: ['connection reset']),
        ).run(['inspect', 'logs']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            startsWith('[device.syslog_failed]'),
          ),
        ),
      );
      await expectLater(
        runner(
          FakeDeviceBackend(streamException: StateError('stream boom')),
        ).run(['inspect', 'logs']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            startsWith('[device.syslog_failed]'),
          ),
        ),
      );
      await expectLater(
        runner(
          FakeDeviceBackend(),
        ).run(['inspect', 'logs', '--save', temp.path]),
        throwsA(isA<CliError>()),
      );
      final failedSave = p.join(temp.path, 'closed_on_error.log');
      await expectLater(
        runner(
          FakeDeviceBackend(syslogError: Exception('boom')),
        ).run(['inspect', 'logs', '--save', failedSave]),
        throwsException,
      );
      expect(File(failedSave).existsSync(), isTrue);
    });
  });

  group('xcross inspect crash', () {
    const ips =
        '{"app_name":"Runner"}\n'
        '{"exception":{"type":"EXC_BAD_ACCESS","signal":"SIGSEGV"},'
        '"faultingThread":0,"usedImages":[{"name":"Runner"}],'
        '"threads":[{"frames":[{"imageIndex":0,"imageOffset":64}]}]}';
    FakeDeviceBackend backend() => FakeDeviceBackend(
      apps: apps,
      crashes: [
        '/Retired',
        '/Runner-2026-10-01-101500.ips',
        '/Other-2026-11-01-080000.ips',
        '/Runner-2026-11-01-090000.ips',
      ],
      crashFiles: {
        'Runner-2026-11-01-090000.ips': ips,
        'Runner-2026-10-01-101500.ips': ips,
      },
    );

    test('retired reports stay listed, once each', () async {
      await runner(
        FakeDeviceBackend(
          apps: apps,
          crashes: [
            '/Retired',
            '/Runner-2026-11-01-090000.ips',
            '/Retired/Runner-2026-11-01-090000.ips',
            '/Retired/Runner-2026-09-01-070000.ips',
          ],
          crashFiles: {
            'Runner-2026-11-01-090000.ips': ips,
            'Runner-2026-09-01-070000.ips': ips,
          },
        ),
      ).run(['inspect', 'crash', 'list', '--app', appId]);
      final lines = const LineSplitter().convert(text());
      expect(lines, hasLength(2));
      expect(lines.last, contains('Runner-2026-09-01-070000.ips'));
    });

    test('list newest first with exception types', () async {
      await runner(backend()).run(['inspect', 'crash', 'list', '--app', appId]);
      final lines = const LineSplitter().convert(text());
      expect(lines, hasLength(2));
      expect(
        lines.first,
        startsWith('2026-11-01 09:00:00  Runner  EXC_BAD_ACCESS'),
      );
      expect(lines.last, contains('Runner-2026-10-01-101500.ips'));
      out.clear();
      await runner(backend()).run(['inspect', 'crash', 'list', '--json']);
      for (final line in const LineSplitter().convert(text())) {
        expect(schema.validate(jsonDecode(line)), isEmpty, reason: line);
      }
    });

    test('a retired report is pulled from /Retired', () async {
      final dir = p.join(temp.path, 'retired');
      await runner(
        FakeDeviceBackend(
          apps: apps,
          crashes: ['/Retired', '/Retired/Runner-2026-11-01-090000.ips'],
          crashFiles: {'Runner-2026-11-01-090000.ips': ips},
        ),
      ).run(['inspect', 'crash', 'pull', '--latest', '--out', dir]);
      final saved = File(
        p.join(dir, 'Retired', 'Runner-2026-11-01-090000.ips'),
      );
      expect(saved.existsSync(), isTrue);
      expect(
        text(),
        contains(p.join('Retired', 'Runner-2026-11-01-090000.ips')),
      );
      expect(text(), contains('exception: EXC_BAD_ACCESS (SIGSEGV)'));
    });

    test('--app also takes the process name of an app that is '
        'no longer installed', () async {
      await runner(
        backend(),
      ).run(['inspect', 'crash', 'list', '--app', 'Runner']);
      expect(const LineSplitter().convert(text()), hasLength(2));
      await expectLater(
        runner(backend()).run(['inspect', 'crash', 'list', '--app', 'Nothing']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            startsWith('[app.not_installed]'),
          ),
        ),
      );
    });

    test('the saved path is shown without the long-path prefix', () {
      const summary = CrashReportSummary(
        exceptionType: null,
        signal: null,
        frames: [],
      );
      expect(
        const PulledCrash(r'\\?\C:\r\Runner.ips', summary).shownPath,
        r'C:\r\Runner.ips',
      );
      expect(
        const PulledCrash(r'\\?\UNC\srv\share\a.ips', summary).shownPath,
        r'\\srv\share\a.ips',
      );
      expect(const PulledCrash('/tmp/a.ips', summary).shownPath, '/tmp/a.ips');
    });

    test('a report that cannot be copied is an error', () async {
      await expectLater(
        runner(
          FakeDeviceBackend(
            apps: apps,
            crashes: ['/Runner-2026-11-01-090000.ips'],
          ),
        ).run([
          'inspect',
          'crash',
          'pull',
          '--latest',
          '--out',
          p.join(temp.path, 'x'),
        ]),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            contains('could not be copied'),
          ),
        ),
      );
      expect(text(), isNot(contains('Saved')));
    });

    test('pull --latest saves and summarises', () async {
      final dir = p.join(temp.path, 'reports');
      await runner(backend()).run([
        'inspect',
        'crash',
        'pull',
        '--latest',
        '--app',
        appId,
        '--out',
        dir,
      ]);
      expect(
        File(p.join(dir, 'Runner-2026-11-01-090000.ips')).existsSync(),
        isTrue,
      );
      expect(text(), contains('exception: EXC_BAD_ACCESS (SIGSEGV)'));
      expect(text(), contains('Runner  +64'));
      out.clear();
      await runner(backend()).run([
        'inspect',
        'crash',
        'pull',
        r'C:\Retired\Runner-2026-11-01-090000.ips',
        '--out',
        p.join(temp.path, 'win-sep'),
      ]);
      expect(text(), contains('Saved'));
      await expectLater(
        runner(
          backend(),
        ).run(['inspect', 'crash', 'pull', 'Nope-2026-01-01-000000.ips']),
        throwsA(
          isA<CliError>().having(
            (e) => e.message,
            'message',
            startsWith('[crash.not_found]'),
          ),
        ),
      );
    });

    test('crash list scopes cache directory per UDID', () async {
      final first = FakeDeviceBackend(
        udid: 'UDID-ONE',
        apps: apps,
        crashes: ['/Runner-2026-11-01-090000.ips'],
        crashFiles: {'Runner-2026-11-01-090000.ips': ips},
      );
      final second = FakeDeviceBackend(
        udid: 'UDID-TWO',
        apps: apps,
        crashes: ['/Runner-2026-11-01-090000.ips'],
        crashFiles: {'Runner-2026-11-01-090000.ips': ips},
      );
      await runner(first).run(['inspect', 'crash', 'list']);
      await runner(second).run(['inspect', 'crash', 'list']);
      expect(first.pullDirectories.single, endsWith('UDID-ONE'));
      expect(second.pullDirectories.single, endsWith('UDID-TWO'));
      expect(
        first.pullDirectories.single,
        isNot(second.pullDirectories.single),
      );
    });

    test('pullAndRead ignores directories and unreadable files', () async {
      final dir = p.join(temp.path, 'mixed');
      Directory(
        p.join(dir, 'Runner-2026-10-01-101500.ips'),
      ).createSync(recursive: true);
      final fake = FakeDeviceBackend(
        crashes: [
          '/Runner-2026-10-01-101500.ips',
          '/Runner-2026-11-01-090000.ips',
        ],
        crashFiles: {'Runner-2026-11-01-090000.ips': ips},
      );
      final tools = CrashTools(
        backend: fake,
        fileSystem: const IoFileSystem(),
        paths: p.context,
        cacheRoot: temp.path,
        writeBytes: out.addAll,
      );
      final pulled = await tools.pullAndRead('U1', [
        CrashName.tryParse('/Runner-2026-10-01-101500.ips')!,
        CrashName.tryParse('/Runner-2026-11-01-090000.ips')!,
      ], dir);
      expect(pulled.keys, ['Runner-2026-11-01-090000.ips']);
    });
  });

  test('20000 lines filtered and formatted under 10 s', () async {
    final lines = [
      for (var i = 0; i < 20000; i++)
        syslogLine(
          process: i.isEven ? 'Runner' : 'bluetoothd',
          message: 'line $i token ${'ab' * 32}',
          pid: i,
        ),
    ];
    final stopwatch = Stopwatch()..start();
    await runner(
      FakeDeviceBackend(apps: apps, lines: lines),
    ).run(['inspect', 'logs', '--app', appId]);
    stopwatch.stop();
    expect(
      const LineSplitter().convert(text()).where((l) => l.contains('Runner[')),
      hasLength(10000),
    );
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
  });
}
