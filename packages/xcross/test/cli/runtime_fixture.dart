// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:apple_developer_kit/shared/http/apple_http_client.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/tui/tui.dart';
import 'package:dart_mobile_device/shared/console/device_console.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/host/linux_xcross_context.dart';
import 'package:xcross/src/composition/xcross_application.dart';
import 'package:xcross/src/shared/cli/command_prompt.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/config/runtime_config.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/update/release_lookup.dart';
import 'package:xcross/src/target/iphone/device/signing_http_client_factory.dart';

import '../log_fixture.dart';

@internal
XcrossApplication<LinuxHostInterface> testApplication({
  XcrossConfig? configuration,
  CommandPrompt? commandPrompt,
  Map<String, String> environment = const {},
  int processorCount = 1,
  String architecture = 'x64',
  HostFileSystemInterface? fileSystem,
  String currentDirectory = '.',
  Log? log,
  bool outputHasTerminal = false,
}) {
  final host = LinuxHost(
    environment: environment,
    architecture: architecture,
    fileSystem: fileSystem,
    currentDirectory: currentDirectory,
  );
  final resolvedLog = log ?? testLog();
  final context = LinuxXcrossHostContext(
    host,
    abi: Abi.linuxX64,
    commandPrompt: commandPrompt ?? TestCommandPrompt(),
    releaseLookup: const ReleaseLookup(createClient: HttpClient.new),
    outputHasTerminal: outputHasTerminal,
    createHttpClient: http.Client.new,
    executable: '/test/xcross',
    log: resolvedLog,
    stdinStream: const Stream.empty(),
    stdoutSink: testByteSink(),
    stderrSink: testByteSink(),
    processorCount: processorCount,
    deviceConsole: TestDeviceConsole(),
    deviceSockets: const TestDeviceSockets(),
    downloader: Downloader(createClient: HttpClient.new, log: resolvedLog),
    createAppleHttpClient: AppleHttpClientFactory(
      createSecurityContext: () => SecurityContext(withTrustedRoots: true),
      createHttpClient: (context) => HttpClient(context: context),
    ).createClient,
    signingHttpClients: const HttpSigningClientFactory(
      createClient: http.Client.new,
    ),
    createLocalHttpClient: HttpClient.new,
    vmOutput: VmServiceOutput(output: StringBuffer(), errors: StringBuffer()),
  );
  final config = XcrossRuntimeConfig(
    config: configuration,
    configPath: null,
    processEnvironment: environment,
    childEnvironment: environment,
  );
  final runner = ProcessRunner(
    host,
    log: resolvedLog,
    stdinStream: const Stream.empty(),
    stdoutSink: testByteSink(),
    stderrSink: testByteSink(),
    configuration: config.processConfiguration,
  );
  final repository = DarwinSdkRepository(host, log: resolvedLog);
  return context.bind(
    config,
    runner,
    repository,
    DarwinToolchainResolver(runner, context.toolchainLocations),
  );
}

@internal
XcrossRuntime<LinuxHostInterface> testRuntime({
  XcrossConfig? configuration,
  CommandPrompt? commandPrompt,
  Map<String, String> environment = const {},
  int processorCount = 1,
  String architecture = 'x64',
  HostFileSystemInterface? fileSystem,
}) => testApplication(
  configuration: configuration,
  commandPrompt: commandPrompt,
  environment: environment,
  processorCount: processorCount,
  architecture: architecture,
  fileSystem: fileSystem,
).runtime;

@internal
final class TestTerminal implements TuiTerminal {
  @override
  bool get isInteractive => false;
  @override
  void enterRaw() {}
  @override
  void leaveRaw() {}
  @override
  int readByte() => -1;
  @override
  String? readLine() => null;
  @override
  void write(String value) {}
}

@internal
final class TestDeviceConsole implements DeviceConsole {
  @override
  Stream<void> get interrupts => const Stream.empty();
  @override
  bool get inputHasTerminal => false;
  @override
  bool get outputHasTerminal => false;
  @override
  bool echoMode = true;
  @override
  bool lineMode = true;
  @override
  String? readLine() => null;
  @override
  void write(String value) {}
  @override
  void writeln(String value) {}
  @override
  void add(List<int> value) {}
}

@internal
final class TestCommandPrompt implements CommandPrompt {
  @override
  bool get isInteractive => false;
  @override
  void write(String value) {}
  @override
  String? readLine(String prompt) => null;
  @override
  String? readSecret(String prompt, {required String valueName}) =>
      throw StateError('Fixture secret input must not be requested');
}

@internal
final class TestDeviceSockets implements DeviceSockets {
  const TestDeviceSockets();
  @override
  Future<Socket> connect(String host, int port, {Duration? timeout}) =>
      throw StateError('Fixture must not open device sockets');
  @override
  Future<ServerSocket> bindLoopback({int port = 0}) =>
      throw StateError('Fixture must not bind device sockets');
}
