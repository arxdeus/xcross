// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/test_log_output.dart';
import 'support/test_process_io.dart';

void main() {
  final io = TestProcessIo();
  tearDownAll(io.close);
  final log = Log(output: TestLogOutput(emit: print));
  final constructors = <PlatformHostInterface Function(String)>[
    (root) => LinuxHost(currentDirectory: root, environment: {'PATH': '.'}),
    (root) => MacOSHost(currentDirectory: root, environment: {'PATH': '.'}),
  ];

  test(
    'relative filesystem operations stay within independent host contexts',
    () async {
      final temp = Directory.systemTemp.createTempSync('host-context-');
      addTearDown(() => temp.deleteSync(recursive: true));
      for (var index = 0; index < constructors.length; index++) {
        final firstRoot = Directory(p.join(temp.path, '$index-first'))
          ..createSync();
        final secondRoot = Directory(p.join(temp.path, '$index-second'))
          ..createSync();
        final first = constructors[index](firstRoot.path);
        final second = constructors[index](secondRoot.path);
        first.fileSystem.file('value').writeAsStringSync('first');
        second.fileSystem.file('value').writeAsStringSync('second');
        expect(first.fileSystem.file('value').readAsStringSync(), 'first');
        expect(second.fileSystem.file('value').readAsStringSync(), 'second');
        expect(
          first.fileSystem.file('value').path,
          first.paths.pathKey('value'),
        );
        first.fileSystem.directory('sub').createSync();
        expect(Directory(p.join(firstRoot.path, 'sub')).existsSync(), isTrue);
        expect(Directory(p.join(secondRoot.path, 'sub')).existsSync(), isFalse);
        await first.fileSystem.createArchiveLink('relative-link', 'value');
        expect(first.fileSystem.link('relative-link').targetSync(), 'value');
        expect(
          first.fileSystem.file('relative-link').readAsStringSync(),
          'first',
        );
        expect(second.fileSystem.link('relative-link').existsSync(), isFalse);
      }
    },
    skip: Platform.isWindows ? 'POSIX symlink semantics' : false,
  );

  test(
    'default child cwd and shell lookup use the selected snapshot',
    () async {
      final temp = Directory.systemTemp.createTempSync('host-child-context-');
      addTearDown(() => temp.deleteSync(recursive: true));
      for (var index = 0; index < constructors.length; index++) {
        final firstRoot = Directory(p.join(temp.path, '$index-first'))
          ..createSync();
        final secondRoot = Directory(p.join(temp.path, '$index-second'))
          ..createSync();
        final first = constructors[index](firstRoot.path);
        final second = constructors[index](secondRoot.path);
        ProcessRunner<PlatformHostInterface> runner(
          PlatformHostInterface host,
        ) => ProcessRunner(
          host,
          log: log,
          stdinStream: io.input,
          stdoutSink: io.output,
          stderrSink: io.error,
        );
        final firstRunner = runner(first);
        final secondRunner = runner(second);
        expect(
          (await firstRunner.run('/bin/pwd', [])).stdout.trim(),
          firstRoot.resolveSymbolicLinksSync(),
        );
        expect(
          (await secondRunner.run('/bin/pwd', [])).stdout.trim(),
          secondRoot.resolveSymbolicLinksSync(),
        );
        final sub = first.fileSystem.directory('sub')..createSync();
        expect(
          (await firstRunner.run(
            '/bin/pwd',
            [],
            workingDirectory: 'sub',
          )).stdout.trim(),
          sub.resolveSymbolicLinksSync(),
        );
        expect(
          (await firstRunner.run(
            '/bin/pwd',
            [],
            workingDirectory: secondRoot.path,
          )).stdout.trim(),
          secondRoot.resolveSymbolicLinksSync(),
        );
        first.fileSystem
            .file('only-first')
            .writeAsStringSync('#!/bin/sh\nexit 0\n');
        second.fileSystem
            .file('only-second')
            .writeAsStringSync('#!/bin/sh\nexit 0\n');
        first.fileSystem.makeExecutable('only-first');
        second.fileSystem.makeExecutable('only-second');
        expect(
          await first.processes.findOnShellPath(
            'only-first',
            environment: first.environment.values,
            includeParentEnvironment: false,
          ),
          predicate<String>(
            (value) =>
                first.paths.pathKey(value) == first.paths.pathKey('only-first'),
          ),
        );
        expect(
          await second.processes.findOnShellPath(
            'only-first',
            environment: second.environment.values,
            includeParentEnvironment: false,
          ),
          isNull,
        );
        expect(
          await second.processes.findOnShellPath(
            'only-second',
            environment: second.environment.values,
            includeParentEnvironment: false,
          ),
          predicate<String>(
            (value) =>
                second.paths.pathKey(value) ==
                second.paths.pathKey('only-second'),
          ),
        );
        final child = await first.processes.start(
          '/bin/pwd',
          [],
          includeParentEnvironment: false,
        );
        final output = child.stdout.transform(utf8.decoder).join();
        await child.stderr.drain<void>();
        expect((await output).trim(), firstRoot.resolveSymbolicLinksSync());
        expect(await child.exitCode, 0);
      }
    },
    skip: Platform.isWindows ? 'POSIX native process semantics' : false,
  );
  test(
    'shell lookup reports relative path entries under the logical cwd',
    () async {
      final temp = Directory.systemTemp.createTempSync('host-logical-cwd-');
      addTearDown(() => temp.deleteSync(recursive: true));
      for (var index = 0; index < constructors.length; index++) {
        final real = Directory(p.join(temp.path, '$index-real'))..createSync();
        final linked = p.join(temp.path, '$index-linked');
        Link(linked).createSync(real.path);
        final host = constructors[index](linked);
        host.fileSystem.file('tool').writeAsStringSync('#!/bin/sh\nexit 0\n');
        host.fileSystem.makeExecutable('tool');
        final found = await host.processes.findOnShellPath(
          'tool',
          environment: host.environment.values,
          includeParentEnvironment: false,
        );
        expect(found, isNotNull);
        expect(host.paths.pathKey(found!), host.paths.pathKey('tool'));
      }
    },
    skip: Platform.isWindows ? 'POSIX shell lookup semantics' : false,
  );
  test(
    'filesystem and explicit cwd preserve symlink parent traversal',
    () async {
      final temp = Directory.systemTemp.createTempSync('host-symlink-parent-');
      addTearDown(() => temp.deleteSync(recursive: true));
      for (var index = 0; index < constructors.length; index++) {
        final root = Directory(p.join(temp.path, '$index-root'))..createSync();
        final host = constructors[index](root.path);
        host.fileSystem.directory('other/inner').createSync(recursive: true);
        host.fileSystem.file('marker').writeAsStringSync('root-marker');
        host.fileSystem.file('other/marker').writeAsStringSync('other-marker');
        await host.fileSystem.createArchiveLink('link', 'other/inner');
        expect(host.fileSystem.link('link').targetSync(), 'other/inner');
        expect(
          host.fileSystem.file('link/../marker').readAsStringSync(),
          'other-marker',
        );
        final absolute = '${root.path}/link/../marker';
        expect(host.paths.ioPath(absolute), absolute);
        expect(
          host.fileSystem.file(absolute).readAsStringSync(),
          'other-marker',
        );
        final runner = ProcessRunner(
          host,
          log: log,
          stdinStream: io.input,
          stdoutSink: io.output,
          stderrSink: io.error,
        );
        final other = host.fileSystem
            .directory('other')
            .resolveSymbolicLinksSync();
        expect(
          (await runner.run(
            '/bin/pwd',
            [],
            workingDirectory: 'link/..',
          )).stdout.trim(),
          other,
        );
        expect(
          (await runner.run(
            '/bin/pwd',
            [],
            workingDirectory: '${root.path}/link/..',
          )).stdout.trim(),
          other,
        );
        final child = await host.processes.start(
          '/bin/pwd',
          [],
          workingDirectory: 'link/..',
          includeParentEnvironment: false,
        );
        final output = child.stdout.transform(utf8.decoder).join();
        await child.stderr.drain<void>();
        expect((await output).trim(), other);
        expect(await child.exitCode, 0);
      }
    },
    skip: Platform.isWindows ? 'POSIX symlink traversal semantics' : false,
  );
}
