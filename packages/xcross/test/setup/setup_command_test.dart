// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/config/posix_config_host.dart';
import 'package:xcross/src/host/shared/setup/posix_setup_script.dart';
import 'package:xcross/src/host/windows/config/windows_config_host.dart';
import 'package:xcross/src/host/windows/setup/windows_setup_script.dart';
import 'package:xcross/src/shared/cli/basic/setup_command.dart';
import 'package:xcross/src/shared/cli/command_prompt.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/config/config_store.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../host_operations_fixtures.dart';

void main() {
  late Directory temporary;
  late PlatformHostInterface host;
  late ProcessRunner runner;
  late File script;
  late List<Map<String, String>> executions;
  late Directory bin;
  late XcrossConfigStore store;
  String? reported;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('xcross-setup-command-');
    bin = Directory(p.join(temporary.path, 'bin'))..createSync();
    final environment = {
      'XDG_CACHE_HOME': temporary.path,
      'LOCALAPPDATA': temporary.path,
      'HOME': temporary.path,
      'PATH': bin.path,
    };
    host = Platform.isWindows
        ? WindowsHost(
            environment: environment,
            temporaryDirectory: temporary.path,
          )
        : LinuxHost(
            environment: environment,
            temporaryDirectory: temporary.path,
          );
    store = XcrossConfigStore(
      host,
      policy: Platform.isWindows
          ? const WindowsConfigHost()
          : const PosixConfigHost(),
      directory: p.join(temporary.path, 'config'),
      environment: const {},
    );
    reported = null;
    runner = fixtureRunner(host, log: fixtureLog());
    script = File(p.join(temporary.path, 'apt.sh'))
      ..writeAsStringSync('echo setup');
    executions = [];
  });
  tearDown(() => temporary.deleteSync(recursive: true));

  Future<void> runSetup(
    FixturePrompt prompt, {
    List<String> arguments = const [],
    String? source,
    String? manifest,
    bool configured = true,
  }) {
    final command = SetupCommand(
      host: host,
      createHttpClient: () => throw StateError('unexpected HTTP'),
      runner: runner,
      scriptHost: Platform.isWindows
          ? WindowsSetupScript(host, runner)
          : PosixSetupScript(host),
      commandPrompt: prompt,
      configStore: store,
      setupSource: configured ? source ?? script.path : null,
      manifestSource: manifest,
      executeScript: (_, _, environment) async {
        executions.add(Map.of(environment)..remove('XCROSS_SETUP_RESULT'));
        if (reported case final lines?) {
          File(environment['XCROSS_SETUP_RESULT']!).writeAsStringSync(lines);
        }
      },
    );
    return (CommandRunner<void>(
      'xcross',
      'test',
    )..addCommand(command)).run(['setup', ...arguments]);
  }

  test('asks with the script name and source before running', () async {
    final prompt = FixturePrompt(answer: 'y');
    await runSetup(prompt);
    expect(prompt.asked.single, contains('apt.sh'));
    expect(prompt.asked.single, contains(script.path));
    expect(executions, [<String, String>{}]);
  });

  test('anything but yes leaves the host untouched', () async {
    for (final answer in ['', 'n', 'no', 'sure', null]) {
      await runSetup(FixturePrompt(answer: answer));
    }
    expect(executions, isEmpty);
  });

  test('refuses to run unconfirmed without a terminal', () async {
    await expectLater(
      runSetup(FixturePrompt(interactive: false)),
      throwsA(
        isA<XcrossError>().having(
          (error) => error.message,
          'message',
          contains('--yes'),
        ),
      ),
    );
    expect(executions, isEmpty);
  });

  test('--yes skips the prompt and tells the script', () async {
    final prompt = FixturePrompt(interactive: false);
    await runSetup(prompt, arguments: ['--yes']);
    expect(prompt.asked, isEmpty);
    expect(executions, [
      {'XCROSS_SETUP_ASSUME_YES': '1'},
    ]);
  });

  test('--manager conflicts with a configured setup script', () async {
    final prompt = FixturePrompt(answer: 'y');
    await expectLater(
      runSetup(prompt, arguments: ['--manager', 'apt']),
      throwsA(isA<XcrossError>()),
    );
    expect(prompt.asked, isEmpty);
    expect(executions, isEmpty);
  });

  test('a missing local script fails before asking', () async {
    final prompt = FixturePrompt(answer: 'y');
    await expectLater(
      runSetup(prompt, source: p.join(temporary.path, 'missing.sh')),
      throwsA(isA<XcrossError>()),
    );
    expect(prompt.asked, isEmpty);
    expect(executions, isEmpty);
  });

  test('logs the SHA-256 of the exact bytes it is about to run', () async {
    final output = CapturedLogOutput();
    runner = fixtureRunner(host, log: Log(output: output));
    await runSetup(FixturePrompt(answer: 'y'));
    final digest = sha256.convert(utf8.encode('echo setup')).toString();
    expect(output.text, contains(digest));
    expect(output.text, contains('apt.sh'));
  });

  group('manager manifest', testOn: '!windows', () {
    late String manifest;

    setUp(() {
      final directory = Directory(p.join(temporary.path, 'setup'))
        ..createSync();
      for (final name in ['apt', 'dnf', 'direct', 'other']) {
        File(p.join(directory.path, '$name.sh')).writeAsStringSync('# $name');
      }
      manifest = p.join(directory.path, 'managers.yaml');
      File(manifest).writeAsStringSync('''
managers:
  - name: brew
    hosts: [macos]
    detect: [brew]
    script: brew.sh
  - name: apt
    hosts: [linux]
    detect: [apt-get]
    script: apt.sh
  - name: dnf
    hosts: [linux]
    detect: [dnf]
    script: dnf.sh
  - name: direct
    hosts: [linux]
    fallback: true
    script: direct.sh
''');
    });

    void install(String executable) {
      final file = File(p.join(bin.path, executable))..writeAsStringSync('');
      Process.runSync('chmod', ['+x', file.path]);
    }

    String ran(FixturePrompt prompt) =>
        prompt.asked.lastWhere((line) => line.startsWith('Run ')).split(' ')[1];

    Future<void> setup(FixturePrompt prompt, [List<String> args = const []]) =>
        runSetup(
          prompt,
          configured: false,
          manifest: manifest,
          arguments: args,
        );

    test(
      'runs the only available manager, resolved next to the manifest',
      () async {
        install('dnf');
        final prompt = FixturePrompt(answer: 'y');
        await setup(prompt);
        expect(prompt.asked, hasLength(1));
        expect(ran(prompt), 'dnf.sh');
        expect(prompt.asked.single, contains(p.join(temporary.path, 'setup')));
      },
    );

    test('offers the fallback only when nothing else is available', () async {
      final prompt = FixturePrompt(answer: 'y');
      await setup(prompt);
      expect(ran(prompt), 'direct.sh');
    });

    test('asks which manager when several are available', () async {
      install('apt-get');
      install('dnf');
      final prompt = FixturePrompt(answers: ['7', '2', 'y']);
      await setup(prompt);
      expect(prompt.written.join(), contains('[2] dnf'));
      expect(prompt.written.join(), isNot(contains('direct')));
      expect(prompt.written.join(), contains('Invalid choice "7"'));
      expect(ran(prompt), 'dnf.sh');
    });

    test('--manager picks an entry by name, including a fallback', () async {
      install('apt-get');
      final prompt = FixturePrompt(answer: 'y');
      await setup(prompt, ['--manager', 'direct']);
      expect(ran(prompt), 'direct.sh');
    });

    test('--manager rejects unknown names', () async {
      await expectLater(
        setup(FixturePrompt(answer: 'y'), ['--manager', 'brew']),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            allOf(contains('apt, dnf, direct'), isNot(contains('brew,'))),
          ),
        ),
      );
      expect(executions, isEmpty);
    });

    test('--manager rejects a manager that is not installed', () async {
      await expectLater(
        setup(FixturePrompt(answer: 'y'), ['--manager', 'apt']),
        throwsA(isA<XcrossError>()),
      );
      expect(executions, isEmpty);
    });

    test('fails naming the manifest managers when none is available', () async {
      File(manifest).writeAsStringSync('''
managers:
  - name: apt
    hosts: [linux]
    detect: [apt-get]
    script: apt.sh
''');
      await expectLater(
        setup(FixturePrompt(answer: 'y')),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            allOf(contains('apt'), contains('setup_managers:')),
          ),
        ),
      );
    });

    test('a configured setup: script wins over the manifest', () async {
      install('apt-get');
      final prompt = FixturePrompt(answer: 'y');
      await runSetup(prompt, manifest: manifest);
      expect(ran(prompt), 'apt.sh');
      expect(prompt.asked.single, contains(script.path));
    });

    test('saves reported toolchains into the config', () async {
      install('dnf');
      await store.save(
        XcrossConfig(
          toolchains: const XcrossConfigToolchains(llvm: ['/opt/a/bin']),
        ),
      );
      reported = 'llvm=/opt/a/bin\nllvm=/opt/b/bin\nswift=/opt/s/bin\nx=1\n';
      await setup(FixturePrompt(answer: 'y'));
      final config = (await store.load())!;
      expect(config.toolchains.llvm, ['/opt/a/bin', '/opt/b/bin']);
      expect(config.toolchains.swift, '/opt/s/bin');
    });

    test(
      'without a terminal picks the first available and says how to choose',
      () async {
        install('apt-get');
        install('dnf');
        final output = CapturedLogOutput();
        runner = fixtureRunner(host, log: Log(output: output));
        final prompt = FixturePrompt(interactive: false);
        await setup(prompt, ['--yes']);
        expect(output.text, contains('apt'));
        expect(output.text, contains('dnf'));
        expect(output.text, contains('--manager'));
        expect(prompt.asked, isEmpty);
      },
    );

    test(
      'edits toolchains in place, keeping comments and other keys',
      () async {
        install('dnf');
        await store.save(XcrossConfig());
        final file = store.selectedFile()!;
        file.writeAsStringSync(
          '# keep me\n${file.readAsStringSync()}'
          '\n# trailing note\n',
        );
        reported = 'llvm=/opt/b/bin\nswift=/opt/s/bin\n';
        await setup(FixturePrompt(answer: 'y'));
        final text = file.readAsStringSync();
        expect(text, startsWith('# keep me\n'));
        expect(text, contains('# trailing note'));
        final config = (await store.load())!;
        expect(config.toolchains.llvm, ['/opt/b/bin']);
        expect(config.toolchains.swift, '/opt/s/bin');
      },
    );

    test('leaves the config alone when nothing is reported', () async {
      install('dnf');
      await setup(FixturePrompt(answer: 'y'));
      expect(store.selectedFile(), isNull);
    });

    test('never creates a config just to save reported toolchains', () async {
      install('dnf');
      final output = CapturedLogOutput();
      runner = fixtureRunner(host, log: Log(output: output));
      reported = 'llvm=/opt/b/bin\nswift=/opt/s/bin\n';
      await setup(FixturePrompt(answer: 'y'));
      expect(store.selectedFile()?.existsSync() ?? false, isFalse);
      expect(output.text, contains('/opt/b/bin'));
      expect(output.text, contains('/opt/s/bin'));
      expect(output.text, contains('PATH'));
    });
  });
}

@internal
final class CapturedLogOutput implements LogOutput {
  final _buffer = StringBuffer();
  String get text => '$_buffer';
  @override
  bool get supportsAnsi => false;
  @override
  int get terminalColumns => 200;
  @override
  void stdout(String message) => _buffer.writeln(message);
  @override
  void stderr(String message) => _buffer.writeln(message);
  @override
  void write(String message) => _buffer.write(message);
}

@internal
final class FixturePrompt implements CommandPrompt {
  FixturePrompt({this.answer, List<String>? answers, this.interactive = true})
    : _answers = answers;
  final String? answer;
  final List<String>? _answers;
  final bool interactive;
  final asked = <String>[];
  final written = <String>[];

  @override
  bool get isInteractive => interactive;
  @override
  void write(String value) => written.add(value);
  @override
  String? readLine(String prompt) {
    asked.add(prompt);
    final queued = _answers;
    return queued == null ? answer : queued.removeAt(0);
  }

  @override
  String? readSecret(String prompt, {required String valueName}) =>
      throw StateError('unexpected secret prompt');
}
