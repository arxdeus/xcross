// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:cli_kit/host/windows/windows_paths.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/swiftpm/bundle_touch.dart';
import 'package:xcross/src/host/windows/swiftpm/swift_build_shell.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/command_policy.dart';

import 'swiftpm_test_context.dart';

List<String> _command(String path) => ['/c', 'copy', '/b', path, '+,,'];

void main() {
  test(
    'scopes the shell to Swift Build and retains the original for nested builds',
    () async {
      final root = Directory.systemTemp.createTempSync('build shell ');
      addTearDown(() => root.deleteSync(recursive: true));
      final original = p.join(root.path, 'original shell.exe');
      final runner = testWindowsSwiftPmRuntime(
        environment: {'COMSPEC': original},
      ).runner;
      final adapter = File(p.join(root.path, 'link.exe'))
        ..writeAsStringSync('xcross');
      SwiftPmBuildCommand build(
        String target, {
        String? linkAdapter,
        Map<String, String> environment = const {},
      }) => SwiftPmBuildCommand(
        executable: 'swift-build.exe',
        arguments: const [],
        linkAdapter: linkAdapter,
        policy: linkAdapter == null
            ? const NativeCommandPolicy()
            : const SwiftBuildCommandPolicy(),
        scratchPath: root.path,
        targetBuildDir: p.join(root.path, target),
        environment: environment,
        consumerProducts: const {},
      );
      final native = build('native');
      expect(
        await swiftBuildShellEnvironment(runner, native),
        same(native.environment),
      );
      final first = build(
        'Debug',
        linkAdapter: adapter.path,
      ).withArguments(['--target', 'A']);
      final environment = await swiftBuildShellEnvironment(runner, first);
      final lookup = runner.host.environment.lookup;
      final alias = lookup(environment, 'ComSpec')!;
      expect(File(alias).readAsStringSync(), 'xcross');
      expect(lookup(runner.effectiveEnvironment, 'ComSpec'), original);
      final second = build(
        'Release',
        linkAdapter: adapter.path,
        environment: environment,
      );
      final nested = lookup(
        await swiftBuildShellEnvironment(runner, second),
        'ComSpec',
      )!;
      expect(nested, isNot(alias));
      expect(jsonDecode(File('$nested.policy.json').readAsStringSync()), {
        'shell': original,
        'products': second.targetBuildDir,
      });
    },
  );

  test('only handles the exact Swift Build bundle touch command', () {
    const path = r'C:\Products\Example.bundle';
    for (final args in <List<String>>[
      [],
      _command('Example.bundle'),
      _command('C:Example.bundle'),
      _command('$path.zip'),
      ['/k', 'copy', '/b', path, '+,,'],
      ['/c', 'move', '/b', path, '+,,'],
      ['/c', 'copy', '/a', path, '+,,'],
      ['/c', 'copy', '/b', path, '+,'],
      [..._command(path), 'extra'],
    ]) {
      expect(touchSwiftBuildBundle(args), isFalse, reason: args.toString());
    }
  });

  group('Windows bundle touch', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('bundle touch ');
      addTearDown(() => root.deleteSync(recursive: true));
    });
    test('rejects missing directories and ordinary files', () {
      final path = '${root.path}\\Example.bundle';
      void touch() => touchSwiftBuildBundle(_command(path));
      expect(touch, throwsA(isA<FileSystemException>()));
      File(path).createSync();
      expect(touch, throwsA(isA<FileSystemException>()));
    });
    test(
      'updates a long directory path while Info.plist denies sharing',
      () async {
        final path = '${root.path}\\${r'Products\' * 30}Example.bundle';
        final bundle = Directory(WindowsPaths().ioPath(path))
          ..createSync(recursive: true);
        final plist = File('${bundle.path}\\Info.plist')
          ..writeAsStringSync('unchanged');
        final childTime = plist.lastModifiedSync();
        final before = bundle.statSync().modified;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        _withExclusiveRead(plist, () {
          expect(touchSwiftBuildBundle(_command(path)), isTrue);
        });
        expect(bundle.statSync().modified.isAfter(before), isTrue);
        expect(plist.lastModifiedSync(), childTime);
        expect(plist.readAsStringSync(), 'unchanged');
      },
    );
  }, testOn: 'windows');
}

void _withExclusiveRead(File file, void Function() body) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final open = kernel
      .lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Uint32,
          Uint32,
          IntPtr,
        ),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW');
  final close = kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  using((arena) {
    const genericRead = 0x80000000;
    const openExisting = 3;
    final handle = open(
      file.path.toNativeUtf16(allocator: arena),
      genericRead,
      0,
      nullptr,
      openExisting,
      0,
      0,
    );
    expect(handle, isNot(-1));
    try {
      body();
    } finally {
      close(handle);
    }
  });
}
