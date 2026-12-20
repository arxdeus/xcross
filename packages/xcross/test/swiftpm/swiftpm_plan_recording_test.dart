// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/swiftpm/build_execution.dart';
import 'package:xcross/src/host/windows/swiftpm/windows_swift_plan_repair.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/build_plan.dart';
import 'package:xcross/src/shared/swiftpm/command_policy.dart';

import 'swiftpm_test_context.dart';

final _runtime = testWindowsSwiftPmRuntime();

String _tool(Directory root, String body) {
  final file = File(p.join(root.path, 'tool'))
    ..writeAsStringSync('#!/bin/sh\necho "\$@" >> "${root.path}/calls"\n$body');
  Process.runSync('chmod', ['+x', file.path]);
  return file.path;
}

List<String> _calls(Directory root) {
  final file = File(p.join(root.path, 'calls'));
  return file.existsSync() ? file.readAsLinesSync() : const [];
}

void main() {
  test(
    'records a plan through an absent target so the next build reuses it',
    () async {
      final root = await Directory.systemTemp.createTemp('xcross-plan-');
      addTearDown(() => root.delete(recursive: true));
      final tool = _tool(
        root,
        'echo "error: no target named \'${SwiftPmBuildPlan.planOnlyTarget}\'" >&2\n'
        'exit 1\n',
      );
      await _runtime.buildPlan.recordPlan(
        tool,
        const ['--scratch-path', 'scratch'],
        environment: const {},
        label: 'plan',
      );
      expect(_calls(root), [
        '--scratch-path scratch --target ${SwiftPmBuildPlan.planOnlyTarget}',
      ]);
    },
    skip: Platform.isWindows,
  );

  test('surfaces planning failures other than the absent target', () async {
    final root = await Directory.systemTemp.createTemp('xcross-plan-');
    addTearDown(() => root.delete(recursive: true));
    final tool = _tool(root, 'echo "error: manifest parse" >&2\nexit 1\n');
    await expectLater(
      _runtime.buildPlan.recordPlan(
        tool,
        const [],
        environment: const {},
        label: 'plan',
      ),
      throwsA(
        isA<XcrossBuildError>().having(
          (error) => error.message,
          'message',
          contains('manifest parse'),
        ),
      ),
    );
  }, skip: Platform.isWindows);

  test('a succeeding first build runs once without the repair retry', () async {
    final root = await Directory.systemTemp.createTemp('xcross-build-');
    addTearDown(() => root.delete(recursive: true));
    final scratch = Directory(p.join(root.path, 'scratch'))..createSync();
    final targetBuildDir = Directory(
      p.join(scratch.path, 'arm64-apple-ios', 'debug'),
    )..createSync(recursive: true);
    final tool = _tool(root, 'exit 0\n');
    final execution = WindowsSwiftPmBuildExecution(
      runner: _runtime.runner,
      repair: WindowsSwiftPlanRepair(_runtime.runner),
      consumerRepair: _runtime.consumerRepair,
    );
    await execution.executeCommand(
      SwiftPmBuildCommand(
        policy: const NativeCommandPolicy(),
        executable: tool,
        arguments: const ['--target', 'Layer'],
        environment: const {},
        scratchPath: scratch.path,
        targetBuildDir: targetBuildDir.path,
        consumerProducts: const {},
      ),
    );
    expect(_calls(root), ['--target Layer']);
  }, skip: Platform.isWindows);

  test(
    'native retries after a repair and repairs again after success',
    () async {
      final calls = <String>[];
      await const NativeCommandPolicy().run(
        build: () async {
          calls.add('build');
          if (calls.length == 1) throw StateError('missing files');
        },
        repair: () async {
          calls.add('repair');
          return true;
        },
      );
      expect(calls, ['build', 'repair', 'build', 'repair']);
    },
  );

  test('Swift Build skips repair on success and failure', () async {
    const policy = SwiftBuildCommandPolicy();
    Future<bool> repair() async => fail('unexpected native repair');
    await policy.run(build: () async {}, repair: repair);
    final error = StateError('failed build');
    await expectLater(
      policy.run(build: () async => throw error, repair: repair),
      throwsA(same(error)),
    );
  });

  group('Clang module cache race', _moduleCacheRaceTests);
}

