// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:apple_developer_kit/shared/http/apple_http_client.dart';
import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/host/shared/io_tui_terminal.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/host/shared/console/native_device_console.dart';
import 'package:dart_mobile_device/host/shared/network/native_device_sockets.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/composition/xcross_host_context.dart';
import 'package:xcross/src/composition/xcross_runtime.dart';
import 'package:xcross/src/host/shared/cli/native_command_prompt.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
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
    deviceConsole: NativeDeviceConsole(input: stdin, output: stdout),
    deviceSockets: const NativeDeviceSockets(),
    downloader: Downloader(createClient: HttpClient.new, log: log),
    signingHttpClients: const HttpSigningClientFactory(),
    createAppleHttpClient: AppleHttpClientFactory(
      createSecurityContext: () => SecurityContext(withTrustedRoots: true),
      createHttpClient: (context) => HttpClient(context: context),
    ).createClient,
    createLocalHttpClient: HttpClient.new,
    vmOutput: VmServiceOutput(output: stdout, errors: stderr),
    executable: resolved.resolvedExecutable,
    hostname: resolved.localHostname,
    localeName: resolved.localeName,
  );
}

/// Composition root entrypoint used by `bin/xcross.dart`.
///
/// Tool aliases (`ld`, `clang`, `plutil`, `xcross-swiftpm-manifest`) run with a
/// plain [Log] so inherited `XCROSS_EVENTS=ndjson` never leaks JSON to tool
/// stdout. Commands that own machine stdout (`completion`, `flutter dap`) also
/// stay in plain mode.
@internal
Future<int> runNativeXcrossCli(List<String> args) async {
  NdjsonEvents? events;
  var applicationFinished = false;
  try {
    final snapshot = detectPlatformHostSnapshot();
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

/// Adapts [Log.output] as a [StringSink] so prompt output stays framed in event
/// mode instead of writing raw text to `stdout`.
@internal
final class EventLogOutputSink implements StringSink {
  const EventLogOutputSink(this._log);

  final Log _log;

  @override
  void write(Object? object) {
    _log.output.write('$object');
    _log.events?.flush();
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));

  @override
  void writeln([Object? object = '']) => _log.output.stdout('$object');
}
