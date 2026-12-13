import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/shared/posix_privileges.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/host/macos/macos_device_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd_device_resolver.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';

import 'test_log_output.dart';

void main() {
  test('empty device search throws a typed not-found error', () async {
    final processes = FakeProcesses(body: '[]', complete: true);
    final pymd = _pymd(processes);

    await expectLater(
      PymdDeviceResolver(pymd).resolveDevice(mode: DeviceSearchMode.usb),
      throwsA(isA<DeviceNotFoundError>()),
    );
  });

  test('bounded pymobiledevice3 calls throw a typed timeout', () async {
    final processes = FakeProcesses();
    final pymd = _pymd(processes);

    await expectLater(
      pymd.run(['usbmux', 'list'], timeout: Duration.zero),
      throwsA(isA<PymdTimeoutError>()),
    );
    expect(processes.killed, 1);
  });
}

Pymd _pymd(FakeProcesses processes) {
  final host = MacOSHost(processes: processes);
  final runner = ProcessRunner(
    host,
    configuration: ProcessConfiguration(
      normalizedTools: const {'pymobiledevice3': '/fixture/pymd'},
      effectiveChildEnvironment: const {},
    ),
    log: testLog(),
    stdinStream: const Stream.empty(),
    stdoutSink: testSink(),
    stderrSink: testSink(),
  );
  return Pymd(
    runner,
    hostPolicy: MacOSDeviceHost(runner),
    privileges: PosixPrivileges(runner),
    console: TestDeviceConsole(),
    localHttp: testLocalHttp(),
  );
}

@internal
final class FakeProcesses implements HostProcessInterface {
  FakeProcesses({this.body = '', this.complete = false});

  final String body;
  final bool complete;
  int killed = 0;
  FakeChild? child;

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    expect(executable, '/fixture/pymd');
    child = FakeChild(body: body, complete: complete);
    return child!;
  }

  @override
  Future<void> killTree(
    Process process, {
    Map<String, String>? environment,
    Map<String, String> executableOverrides = const {},
  }) async {
    killed++;
    (process as FakeChild).finish(-1);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected process operation');
}

@internal
final class FakeChild implements Process {
  FakeChild({required this.body, required bool complete}) {
    _input.stream.listen((_) {});
    addTearDown(close);
    if (complete) finish(0);
  }

  final String body;
  final _exit = Completer<int>();
  final _input = StreamController<List<int>>();
  late final IOSink _stdin = IOSink(_input.sink);

  void finish(int code) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  Future<void> close() async {
    await _stdin.close();
    await _input.close();
  }

  @override
  Future<int> get exitCode => _exit.future;
  @override
  int get pid => 1;
  @override
  IOSink get stdin => _stdin;
  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode(body));
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected process member');
}
