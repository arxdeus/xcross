@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/flutter/windows_flutter_sdk_policy.dart';

import '../flutter_test_log.dart';

void main() {
  test(
    'Windows shim SDK strategy reads flutterRoot from the shimmed executable',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross_windows_shim_');
      addTearDown(() => root.deleteSync(recursive: true));
      final sdk = Directory(p.join(root.path, 'selected-sdk'))..createSync();
      Directory(
        p.join(sdk.path, 'bin', 'internal'),
      ).createSync(recursive: true);
      Directory(p.join(root.path, 'shims')).createSync();
      final shim = File(p.join(root.path, 'shims', 'flutter.bat'))
        ..writeAsStringSync(
          "#!/bin/sh\nprintf '%s\\n' '{\"flutterRoot\": \"${sdk.path}\"}'\n",
        );
      final native = LinuxHost(
        currentDirectory: root.path,
        temporaryDirectory: root.path,
      );
      native.fileSystem.makeExecutable(shim.path);
      final host = WindowsHost(
        paths: native.paths,
        fileSystem: native.fileSystem,
        processes: native.processes,
      );
      final runner = ProcessRunner(
        host,
        log: testFlutterLog(),
        stdinStream: const Stream<List<int>>.empty(),
        stdoutSink: stdout,
        stderrSink: stderr,
        configuration: ProcessConfiguration(
          normalizedTools: const {},
          effectiveChildEnvironment: const {},
        ),
      );
      final policy = WindowsFlutterSdkPolicy<WindowsHost>();
      expect(await policy.rootFromExecutable(shim.path, runner), sdk.path);
      expect(
        await policy.rootFromExecutable(
          p.join(sdk.path, 'bin', 'flutter.bat'),
          runner,
        ),
        sdk.path,
      );
    },
  );
}
