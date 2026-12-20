// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/windows/swiftpm/bundle_touch.dart';
import 'package:xcross/src/host/windows/swiftpm/command_forwarder.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/manifest_compiler.dart';

@internal
const swiftBuildShellName = 'xcross-swiftbuild-cmd';

/// Swift Build derives its Touch tool from the build process's ComSpec.
/// Keep the original shell for other commands, including nested builds.
@internal
Future<Map<String, String>> swiftBuildShellEnvironment(
  ProcessRunner runner,
  SwiftPmBuildCommand command,
) async {
  final adapter = command.linkAdapter;
  if (adapter == null) return command.environment;
  final host = runner.host;
  final env = host.environment;
  final paths = host.paths.context;
  final inherited = env.lookup(
    env.overlay(runner.effectiveEnvironment, command.environment),
    'ComSpec',
  );
  if (inherited == null || !paths.isAbsolute(inherited)) {
    return command.environment;
  }
  final isNestedBuild =
      paths.basenameWithoutExtension(inherited).toLowerCase() ==
      swiftBuildShellName;
  final shell = isNestedBuild
      ? _shellPolicy(host, inherited)['shell']! as String
      : inherited;
  final policy = {'shell': shell, 'products': command.targetBuildDir};
  final directory = paths.join(
    paths.dirname(adapter),
    'cmd-${manifestCompilerPolicyDigest(policy).substring(0, 16)}',
  );
  final shim = paths.join(directory, '$swiftBuildShellName.exe');
  await host.fileSystem
      .directory(host.paths.ioPath(directory))
      .create(recursive: true);
  await writeManifestCompilerFile(
    host,
    '$shim.policy.json',
    jsonEncode(policy),
  );
  await copyManifestCompilerExecutable(host, adapter, shim);
  return env.overlay(command.environment, {'ComSpec': shim});
}

Map<String, Object?> _shellPolicy(
  PlatformHostInterface host,
  String executable,
) {
  final file = host.fileSystem.file(
    host.paths.ioPath('$executable.policy.json'),
  );
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}

@internal
int runSwiftBuildShell(
  WindowsHostInterface host,
  String executable,
  List<String> arguments,
) {
  final paths = host.paths;
  final policy = _shellPolicy(host, executable);
  final products = policy['products']! as String;
  final targetsProduct =
      arguments.length == 5 &&
      paths.context.equals(paths.context.dirname(arguments[3]), products);
  if (targetsProduct && touchSwiftBuildBundle(arguments)) {
    return 0;
  }
  return forwardSwiftBuildShell(policy['shell']! as String);
}
