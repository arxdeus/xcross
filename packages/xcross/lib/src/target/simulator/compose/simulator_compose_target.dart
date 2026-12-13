// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/bundle/adhoc_bundle_signer.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';
import 'package:xcross/src/target/simulator/swift_app/simulator_swift_app_target.dart';

@internal
final class SimulatorComposeTarget<T extends PlatformHostInterface>
    extends BaseComposeTarget<T> {
  SimulatorComposeTarget(SimulatorTargetInterface<T> super.target, super.host)
    : swiftAppTarget = SimulatorSwiftAppTarget(target);

  @override
  final SimulatorSwiftAppTarget<T> swiftAppTarget;

  @override
  String get konanTarget => 'ios_simulator_arm64';
  @override
  String get gradleTarget => 'iosSimulatorArm64';
  @override
  String get outputDirectory => 'xcross-ios-simulator';
  @override
  String get compilerRtName => 'libclang_rt.iossim.a';
  @override
  bool get embedsEntitlements => false;
  @override
  String runnerDirectory(String root, String language) =>
      host.paths.context.join(
        root,
        'build',
        outputDirectory,
        language == 'swift' ? 'swift-runner' : 'runner',
      );
  @override
  String generatedRunnerDirectory(String root) => host.paths.context.join(
    root,
    'build',
    outputDirectory,
    'generated-runner',
  );
  @override
  Iterable<String> resourceCandidates(
    String modulePath,
    String frameworkPath,
  ) => primaryResourceCandidates(modulePath, gradleTarget);
  @override
  void validateOutput({required bool ipa}) {
    if (ipa) {
      throw XcrossError('Simulator builds cannot be packaged as an IPA.');
    }
  }

  @override
  Future<void> finishBundle(String appPath, ProcessRunner<T> runner) {
    final paths = host.paths.context;
    return AdHocBundleSigner(
      fileSystem: host.fileSystem,
      paths: paths,
      log: runner.log,
    ).signAppBundle(
      appPath,
      fallbackBundleId: paths.basenameWithoutExtension(appPath),
    );
  }
}
