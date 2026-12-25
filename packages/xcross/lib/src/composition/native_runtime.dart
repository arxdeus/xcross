// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:apple_developer_kit/shared/http/apple_http_client.dart';
import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/host/shared/io_tui_terminal.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/host/shared/console/native_device_console.dart';
import 'package:dart_mobile_device/host/shared/network/native_device_sockets.dart';
import 'package:dart_mobile_device/shared/console/device_console.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/composition/xcross_host_context.dart';
import 'package:xcross/src/composition/xcross_runtime.dart';
import 'package:xcross/src/host/shared/cli/native_command_prompt.dart';
import 'package:xcross/src/host/windows/swiftpm/swift_build_shell.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_destination.dart';
import 'package:xcross/src/shared/tool/tool_alias_operation.dart';
import 'package:xcross/src/shared/update/release_lookup.dart';
import 'package:xcross/src/target/iphone/device/signing_http_client_factory.dart';

@internal
XcrossHostContext<PlatformHostInterface> createNativeXcrossContext({
  NativeHostSnapshot? snapshot,
  NdjsonEvents? events,
}) {
  final resolved = snapshot ?? detectPlatformHostSnapshot();
  final log = Log(
    output:
        events?.logOutput ??
        StreamLogOutput(
          stdout: stdout,
          stderr: stderr,
          supportsAnsi: stdout.hasTerminal && stdout.supportsAnsiEscapes,
          terminalColumns: () =>
              stdout.hasTerminal ? stdout.terminalColumns : 80,
        ),
    events: events,
  );
  final commandPrompt = events == null
      ? NativeCommandPrompt(input: stdin, output: stdout)
      : NativeCommandPrompt(
          input: stdin,
          output: EventLogOutputSink(log),
          interactive: false,
        );
  final deviceConsole = events == null
      ? NativeDeviceConsole(input: stdin, output: stdout)
      : EventDeviceConsole(log);
  final vmOutput = events == null
      ? VmServiceOutput(output: stdout, errors: stderr)
      : VmServiceOutput(
          output: EventLogOutputSink(log),
          errors: EventLogOutputSink(log, isError: true),
        );
  // Trusts Apple's private roots. Signing needs them too: reprovisioning
  // anisette talks to gsa.apple.com.
  final appleHttpClients = AppleHttpClientFactory(
    createSecurityContext: () => SecurityContext(withTrustedRoots: true),
    createHttpClient: (context) => HttpClient(context: context),
  );
  return composeXcrossHost(
    resolved.host,
    commandPrompt: commandPrompt,
    releaseLookup: const ReleaseLookup(createClient: HttpClient.new),
    outputHasTerminal: events == null && stdout.hasTerminal,
    createHttpClient: http.Client.new,
    abi: resolved.abi,
    processorCount: resolved.processorCount,
    log: log,
    stdinStream: stdin,
    stdoutSink: stdout,
    stderrSink: stderr,
    deviceConsole: deviceConsole,
    deviceSockets: const NativeDeviceSockets(),
    downloader: Downloader(createClient: HttpClient.new, log: log),
    signingHttpClients: HttpSigningClientFactory(
      createClient: appleHttpClients.createClient,
    ),
    createAppleHttpClient: appleHttpClients.createClient,
    createLocalHttpClient: HttpClient.new,
    vmOutput: vmOutput,
    executable: resolved.resolvedExecutable,
    hostname: resolved.localHostname,
    localeName: resolved.localeName,
  );
}

