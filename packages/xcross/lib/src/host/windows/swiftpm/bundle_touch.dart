// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:ffi';
import 'dart:io';

import 'package:cli_kit/host/windows/windows_paths.dart';
import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

/// Swift Build's binary copy trick opens children when given a directory.
/// Update only the bundle's last-write time, even if its plist is locked.
@internal
bool touchSwiftBuildBundle(List<String> arguments) {
  if (arguments case ['/c', 'copy', '/b', final path, '+,,']) {
    final paths = WindowsPaths();
    final isBundlePath =
        paths.context.isAbsolute(path) &&
        path.endsWith('.bundle') &&
        !path.contains('\x00');
    if (!isBundlePath) return false;

    final native = paths.ioPath(path);
    if (!Directory(native).existsSync()) {
      throw FileSystemException('Expected an existing bundle directory', path);
    }
    _updateBundleLastWriteTime(native, path);
    return true;
  }
  return false;
}

void _updateBundleLastWriteTime(String native, String path) {
  using((arena) {
    const fileWriteAttributes = 0x100;
    const shareReadWriteDelete = 0x1 | 0x2 | 0x4;
    const openExisting = 3;
    const backupSemantics = 0x02000000;
    final lastError = _getLastError;
    final close = _closeHandle;
    final handle = _createFile(
      native.toNativeUtf16(allocator: arena),
      fileWriteAttributes,
      shareReadWriteDelete,
      nullptr,
      openExisting,
      backupSemantics,
      0,
    );
    if (handle == -1) {
      throw FileSystemException(
        'Cannot open bundle',
        path,
        OSError('CreateFileW failed', lastError()),
      );
    }
    try {
      final now = arena<Uint64>();
      _getSystemTimeAsFileTime(now);
      if (_setFileTime(handle, nullptr, nullptr, now) == 0) {
        throw FileSystemException(
          'Cannot touch bundle',
          path,
          OSError('SetFileTime failed', lastError()),
        );
      }
    } finally {
      close(handle);
    }
  });
}

final _kernel = DynamicLibrary.open('kernel32.dll');
final _createFile = _kernel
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
final _getLastError = _kernel.lookupFunction<Uint32 Function(), int Function()>(
  'GetLastError',
);
final _closeHandle = _kernel
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _getSystemTimeAsFileTime = _kernel
    .lookupFunction<
      Void Function(Pointer<Uint64>),
      void Function(Pointer<Uint64>)
    >('GetSystemTimeAsFileTime');
final _setFileTime = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
      int Function(int, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)
    >('SetFileTime');
