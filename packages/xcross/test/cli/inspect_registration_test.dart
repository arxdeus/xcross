// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:apple_developer_kit/shared/http/apple_http_client.dart';
import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/composition/host/linux_xcross_context.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cli/basic/inspect_command.dart';
import 'package:xcross/src/shared/cli/basic/inspect_project_command.dart';
import 'package:xcross/src/shared/cli/internal/xcross_runner.dart';
import 'package:xcross/src/shared/config/runtime_config.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
import 'package:xcross/src/shared/update/release_lookup.dart';
import 'package:xcross/src/target/iphone/device/signing_http_client_factory.dart';

import '../log_fixture.dart';
import 'doctor_environment_checks_test.dart';
import 'runtime_fixture.dart';

@internal
final class EchoTraceCommand extends Command<void> {
  EchoTraceCommand(this._run);

  final void Function() _run;

  @override
  String get name => 'probe';

  @override
  String get description => 'Probe verbose state.';

  @override
  void run() => _run();
}

void main() {
  final runner = XcrossCli.buildRunner(
    testApplication(),
    configTerminal: TestTerminal(),
  );

  test('the top-level runner registers inspect and all subcommands', () {
    final inspect = runner.commands['inspect']!;
    expect(inspect, isA<InspectCommand>());
    expect(
      runner.argParser.parse(['inspect', 'devices']).command?.command?.name,
      'devices',
    );
    expect(
      runner.argParser.parse(['inspect', 'project']).command?.command?.name,
      'project',
    );
    expect(
      runner.argParser.parse(['inspect', 'logs']).command?.command?.name,
      'logs',
    );
    expect(
      runner.argParser
          .parse(['inspect', 'crash', 'list'])
          .command
          ?.command
          ?.command
          ?.name,
      'list',
    );
    expect(
      runner.argParser
          .parse(['inspect', 'crash', 'pull'])
          .command
          ?.command
          ?.command
          ?.name,
      'pull',
    );
  });

  test('inspect --json owns stdout; the plain summary does not', () {
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'app.ipa', '--json'], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout([
        '-v',
        'inspect',
        'app.ipa',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'app.ipa'], runner),
      isFalse,
    );
  });

  test('inspect devices --json owns stdout', () {
    expect(
      XcrossCli.ownsMachineStdout([
        'inspect',
        'devices',
        '--watch',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout([
        '-v',
        'inspect',
        'devices',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'devices', '--watch'], runner),
      isFalse,
    );
  });

  test(
    'inspect project recognizes only direct DartNative dependencies',
    () async {
      final temp = Directory.systemTemp.createTempSync('inspect-dn-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final files = DoctorServiceFileSystem(p.posix, '/project', temp.path);
      Future<String> inspect(String section, {bool json = false}) async {
        files
            .file('/project/pubspec.yaml')
            .writeAsStringSync(
              'name: layout_basics\n$section:\n  dartnative: ^1.0.0\n',
            );
        final output = StringBuffer();
        final cli = CommandRunner<void>('inspect', 'test')
          ..addCommand(
            InspectProjectCommand(
              fileSystem: files,
              paths: p.posix,
              pbxReader: PbxProjectReader(files, p.posix),
              projectRoot: () => '/project',
              write: output.write,
            ),
          );
        await cli.run(['project', if (json) '--json']);
        return output.toString();
      }

      final report =
          jsonDecode(await inspect('dependencies', json: true))
              as Map<String, Object?>;
      expect(report['framework'], 'dartnative');
      expect(await inspect('dependencies'), contains('Framework: dartnative'));
      expect(
        await inspect('dev_dependencies'),
        isNot(contains('Framework: dartnative')),
      );
    },
  );

  test('inspect project --json owns stdout', () {
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'project', '--json'], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout([
        '-v',
        'inspect',
        'project',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'project'], runner),
      isFalse,
    );
  });

  test(
    'inspect logs and crash list --json own stdout; crash pull does not',
    () {
      expect(
        XcrossCli.ownsMachineStdout(['inspect', 'logs', '--json'], runner),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          '-v',
          'inspect',
          'logs',
          '--json',
        ], runner),
        isTrue,
      );
      expect(XcrossCli.ownsMachineStdout(['inspect', 'logs'], runner), isFalse);
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          'crash',
          'list',
          '--json',
        ], runner),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          '-v',
          'inspect',
          'crash',
          'list',
          '--json',
        ], runner),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', 'crash', 'list'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          'crash',
          'pull',
          '--latest',
        ], runner),
        isFalse,
      );
    },
  );

  test(
    'parent inspect --json does not leak machine stdout ownership into subcommands',
    () {
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          '--json',
          'crash',
          'pull',
          '--latest',
        ], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'crash'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          '--json',
          'crash',
          'list',
        ], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'devices'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'project'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'logs'], runner),
        isFalse,
      );
    },
  );

  test(
    'global -v does not enable verbose stdout tracing when machine stdout is owned',
    () async {
      final machineLog = testLog();
      final machineRunner =
          XcrossRunner(
            machineLog,
            'xcross',
            'test',
            ownsMachineStdout: (_) => true,
          )..addCommand(
            EchoTraceCommand(() {
              machineLog.logTrace('[pymobiledevice3] running: usbmux list');
              machineLog.output.write('{"ok":true}\n');
            }),
          );
      await machineRunner.run(['-v', 'probe']);
      expect(machineLog.isVerbose, isFalse);
      final machineOutput = (machineLog.output as TestLogOutput).messages;
      expect(machineOutput, ['{"ok":true}\n']);
      expect(jsonDecode(machineOutput.join()), {'ok': true});

      final humanLog = testLog();
      final humanRunner =
          XcrossRunner(
            humanLog,
            'xcross',
            'test',
            ownsMachineStdout: (_) => false,
          )..addCommand(
            EchoTraceCommand(() {
              humanLog.logTrace('[pymobiledevice3] running: usbmux list');
            }),
          );
      await humanRunner.run(['-v', 'probe']);
      expect(humanLog.isVerbose, isTrue);
      expect(
        (humanLog.output as TestLogOutput).messages,
        contains(contains('[pymobiledevice3] running: usbmux list')),
      );
    },
  );

  test(
    'XcrossCli.run with -v and inspect project --json keeps stdout valid JSON',
    () async {
      final application = testApplication(
        environment: const {'XCROSS_NO_UPDATE_CHECK': '1'},
      );
      final code = await XcrossCli.run(
        ['-v', 'inspect', 'project', '--json'],
        application,
        configTerminal: TestTerminal(),
      );
      expect(code, 0);
      expect(application.runtime.log.isVerbose, isFalse);
      final messages =
          (application.runtime.log.output as TestLogOutput).messages;
      expect(() => jsonDecode(messages.join()), returnsNormally);
    },
  );

  test(
    'XcrossCli.run inspect project --json detects SwiftPM/Xcode projects without pubspec.yaml',
    () async {
      final temp = Directory.systemTemp.createTempSync('inspect-swift-reg-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final files = DoctorServiceFileSystem(p.posix, '/', temp.path);
      files.directory('/project').createSync(recursive: true);
      files.file('/project/Package.swift').writeAsStringSync('''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "SwiftRegApp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "SwiftRegApp", targets: ["SwiftRegApp"])],
    targets: [.target(name: "SwiftRegApp")]
)
''');
      files
          .file('/project/xcross_project.yaml')
          .writeAsStringSync('swift:\n  org_id: com.example\n');

      const environment = {'XCROSS_NO_UPDATE_CHECK': '1', 'HOME': '/project'};
      final host = LinuxHost(
        currentDirectory: '/project',
        environment: environment,
        architecture: 'x64',
        fileSystem: files,
      );
      final log = testLog();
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
        stdoutSink: testByteSink(),
        stderrSink: testByteSink(),
        deviceConsole: TestDeviceConsole(),
        deviceSockets: const TestDeviceSockets(),
        downloader: Downloader(createClient: HttpClient.new, log: log),
        createAppleHttpClient: AppleHttpClientFactory(
          createSecurityContext: () => SecurityContext(withTrustedRoots: true),
          createHttpClient: (context) => HttpClient(context: context),
        ).createClient,
        signingHttpClients: const HttpSigningClientFactory(),
        createLocalHttpClient: HttpClient.new,
        vmOutput: VmServiceOutput(
          output: StringBuffer(),
          errors: StringBuffer(),
        ),
      );
      final config = XcrossRuntimeConfig(
        config: null,
        configPath: null,
        processEnvironment: environment,
        childEnvironment: environment,
      );
      final runner = ProcessRunner(
        host,
        log: log,
        stdinStream: const Stream.empty(),
        stdoutSink: testByteSink(),
        stderrSink: testByteSink(),
        configuration: config.processConfiguration,
      );
      final swiftHostApp = context.bind(
        config,
        runner,
        DarwinSdkRepository(host, log: log),
        DarwinToolchainResolver(runner, context.toolchainLocations),
      );
      final code = await XcrossCli.run(
        ['-v', 'inspect', 'project', '--json'],
        swiftHostApp,
        configTerminal: TestTerminal(),
      );
      expect(code, 0);
      expect(swiftHostApp.runtime.log.isVerbose, isFalse);
      final messages =
          (swiftHostApp.runtime.log.output as TestLogOutput).messages;
      final decoded = jsonDecode(messages.join()) as Map<String, Object?>;
      expect(decoded['type'], 'project_inspect');
      expect(decoded['bundleId'], 'com.example.SwiftRegApp');
    },
  );
}
