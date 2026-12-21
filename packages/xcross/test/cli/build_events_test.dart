// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:apple_developer_kit/shared/http/apple_http_client.dart';
import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/compose_build_command.dart';
import 'package:xcross/src/composition/cli/flutter_build_command.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/composition/host/linux_xcross_context.dart';
import 'package:xcross/src/composition/native_runtime.dart';
import 'package:xcross/src/shared/cli/basic/doctor_command.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/update/release_lookup.dart';
import 'package:xcross/src/shared/update/update_check.dart';
import 'package:xcross/src/target/iphone/device/signing_http_client_factory.dart';

import '../device/test_log_output.dart' as device_log;
import '../log_fixture.dart' as log_fixture;
import 'doctor_environment_checks_test.dart';
import 'runtime_fixture.dart';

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

  test('eventsFromHost respects host environment lookup rules', () {
    final linux = LinuxHost(
      environment: const {'XCROSS_EVENTS': 'ndjson'},
      architecture: 'x64',
    );
    expect(XcrossCli.eventsFromHost(linux, bytes.addAll), isNotNull);

    final linuxWrongCase = LinuxHost(
      environment: const {'xcross_events': 'ndjson'},
      architecture: 'x64',
    );
    expect(XcrossCli.eventsFromHost(linuxWrongCase, bytes.addAll), isNull);

    final windowsLowerCase = WindowsHost(
      environment: const {'xcross_events': ' NDJSON '},
      architecture: 'x64',
    );
    expect(XcrossCli.eventsFromHost(windowsLowerCase, bytes.addAll), isNotNull);

    final windowsText = WindowsHost(
      environment: const {'XCROSS_EVENTS': 'text'},
      architecture: 'x64',
    );
    expect(XcrossCli.eventsFromHost(windowsText, bytes.addAll), isNull);
  });

  test('createNativeXcrossContext keeps events disabled by default', () {
    final context = createNativeXcrossContext();
    expect(context.log.events, isNull);

    final sink = EventLogOutputSink(log);
    sink.write('Choose 1 or 2: ');
    expect(decoded().single, {
      'v': 1,
      'type': 'log',
      'level': 'info',
      'message': 'Choose 1 or 2: ',
      'stream': 'stdout',
    });
  });

  test(
    'createNativeXcrossContext frames deviceConsole and vmOutput in event mode',
    () {
      final events = NdjsonEvents(bytes.addAll);
      final context = createNativeXcrossContext(events: events);

      expect(context.log.events, same(events));
      expect(context.outputHasTerminal, isFalse);
      expect(context.deviceConsole, isA<EventDeviceConsole>());
      expect(context.deviceConsole.inputHasTerminal, isFalse);
      expect(context.deviceConsole.outputHasTerminal, isFalse);
      expect(context.deviceConsole.readLine(), isNull);

      context.deviceConsole.writeln('device log line');
      context.deviceConsole.write('prompt chunk');
      context.deviceConsole.add(utf8.encode('gdb line 1\ngdb line 2\n'));
      context.vmOutput.output.write('vm stdout line\n');
      context.vmOutput.errors.write('vm stderr 1\nvm stderr 2\n');

      expect(decoded(), [
        {
          'v': 1,
          'type': 'log',
          'level': 'info',
          'message': 'device log line',
          'stream': 'stdout',
        },
        {
          'v': 1,
          'type': 'log',
          'level': 'info',
          'message': 'prompt chunk',
          'stream': 'stdout',
        },
        {
          'v': 1,
          'type': 'log',
          'level': 'info',
          'message': 'gdb line 1',
          'stream': 'stdout',
        },
        {
          'v': 1,
          'type': 'log',
          'level': 'info',
          'message': 'gdb line 2',
          'stream': 'stdout',
        },
        {
          'v': 1,
          'type': 'log',
          'level': 'info',
          'message': 'vm stdout line',
          'stream': 'stdout',
        },
        {
          'v': 1,
          'type': 'log',
          'level': 'info',
          'message': 'vm stderr 1',
          'stream': 'stderr',
        },
        {
          'v': 1,
          'type': 'log',
          'level': 'info',
          'message': 'vm stderr 2',
          'stream': 'stderr',
        },
      ]);
    },
  );

  test(
    'ownsMachineStdoutArgs identifies completion, flutter dap, and inspect --json',
    () {
      expect(XcrossCli.ownsMachineStdoutArgs(const ['completion']), isTrue);
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['completion', '--', 'xcross']),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['-v', 'completion']),
        isTrue,
      );
      expect(XcrossCli.ownsMachineStdoutArgs(const ['flutter', 'dap']), isTrue);
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['-v', 'flutter', 'dap']),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', 'app.ipa', '--json']),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          '-v',
          'inspect',
          '--json',
          '--normalize',
          'app.ipa',
        ]),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', 'project', '--json']),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          'devices',
          '--watch',
          '--json',
        ]),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          'logs',
          '--app',
          'com.example.app',
          '--json',
        ]),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          '-v',
          'inspect',
          'crash',
          'list',
          '--app',
          'com.example.app',
          '--json',
        ]),
        isTrue,
      );

      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', 'app.ipa']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', 'project']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          'devices',
          '--watch',
        ]),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', 'logs']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          'logs',
          '--grep',
          '--json',
        ]),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', 'crash', 'list']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          'crash',
          'pull',
          '--latest',
        ]),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', '--json', 'project']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', '--json', 'devices']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['inspect', '--json', 'logs']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          '--json',
          'crash',
          'list',
        ]),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          '--json',
          'crash',
          'pull',
          '--latest',
        ]),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          'inspect',
          'project',
          '--json',
          '--help',
        ]),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const [
          '--help',
          'inspect',
          'project',
          '--json',
        ]),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['flutter', 'build']),
        isFalse,
      );
      expect(XcrossCli.ownsMachineStdoutArgs(const ['--help']), isFalse);
      expect(XcrossCli.ownsMachineStdoutArgs(const ['--version']), isFalse);
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['--help', 'completion']),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdoutArgs(const ['--unknown', 'completion']),
        isFalse,
      );
    },
  );

  test(
    'inspect --json stays raw JSON and omits done event even when XCROSS_EVENTS=ndjson is set',
    () async {
      const args = ['inspect', 'project', '--json'];
      expect(XcrossCli.ownsMachineStdoutArgs(args), isTrue);

      final host = LinuxHost(
        environment: const {
          'XCROSS_EVENTS': 'ndjson',
          'XCROSS_NO_UPDATE_CHECK': '1',
        },
        architecture: 'x64',
      );
      final events = XcrossCli.ownsMachineStdoutArgs(args)
          ? null
          : XcrossCli.eventsFromHost(host, bytes.addAll);
      expect(events, isNull);

      final plainOutput = device_log.TestLogOutput();
      final application = testApplication(
        log: Log(output: plainOutput, events: events),
        environment: const {
          'XCROSS_EVENTS': 'ndjson',
          'XCROSS_NO_UPDATE_CHECK': '1',
        },
      );
      final code = await XcrossCli.run(
        args,
        application,
        configTerminal: TestTerminal(),
      );
      expect(code, 0);
      expect(bytes, isEmpty);
      final raw = plainOutput.messages.join();
      final parsed = jsonDecode(raw) as Map<String, Object?>;
      expect(parsed, isNot(containsPair('type', 'done')));
      expect(parsed, contains('groups'));

      // Even if a Log with events is passed directly to XcrossCli.run,
      // ownsMachineStdout suppresses the trailing {"type":"done"} event.
      final directEvents = NdjsonEvents(bytes.addAll);
      final directApp = testApplication(
        log: Log(output: device_log.TestLogOutput(), events: directEvents),
        environment: const {'XCROSS_NO_UPDATE_CHECK': '1'},
      );
      expect(
        await XcrossCli.run(args, directApp, configTerminal: TestTerminal()),
        0,
      );
      expect(bytes, isEmpty);
    },
  );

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

      final output = device_log.TestLogOutput();
      XcrossCli.reportFailure(Log(output: output), 'error: boom');
      expect(output.messages, ['error: boom']);
    },
  );

  group('XcrossCli.run exit codes and framing', () {
    test('emits done with exitCode 0 for --version', () async {
      final application = testApplication(log: log);
      final code = await XcrossCli.run(
        const ['--version'],
        application,
        configTerminal: TestTerminal(),
      );
      expect(code, 0);
      final all = decoded();
      expect(all.last, {'v': 1, 'type': 'done', 'exitCode': 0});
    });

    test('frames --help and subcommand --help as log events', () async {
      final printed = <String>[];
      final application = testApplication(log: log);
      final code = await runZoned(
        () => XcrossCli.run(
          const ['flutter', '--help'],
          application,
          configTerminal: TestTerminal(),
        ),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => printed.add(line),
        ),
      );
      expect(code, 0);
      expect(printed, isEmpty, reason: 'help text must not leak via print()');
      final all = decoded();
      expect(
        all.any(
          (e) =>
              e['type'] == 'log' &&
              '${e['message']}'.contains('Usage: xcross flutter'),
        ),
        isTrue,
      );
      expect(all.last, {'v': 1, 'type': 'done', 'exitCode': 0});
    });

    test('emits error and done with exitCode 64 on usage error', () async {
      final application = testApplication(log: log);
      final code = await XcrossCli.run(
        const ['--not-a-real-flag'],
        application,
        configTerminal: TestTerminal(),
      );
      expect(code, 64);
      final all = decoded();
      expect(all.any((e) => e['type'] == 'error'), isTrue);
      expect(all.last, {'v': 1, 'type': 'done', 'exitCode': 64});
    });

    test('emits error and done with exitCode 1 on command failure', () async {
      final application = testApplication(log: log);
      final code = await XcrossCli.run(
        const ['config'],
        application,
        configTerminal: TestTerminal(),
      );
      expect(code, 1);
      final all = decoded();
      expect(all.any((e) => e['type'] == 'error'), isTrue);
      expect(all.last, {'v': 1, 'type': 'done', 'exitCode': 1});
    });

    test('disables UpdateCheck in NDJSON event mode', () {
      final host = LinuxHost(architecture: 'x64');
      final check = UpdateCheck(
        host,
        log: log,
        outputHasTerminal: true,
        releaseLookup: const ReleaseLookup(createClient: HttpClient.new),
        released: true,
      );
      expect(check.isEnabled(ownsStdout: false), isFalse);
    });

    test(
      'runApplication emits error and done when config loading fails',
      () async {
        final temp = Directory.systemTemp.createTempSync('xcross_cfg_err_');
        addTearDown(() => temp.deleteSync(recursive: true));
        final configPath = p.join(temp.path, 'xcross.yaml');
        File(configPath).writeAsStringSync('not: [valid: yaml');
        final host = LinuxHost(
          environment: {'XCROSS_CONFIG': configPath},
          architecture: 'x64',
        );
        final context = LinuxXcrossHostContext(
          host,
          abi: Abi.linuxX64,
          commandPrompt: TestCommandPrompt(),
          releaseLookup: const ReleaseLookup(createClient: HttpClient.new),
          outputHasTerminal: false,
          createHttpClient: http.Client.new,
          executable: '/test/xcross',
          log: log,
          stdinStream: const Stream.empty(),
          stdoutSink: log_fixture.testByteSink(),
          stderrSink: log_fixture.testByteSink(),
          deviceConsole: TestDeviceConsole(),
          deviceSockets: const TestDeviceSockets(),
          downloader: Downloader(createClient: HttpClient.new, log: log),
          createAppleHttpClient: AppleHttpClientFactory(
            createSecurityContext: () =>
                SecurityContext(withTrustedRoots: true),
            createHttpClient: (context) => HttpClient(context: context),
          ).createClient,
          signingHttpClients: const HttpSigningClientFactory(
            createClient: http.Client.new,
          ),
          createLocalHttpClient: HttpClient.new,
          vmOutput: VmServiceOutput(
            output: StringBuffer(),
            errors: StringBuffer(),
          ),
        );

        final code = await context.runApplication(const [
          '--version',
        ], configTerminal: TestTerminal());
        expect(code, 1);
        final all = decoded();
        expect(all.any((e) => e['type'] == 'error'), isTrue);
        expect(all.last, {'v': 1, 'type': 'done', 'exitCode': 1});
      },
    );
  });

  test('doctor reports checks without blank log events', () async {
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
            DoctorSection(
              'Toolchain',
              () async => const [DoctorCheck.success('swift', 'Found')],
            ),
          ],
        ),
      );
    await runner.run(['doctor']);
    final all = decoded();
    expect(all.where((event) => event['type'] == 'check'), [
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
      {
        'v': 1,
        'type': 'check',
        'section': 'Toolchain',
        'name': 'swift',
        'status': 'success',
        'message': 'Found',
        'path': null,
      },
    ]);
    expect(
      all.where((e) => e['type'] == 'log' && e['message'] == ''),
      isEmpty,
      reason: 'blank separator lines must not become empty log events',
    );
  });

  test(
    'doctor emits warning check event for unusable configured PATH linker',
    () async {
      final fixture = DoctorServiceFixture(
        baseHost: LinuxHost(
          currentDirectory: '/fixture',
          environment: const {'HOME': '/fixture'},
        ),
        configuredPath: const ['/fixture/swift/bin'],
      );
      addTearDown(fixture.dispose);
      final linker = fixture.addLinker('/fixture/swift/bin');
      fixture.processes.iosProbeFailures[linker] =
          'ld64.lld: error: unknown platform: ios';

      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          DoctorCommand(
            framework: 'Flutter',
            log: log,
            sections: [
              DoctorSection(
                'iOS toolchain',
                fixture.checks.configuredPathLinkers,
              ),
            ],
          ),
        );
      await runner.run(['doctor']);
      final checks = decoded()
          .where((event) => event['type'] == 'check')
          .toList();
      expect(checks, [
        {
          'v': 1,
          'type': 'check',
          'section': 'iOS toolchain',
          'name': 'Configured PATH',
          'status': 'warning',
          'message':
              '[toolchain.path_linker_unusable] [/fixture/swift/bin] '
              'ld64.lld cannot link iOS: error: unknown platform: ios. '
              'Remove it from environment.PATH in your xcross config.',
          'path': '/fixture/swift/bin',
        },
      ]);
    },
  );

  group('artifact events', () {
    test(
      'FlutterBuildCommand emits app/ipa only after signing succeeds',
      () async {
        Future<void> runFlutterBuild(
          List<String> args, {
          bool failSign = false,
        }) async {
          final application = testApplication(log: log);
          final runner = CommandRunner<void>('xcross', 'test')
            ..addCommand(
              FlutterBuildCommand.withSeams(
                application.runtime,
                application.pymd,
                pack: (options) async => const PackResult(
                  outputPath: 'build/Runner.app',
                  bundleId: 'dev.example.app',
                ),
                sign:
                    ({
                      required appPath,
                      required bundleId,
                      required projectRoot,
                    }) async {
                      if (failSign) throw XcrossError('signing failed');
                      return 'XCR-T.$bundleId';
                    },
                packageIpa: (appPath) async => 'build/Runner.ipa',
              ),
            );
          await runner.run(['build', ...args]);
        }

        await expectLater(
          runFlutterBuild(const ['--sign'], failSign: true),
          throwsA(isA<XcrossError>()),
        );
        expect(decoded().where((e) => e['type'] == 'artifact'), isEmpty);

        bytes.clear();
        await runFlutterBuild(const ['--sign']);
        expect(decoded().where((e) => e['type'] == 'artifact'), [
          {
            'v': 1,
            'type': 'artifact',
            'kind': 'app',
            'path': 'build/Runner.app',
          },
        ]);

        bytes.clear();
        await runFlutterBuild(const ['--sign', '--ipa']);
        expect(decoded().where((e) => e['type'] == 'artifact'), [
          {
            'v': 1,
            'type': 'artifact',
            'kind': 'ipa',
            'path': 'build/Runner.ipa',
          },
        ]);
      },
    );

    test(
      'ComposeBuildCommand emits app, ipa, and framework artifacts',
      () async {
        Future<void> runComposeBuild(
          List<String> args, {
          PackOutputKind kind = PackOutputKind.app,
          bool failSign = false,
        }) async {
          final runner = CommandRunner<void>('xcross', 'test')
            ..addCommand(
              ComposeBuildCommand.withSeams(
                log: log,
                packOperation:
                    ({
                      required options,
                      required requireRunnableApp,
                      required targetPlatform,
                    }) async => PackResult(
                      outputPath: kind == PackOutputKind.framework
                          ? 'build/Shared.framework'
                          : 'build/ComposeApp.app',
                      bundleId: 'dev.example.compose',
                      kind: kind,
                    ),
                sign:
                    ({
                      required appPath,
                      required bundleId,
                      required projectRoot,
                      required udid,
                      required deviceSelector,
                    }) async {
                      if (failSign) throw XcrossError('signing failed');
                      return 'XCR-T.$bundleId';
                    },
                packageIpa: (appPath) async => 'build/ComposeApp.ipa',
                logDone: log.logDone,
              ),
            );
          await runner.run(['build', ...args]);
        }

        await expectLater(
          runComposeBuild(const ['--sign'], failSign: true),
          throwsA(isA<XcrossError>()),
        );
        expect(decoded().where((e) => e['type'] == 'artifact'), isEmpty);

        bytes.clear();
        await runComposeBuild(const []);
        expect(decoded().where((e) => e['type'] == 'artifact'), [
          {
            'v': 1,
            'type': 'artifact',
            'kind': 'app',
            'path': 'build/ComposeApp.app',
          },
        ]);

        bytes.clear();
        await runComposeBuild(const ['--ipa']);
        expect(decoded().where((e) => e['type'] == 'artifact'), [
          {
            'v': 1,
            'type': 'artifact',
            'kind': 'ipa',
            'path': 'build/ComposeApp.ipa',
          },
        ]);

        bytes.clear();
        await runComposeBuild(const [
          '--framework',
        ], kind: PackOutputKind.framework);
        expect(decoded().where((e) => e['type'] == 'artifact'), [
          {
            'v': 1,
            'type': 'artifact',
            'kind': 'framework',
            'path': 'build/Shared.framework',
          },
        ]);
      },
    );
  });
}