/// Windows builds run without implicit module locks, so parallel frontends
/// occasionally collide on one SDK `.pcm` and fail a build that passes when
/// re-run.
void _moduleCacheRaceTests() {
  const lostOutput =
      '<unknown>:0: error: unable to open output file '
      r"'C:\scratch\debug\ModuleCache\34YQOH10T1LVD\ImageIO-Z37NX9KCVC6W.pcm': "
      "'operation not permitted'";
  const duplicated =
      "<unknown>:0: error: module 'UIKit' is defined in both "
      r"'C:\scratch\ModuleCache\34YQOH10T1LVD\UIKit-1D0IXTMURHS36.pcm' and "
      r"'C:\scratch\ModuleCache\34YQOH10T1LVD\UIKit-1D0IXTMURHS36.pcm'";

  test('recognizes the Clang module cache races seen on Windows', () {
    for (final error in [lostOutput, duplicated]) {
      expect(
        WindowsSwiftPmBuildExecution.isModuleCacheRace(error),
        isTrue,
        reason: error,
      );
    }
  });

  test('leaves genuine compile errors and timeouts alone', () {
    const observed = [
      "error: could not build Objective-C module 'UIKit'",
      "error: no such module '_SentryPrivate'",
      r"error: unable to open output file 'C:\out\Foo.o': 'operation not permitted'",
      'command timed out after 3600s and was killed\n$lostOutput',
    ];
    for (final error in observed) {
      expect(
        WindowsSwiftPmBuildExecution.isModuleCacheRace(error),
        isFalse,
        reason: error,
      );
    }
  });

  Future<
    ({Directory root, Directory targetBuildDir, SwiftPmBuildCommand command})
  >
  fixtureFor(
    String body, {
    SwiftPmCommandPolicy policy = const NativeCommandPolicy(),
  }) async {
    final root = await Directory.systemTemp.createTemp('xcross-race-');
    addTearDown(() => root.delete(recursive: true));
    final scratch = Directory(p.join(root.path, 'scratch'))..createSync();
    final targetBuildDir = Directory(
      p.join(scratch.path, 'arm64-apple-ios', 'debug'),
    )..createSync(recursive: true);
    return (
      root: root,
      targetBuildDir: targetBuildDir,
      command: SwiftPmBuildCommand(
        policy: policy,
        executable: body.isEmpty ? 'swift-build.exe' : _tool(root, body),
        arguments: const ['--target', 'Layer'],
        environment: const {},
        scratchPath: scratch.path,
        targetBuildDir: targetBuildDir.path,
        consumerProducts: const {},
      ),
    );
  }

  WindowsSwiftPmBuildExecution execution() => WindowsSwiftPmBuildExecution(
    runner: _runtime.runner,
    repair: WindowsSwiftPlanRepair(_runtime.runner),
    consumerRepair: _runtime.consumerRepair,
  );

  const crash =
      'command failed (-1073741795: 0xC000001D STATUS_ILLEGAL_INSTRUCTION): '
      'C:\\Swift\\swift-build.EXE --build-system swiftbuild\r\n'
      'warning: deprecated option\r\n'
      'Assertion failed: idx < size(), file C:\\llvm\\include\\llvm/ADT/SmallVector.h, line 292\r\n';

  const accessor =
      'command failed (1): swift-build.EXE --build-system swiftbuild\r\n'
      '11 | extension FlutterError: Error { }\r\n'
      r'C:\scratch\out\Intermediates.noindex\Layer.build\DerivedSources\resource_bundle_accessor.h:1:9: '
      "fatal error: could not build module 'Foundation'\r\n"
      'error: CompileC Layer.o Layer.m\r\n'
      'error: Build failed\r\n';
  const sdkImport =
      r'C:/Developer/SDKs/iPhoneOS26.5.sdk\System\Library\Frameworks/Foundation.framework/Headers/NSURLCredential.h:9:9: '
      "fatal error: could not build module 'Security'\r\n";
  final nestedImport = accessor.replaceFirst(
    '11 | extension FlutterError: Error { }\r\n',
    "warning: next compile won't be incremental; could not write dependency "
        'graph: Could not write to Layer.priors, error: Permission denied.\r\n'
        '$sdkImport',
  );
  const headers = r'C:/Developer/iPhoneOS26.5.sdk\System\Library\Frameworks';
  const pluginHeader = r'C:\Plugin\Sources\include\App.h:8:';
  const pluginImport =
      'command failed (1): swift-build.EXE --build-system swiftbuild\r\n'
      "While building module 'UIKit' imported from $pluginHeader\r\n"
      '$headers/CoreVideo.framework/Headers/CVMetalTextureCache.h:41:9: '
      "fatal error: could not build module 'Metal'\r\n"
      '$headers/CoreImage.framework/Headers/CIImage.h:15:9: '
      "fatal error: could not build module 'CoreVideo'\r\n"
      '$headers/UIKit.framework/Headers/UIColor.h:13:9: '
      "fatal error: could not build module 'CoreImage'\r\n"
      "${pluginHeader}9: fatal error: could not build module 'UIKit'\r\n"
      'error: CompileC App.o App.m\r\n'
      'error: Build failed\r\n';

  const sentry = r'C:\scratch\checkouts\sentry-cocoa\Sources\Sentry';
  const outerHeader = '$sentry\\include\\UIViewController+Sentry.h:1:';
  const innerHeader = '$sentry\\Public\\SentryDefines.h:1:';
  const outerImport =
      "While building module 'SentryHeaders' imported from $outerHeader\r\n";
  const dependencyImport =
      'command failed (1): swift-build.EXE --build-system swiftbuild\r\n'
      '$headers/CoreFoundation.framework/Headers/CoreFoundation.h:31:10: '
      "fatal error: could not build module '_DarwinFoundation3'\r\n"
      '$outerImport'
      "While building module 'Foundation' imported from $innerHeader\r\n"
      '$headers/Foundation.framework/Headers/Foundation.h:6:10: '
      "fatal error: could not build module 'CoreFoundation'\r\n"
      '$outerImport'
      "${innerHeader}9: fatal error: could not build module 'Foundation'\r\n"
      "${outerHeader}9: fatal error: could not build module 'SentryHeaders'\r\n"
      'error: CompileC UIViewController+Sentry.o UIViewController+Sentry.m\r\n'
      'error: Build failed\r\n';

  const lockedTouch =
      'The process cannot access the file because it is being used by another process.\r\n'
      r'error: Touch C:\scratch\out\Products\Debug-iphoneos\AppAuth_AppAuth.bundle '
      'failed with a nonzero exit code. Command line: cd C:\\scratch\r\n';
  const lockedBundle =
      'command failed (1): swift-build.EXE --build-system swiftbuild\r\n'
      '${lockedTouch}error: Build failed\r\n';
  final lockedBundles = lockedBundle.replaceFirst(
    lockedTouch,
    lockedTouch + lockedTouch.replaceFirst('AppAuth_AppAuth', 'Other_Resource'),
  );

  for (final (label, message) in [
    ('SmallVector assertion', crash),
    ('Foundation accessor', accessor),
    ('nested SDK import in a Foundation accessor', nestedImport),
    ('nested SDK import in a plugin header', pluginImport),
    ('SDK failure through a dependency module', dependencyImport),
  ]) {
    for (final persistent in [false, true]) {
      test(
        '$label retries once without clearing cache (persistent: $persistent)',
        () async {
          final fixture = await fixtureFor(
            '',
            policy: const SwiftBuildCommandPolicy(),
          );
          final marker = File(
            p.join(
              fixture.command.scratchPath,
              'out',
              'ModuleCache.noindex',
              'SDK.pcm',
            ),
          )..createSync(recursive: true);
          var calls = 0;
          final secondFailure = CliError(message);
          final result = execution().runWithRetries(fixture.command, () async {
            calls++;
            if (calls == 1) throw CliError(message);
            if (persistent) throw secondFailure;
          });
          if (persistent) {
            await expectLater(result, throwsA(same(secondFailure)));
          } else {
            await result;
          }
          expect(calls, 2);
          expect(marker.existsSync(), isTrue);
        },
      );
    }
  }

  test('retries distinct SDK modules and the assertion once each', () async {
    final fixture = await fixtureFor(
      '',
      policy: const SwiftBuildCommandPolicy(),
    );
    final repeated = CliError(dependencyImport);
    final failures = [
      CliError(accessor),
      CliError(pluginImport),
      CliError(crash),
      repeated,
    ];
    var calls = 0;
    await expectLater(
      execution().runWithRetries(
        fixture.command,
        () => throw failures[calls++],
      ),
      throwsA(same(repeated)),
    );
    expect(calls, failures.length);
  });

  test('bounds retries even if every SDK module is new', () async {
    final fixture = await fixtureFor(
      '',
      policy: const SwiftBuildCommandPolicy(),
    );
    var calls = 0;
    await expectLater(
      execution().runWithRetries(fixture.command, () {
        calls++;
        if (calls > 6) fail('unbounded retry');
        throw CliError(pluginImport.replaceAll('UIKit', 'Product$calls'));
      }),
      throwsA(isA<CliError>()),
    );
    expect(calls, 5);
  });

  test(
    'one-shot recovery excludes native builds and unrelated failures',
    () async {
      const swb = SwiftBuildCommandPolicy();
      for (final (policy, message) in [
        (const NativeCommandPolicy(), crash),
        (const NativeCommandPolicy(), accessor),
        (const NativeCommandPolicy(), pluginImport),
        (const NativeCommandPolicy(), dependencyImport),
        (swb, dependencyImport.replaceFirst(innerHeader, 'Wrong.h:1:')),
        (swb, dependencyImport.replaceFirst(outerImport, '')),
        (
          swb,
          dependencyImport.replaceFirst(
            'CoreFoundation.framework',
            'Other.framework',
          ),
        ),
        (
          swb,
          dependencyImport.replaceFirst(
            "build module 'SentryHeaders'",
            "build module 'Other'",
          ),
        ),
        (swb, pluginImport.replaceFirst('UIKit.framework', 'Other.framework')),
        (
          swb,
          pluginImport.replaceFirst('CoreVideo.framework', 'App.framework'),
        ),
        (swb, pluginImport.replaceFirst(pluginHeader, 'App.h:9:')),
        (swb, pluginImport.replaceFirst('.sdk', '.vendor')),
        (swb, pluginImport.replaceFirst('CompileC', 'SwiftCompile')),
        (swb, pluginImport.replaceFirst('fatal error:', 'error:')),
        (const NativeCommandPolicy(), lockedBundle),
        (swb, lockedBundle),
        (swb, lockedBundles),
        (swb, accessor.replaceFirst('DerivedSources', 'Sources')),
        (swb, nestedImport.replaceFirst('.sdk', '.vendor')),
        (
          swb,
          nestedImport.replaceFirst('could not build module', 'missing header'),
        ),
        (swb, nestedImport.replaceFirst('DerivedSources', 'Sources')),
        (swb, nestedImport.replaceFirst('warning:', 'error:')),
        (swb, accessor.replaceFirst('Foundation', 'UIKit')),
        (swb, accessor.replaceFirst('CompileC', 'SwiftCompile')),
        (swb, accessor.replaceFirst('(1)', '(2)')),
        (swb, '${accessor}Layer.m:3:4: error: undeclared identifier'),
        (swb, '${accessor}warning: SDK path does not exist'),
        (swb, '${accessor}swift build timed out and was killed'),
        (swb, crash.split('Assertion').first),
        (swb, crash.replaceFirst('-1073741795', '1')),
        (swb, crash.replaceFirst('292', '2920')),
        (swb, crash.replaceFirst('idx', 'other')),
        (swb, '${crash}Layer.swift:1:1: error: missing import'),
        (swb, '${crash}swift build timed out and was killed'),
      ]) {
        final fixture = await fixtureFor('', policy: policy);
        var calls = 0;
        final failure = CliError(message);
        await expectLater(
          execution().runWithRetries(fixture.command, () {
            calls++;
            throw failure;
          }),
          throwsA(same(failure)),
        );
        expect(calls, 1, reason: message);
      }
    },
  );

  for (final (label, policy, remaining) in const [
    ('native', NativeCommandPolicy(), ['Swift Build']),
    ('Swift Build', SwiftBuildCommandPolicy(), ['native']),
  ]) {
    test('clears only the $label cache and retries a race', () async {
      final fixture = await fixtureFor(
        'if [ ! -f "\$(dirname "\$0")/raced" ]; then\n'
        '  touch "\$(dirname "\$0")/raced"\n'
        "  cat >&2 <<'MSG'\n$lostOutput\nMSG\n"
        '  exit 1\n'
        'fi\n'
        'exit 0\n',
        policy: policy,
      );
      final native = File(
        p.join(fixture.targetBuildDir.path, 'ModuleCache', 'X', 'ImageIO.pcm'),
      )..createSync(recursive: true);
      final swb = File(
        p.join(
          fixture.command.scratchPath,
          'out',
          'ModuleCache.noindex',
          'X',
          'ImageIO.pcm',
        ),
      )..createSync(recursive: true);
      final target = fixture.command.withArguments(const ['--target', 'Other']);
      await execution().executeCommand(target);
      expect(_calls(fixture.root), ['--target Other', '--target Other']);
      expect([
        if (native.existsSync()) 'native',
        if (swb.existsSync()) 'Swift Build',
      ], remaining);
    }, skip: Platform.isWindows);
  }

  test('gives up after the configured number of races', () async {
    final fixture = await fixtureFor(
      "cat >&2 <<'MSG'\n$duplicated\nMSG\nexit 1\n",
    );
    await expectLater(
      execution().executeCommand(fixture.command),
      throwsA(anything),
    );
    expect(_calls(fixture.root), List.filled(3, '--target Layer'));
  }, skip: Platform.isWindows);

  test('does not retry a genuine compile error', () async {
    final fixture = await fixtureFor(
      "echo \"error: no such module '_SentryPrivate'\" >&2\nexit 1\n",
    );
    await expectLater(
      execution().executeCommand(fixture.command),
      throwsA(anything),
    );
    expect(_calls(fixture.root), ['--target Layer']);
  }, skip: Platform.isWindows);
}
