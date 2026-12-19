// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:ffi';
import 'dart:io';

import 'package:cli_kit/host/windows/windows_paths.dart';
import 'package:ffi/ffi.dart';
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/swiftpm/bundle_touch.dart';

List<String> _command(String path) => ['/c', 'copy', '/b', path, '+,,'];

void main() {
  test('only handles the exact Swift Build bundle touch command', () {
    const path = r'C:\Products\Example.bundle';
    for (final args in <List<String>>[
      [],
      _command('Example.bundle'),
      _command(r'C:Example.bundle'),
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
        final path = '${root.path}\\${'Products\\' * 30}Example.bundle';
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
        expect(bundle.statSync().modified, greaterThan(before));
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
