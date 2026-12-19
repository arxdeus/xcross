// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

/// Run the original shell from the single-use Swift Build alias process.
@internal
int forwardSwiftBuildShell(String originalShell) => using((arena) {
  // Only argv[0] follows executable-name quoting rules. The rest belongs
  // to cmd.exe, including whitespace, nested quotes and redirections.
  final raw = _getCommandLine().toDartString();
  var quoted = false;
  var end = 0;
  for (; end < raw.length; end++) {
    final char = raw[end];
    if (char == '"') quoted = !quoted;
    if (!quoted && (char == ' ' || char == '\t')) break;
  }
  final command = '"$originalShell"${raw.substring(end)}';
  final shell = originalShell.toNativeUtf16(allocator: arena);
  final lastError = _getLastError;
  final close = _closeHandle;
  // SetEnvironmentVariableW affects only this alias and its descendants.
  if (_setEnvironmentVariable(
        'ComSpec'.toNativeUtf16(allocator: arena),
        shell,
      ) ==
      0) {
    throw OSError('SetEnvironmentVariableW failed', lastError());
  }

  const startfUseStdHandles = 0x100;
  final startup = arena<WindowsStartupInfo>();
  startup.ref
    ..cb = sizeOf<WindowsStartupInfo>()
    ..flags = startfUseStdHandles
    ..input = _getStdHandle(-10)
    ..output = _getStdHandle(-11)
    ..error = _getStdHandle(-12);
  final info = arena<WindowsProcessInformation>();
  final code = arena<Uint32>();
  if (_createProcess(
        shell,
        command.toNativeUtf16(allocator: arena),
        nullptr,
        nullptr,
        1, // Inherit handles.
        0,
        nullptr, // Inherit the alias environment.
        nullptr, // Keep the working directory.
        startup,
        info,
      ) ==
      0) {
    throw OSError('CreateProcessW failed', lastError());
  }
  final process = info.ref.process;
  close(info.ref.thread);
  try {
    const infinite = 0xffffffff;
    if (_waitForSingleObject(process, infinite) != 0) {
      throw OSError('WaitForSingleObject failed', lastError());
    }
    if (_getExitCodeProcess(process, code) == 0) {
      throw OSError('GetExitCodeProcess failed', lastError());
    }
    return code.value;
  } finally {
    close(process);
  }
});

@internal
final class WindowsStartupInfo extends Struct {
  @Uint32()
  external int cb;
  external Pointer<Utf16> reserved;
  external Pointer<Utf16> desktop;
  external Pointer<Utf16> title;
  @Array(7) // dwX through dwFillAttribute
  external Array<Uint32> window;
  @Uint32()
  external int flags;
  @Uint16()
  external int showWindow;
  @Uint16()
  external int reservedSize;
  external Pointer<Uint8> reservedData;
  external Pointer<Void> input;
  external Pointer<Void> output;
  external Pointer<Void> error;
}

@internal
final class WindowsProcessInformation extends Struct {
  external Pointer<Void> process;
  external Pointer<Void> thread;
  @Uint32()
  external int processId;
  @Uint32()
  external int threadId;
}

final _kernel = DynamicLibrary.open('kernel32.dll');
final _getCommandLine = _kernel
    .lookupFunction<Pointer<Utf16> Function(), Pointer<Utf16> Function()>(
      'GetCommandLineW',
    );
final _getLastError = _kernel.lookupFunction<Uint32 Function(), int Function()>(
  'GetLastError',
);
final _setEnvironmentVariable = _kernel
    .lookupFunction<
      Int32 Function(Pointer<Utf16>, Pointer<Utf16>),
      int Function(Pointer<Utf16>, Pointer<Utf16>)
    >('SetEnvironmentVariableW');
final _getStdHandle = _kernel
    .lookupFunction<Pointer<Void> Function(Int32), Pointer<Void> Function(int)>(
      'GetStdHandle',
    );
final _createProcess = _kernel
    .lookupFunction<
      Int32 Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Void>,
        Int32,
        Uint32,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<WindowsStartupInfo>,
        Pointer<WindowsProcessInformation>,
      ),
      int Function(
        Pointer<Utf16>,
        Pointer<Utf16>,
        Pointer<Void>,
        Pointer<Void>,
        int,
        int,
        Pointer<Void>,
        Pointer<Utf16>,
        Pointer<WindowsStartupInfo>,
        Pointer<WindowsProcessInformation>,
      )
    >('CreateProcessW');
final _waitForSingleObject = _kernel
    .lookupFunction<
      Uint32 Function(Pointer<Void>, Uint32),
      int Function(Pointer<Void>, int)
    >('WaitForSingleObject');
final _getExitCodeProcess = _kernel
    .lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Uint32>),
      int Function(Pointer<Void>, Pointer<Uint32>)
    >('GetExitCodeProcess');
final _closeHandle = _kernel
    .lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
      'CloseHandle',
    );