/// Composition root entrypoint used by `bin/xcross.dart`.
///
/// Tool aliases (`ld`, `clang`, `plutil`, `xcross-swiftpm-manifest`) run with a
/// plain [Log] so inherited `XCROSS_EVENTS=ndjson` never leaks JSON to tool
/// stdout. Commands that own machine stdout (`completion`, `flutter dap`,
/// `inspect ... --json`) also stay in plain mode.
@internal
Future<int> runNativeXcrossCli(List<String> args) async {
  NdjsonEvents? events;
  var applicationFinished = false;
  try {
    final snapshot = detectPlatformHostSnapshot();
    final host = snapshot.host;
    final executable = snapshot.resolvedExecutable;
    // Swift Build can launch tools on Windows without a valid stdin handle.
    final name = host.paths.context
        .basenameWithoutExtension(executable)
        .toLowerCase();
    if (host is WindowsHostInterface && name == swiftBuildShellName) {
      return runSwiftBuildShell(host, executable, args);
    }
    if (name == swiftBuildLinkerName ||
        SwiftBuildResourceTool.values.any((tool) => tool.executable == name)) {
      final runner = ProcessRunner(
        host,
        log: Log(
          output: StreamLogOutput(
            stdout: stdout,
            stderr: stderr,
            supportsAnsi: false,
            terminalColumns: () => 80,
          ),
        ),
        stdinStream: const Stream.empty(),
        stdoutSink: stdout,
        stderrSink: stderr,
      );
      final result = await ToolAliasOperation(runner).run(
        args,
        executablePath: executable,
        run: (tool, arguments) async {
          final child = await runner.run(tool, arguments);
          stdout.write(child.stdout);
          stderr.write(child.stderr);
          return child.exitCode;
        },
      );
      return result ?? 1;
    }
    final aliasContext = createNativeXcrossContext(snapshot: snapshot);
    final aliasCode = await aliasContext.toolAliases.run(
      args,
      executablePath: aliasContext.executable,
    );
    if (aliasCode != null) return aliasCode;

    if (!XcrossCli.ownsMachineStdoutArgs(args)) {
      events = XcrossCli.eventsFromHost(snapshot.host, stdout.add);
    }
    final context = events == null
        ? aliasContext
        : createNativeXcrossContext(snapshot: snapshot, events: events);
    final code = await context.runApplication(
      args,
      configTerminal: IoTuiTerminal(
        input: stdin,
        output: stdout,
        interactive: events == null ? null : false,
      ),
    );
    applicationFinished = true;
    return code;
  } on Object catch (error, stackTrace) {
    final message = XcrossCli.formatFailure(error, stackTrace);
    if (events != null && !applicationFinished) {
      events
        ..flush()
        ..message(LogEventLevel.error, message)
        ..event('done', {'exitCode': 1});
    } else {
      stderr.writeln(message);
    }
    return 1;
  }
}

/// Adapts [Log.output] as a [StringSink] so prompt and VM Service output stays
/// framed in event mode instead of writing raw text to `stdout` or `stderr`.
@internal
final class EventLogOutputSink implements StringSink {
  const EventLogOutputSink(this._log, {this.isError = false});

  final Log _log;
  final bool isError;

  @override
  void write(Object? object) {
    if (isError) {
      final text = '$object'.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      for (final line in text.split('\n')) {
        if (line.isNotEmpty) _log.output.stderr(line);
      }
      return;
    }
    _log.output.write('$object');
    _log.events?.flush();
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));

  @override
  void writeln([Object? object = '']) {
    if (isError) {
      _log.output.stderr('$object');
    } else {
      _log.output.stdout('$object');
    }
  }
}

/// Non-interactive [DeviceConsole] for event mode that frames all writes
/// through [Log.output] so device pickers fail fast instead of prompting on a
/// TTY and app/device output never leaks raw text to `stdout`.
@internal
final class EventDeviceConsole implements DeviceConsole {
  const EventDeviceConsole(this._log, {Stream<void>? interrupts})
    : _interrupts = interrupts;

  final Log _log;
  final Stream<void>? _interrupts;

  @override
  Stream<void> get interrupts =>
      _interrupts ?? ProcessSignal.sigint.watch().map((_) {});

  @override
  bool get inputHasTerminal => false;

  @override
  bool get outputHasTerminal => false;

  @override
  bool get echoMode => false;

  @override
  set echoMode(bool value) {}

  @override
  bool get lineMode => false;

  @override
  set lineMode(bool value) {}

  @override
  String? readLine() => null;

  @override
  void write(String value) {
    _log.output.write(value);
    _log.events?.flush();
  }

  @override
  void writeln(String value) => _log.output.stdout(value);

  @override
  void add(List<int> value) =>
      _log.output.write(utf8.decode(value, allowMalformed: true));
}
