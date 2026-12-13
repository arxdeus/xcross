// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/target/iphone/swift_app/iphone_swift_app_target.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';

@internal
final class IPhoneComposeTarget<T extends PlatformHostInterface>
    extends BaseComposeTarget<T> {
  IPhoneComposeTarget(IPhoneTargetInterface<T> super.target, super.host)
    : swiftAppTarget = IPhoneSwiftAppTarget(target);

  @override
  final IPhoneSwiftAppTarget<T> swiftAppTarget;
  @override
  String get konanTarget => 'ios_arm64';
  @override
  String get gradleTarget => 'iosArm64';
  @override
  String get outputDirectory => 'xcross-ios';
  @override
  String get compilerRtName => 'libclang_rt.ios.a';
  @override
  bool get embedsEntitlements => true;
  @override
  String runnerDirectory(String root, String language) => language == 'swift'
      ? p.join(root, 'build', 'xcross-compose')
      : p.join(root, 'iosApp', '.build', 'runner');
  @override
  String generatedRunnerDirectory(String root) =>
      p.join(root, 'build', 'xcross-compose', 'generated-runner');
  @override
  void validateOutput({required bool ipa}) {}
  @override
  Future<void> finishBundle(String appPath, ProcessRunner<T> runner) async {}
  @override
  Iterable<String> resourceCandidates(
    String modulePath,
    String frameworkPath,
  ) sync* {
    final segments = p.split(frameworkPath);
    final index = segments.indexOf('bin');
    final target =
        index >= 0 &&
            index + 1 < segments.length &&
            isDeviceResourceTarget(segments[index + 1])
        ? segments[index + 1]
        : gradleTarget;
    yield* primaryResourceCandidates(modulePath, target);
    yield* deviceResourceFallbacks(
      p.join(
        modulePath,
        'build',
        'kotlin-multiplatform-resources',
        'aggregated-resources',
      ),
      '',
      host.fileSystem,
    );
    yield* deviceResourceFallbacks(
      p.join(modulePath, 'build', 'processedResources'),
      'main',
      host.fileSystem,
    );
  }
}
