// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/dartnative_command.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cli/basic/inspect_project_command.dart';

import '../cli/doctor_environment_checks_test.dart';
import '../cli/runtime_fixture.dart';

void main() {
  for (final commandName in ['dn', 'flutter']) {
    test(
      '$commandName build rejects positional entry points before I/O',
      () async {
        final runner = XcrossCli.buildRunner(
          testApplication(),
          configTerminal: TestTerminal(),
        );
        await expectLater(
          runner.run([
            commandName,
            'build',
            '--target-platform',
            'simulator',
            '--no-pub',
            'lib/alternate.dart',
          ]),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              allOf(contains('lib/alternate.dart'), contains('--target')),
            ),
          ),
        );
      },
    );
  }

  test('dn exposes only build with the Flutter build parser', () {
    final runner = XcrossCli.buildRunner(
      testApplication(),
      configTerminal: TestTerminal(),
    );
    expect(runner.commands, isNot(contains('dartnative')));
    final parent = runner.commands['dn']!;
    expect(parent.subcommands.keys, ['build']);
    final build = parent.subcommands['build']!;
    expect(build, isA<DartNativeBuildCommand>());
    expect(
      build.argParser.options.keys,
      runner.commands['flutter']!.subcommands['build']!.argParser.options.keys,
    );
    final args = runner.argParser
        .parse(['dn', 'build', '--release', '--ipa', '--sign'])
        .command!
        .command!;
    expect(args.flag('ipa'), isTrue);
    expect(args.flag('sign'), isTrue);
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
              detectFramework: detectDartNativeFramework,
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
}
