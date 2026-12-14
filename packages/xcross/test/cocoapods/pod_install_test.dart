// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/cocoapods/pod_install.dart';

import '../log_fixture.dart';

void main() {
  late Directory root;
  late Directory ios;
  late ProcessRunner<PlatformHostInterface> runner;
  setUp(() {
    root = Directory.systemTemp.createTempSync('pod install ');
    ios = Directory('${root.path}/ios')..createSync();
    final env = {...Platform.environment, 'PATH': root.path}
      ..remove('BUNDLE_GEMFILE');
    runner = ProcessRunner<PlatformHostInterface>(
      Platform.isWindows
          ? WindowsHost(environment: env)
          : MacOSHost(environment: env),
      log: testLog(),
      stdinStream: const Stream.empty(),
      stdoutSink: testByteSink(),
      stderrSink: testByteSink(),
    );
    addTearDown(() => root.deleteSync(recursive: true));
  });
  Future<bool> install() => installPods(
    runner: runner,
    directory: ios.path,
    environment: const {'RUBYOPT': '-rcompat'},
  );
  void tool(String name, {int exitCode = 0}) {
    if (Platform.isWindows) {
      File('${root.path}/$name').writeAsStringSync('#!ruby');
    }
    final extension = name == 'pod' ? '.bat' : '.cmd';
    final file = File(
      '${root.path}/$name${Platform.isWindows ? extension : ''}',
    );
    file.writeAsStringSync(
      Platform.isWindows
          ? '@echo off\r\nif not "%COCOAPODS_SKIP_CACHE%"=="1" exit /b 9\r\n>args echo %* %RUBYOPT%\r\nexit /b $exitCode\r\n'
          : '#!/bin/sh\necho "\$* \$RUBYOPT" >args\nexit $exitCode\n',
    );
    if (!Platform.isWindows) runner.makeExecutable(file.path);
  }

  Matcher failure(String text) => throwsA(
    isA<CliError>().having((e) => e.message, 'message', contains(text)),
  );
  test('skips only absent Podfile', () async {
    expect(await install(), isFalse);
    File('${ios.path}/Podfile').createSync();
    await expectLater(install(), failure('gem install cocoapods'));
    File('${ios.path}/Gemfile').createSync();
    await expectLater(install(), failure('bundle install'));
  });
  for (final bundled in [false, true]) {
    test(
      'runs in project with existing lockfile and RUBYOPT, bundled=$bundled',
      () async {
        File('${ios.path}/Podfile').createSync();
        File('${ios.path}/Podfile.lock').writeAsStringSync('locked');
        if (bundled) File('${root.path}/Gemfile').createSync();
        tool(bundled ? 'bundle' : 'pod');
        await expectLater(install(), failure('project.pbxproj'));
        expect(
          File('${ios.path}/args').readAsStringSync().trim(),
          '${bundled ? "exec pod " : ""}install -rcompat',
        );
        File(
          '${ios.path}/Pods/Pods.xcodeproj/project.pbxproj',
        ).createSync(recursive: true);
        expect(await install(), isTrue);
        tool(bundled ? 'bundle' : 'pod', exitCode: 1);
        await expectLater(install(), throwsA(isA<CliError>()));
      },
    );
  }
}
