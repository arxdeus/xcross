// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/gate_mode.dart';
import 'package:xcross/src/shared/swiftpm/gate_platform.dart';
import 'package:xcross/src/target/shared/swiftpm/swiftpm_target_policy.dart';

@internal
final class PosixSwiftPmGatePlatform implements SwiftPmGatePlatform {
  const PosixSwiftPmGatePlatform({required this.fileSystem});
  @override
  final SwiftPmArtifactFileSystem fileSystem;
  @override
  bool matchesTarget<P extends PlatformHostInterface>(
    SwiftPmTargetPolicy<P> policy,
  ) => true;
  @override
  Future<String?> volumeIdentity(String path) async {
    final stat = fileSystem.directory(path).statSync();
    return '${stat.mode}:${stat.changed.microsecondsSinceEpoch}';
  }

  @override
  Future<bool> createProofAlias(String alias, String target) async {
    await fileSystem.link(alias).create(target);
    return fileSystem.directory(alias).existsSync();
  }

  @override
  Future<bool> verifyAlias(String alias, String target) =>
      fileSystem.isAliasTo(alias, target);
  @override
  Future<bool> probe({
    required SwiftPmGateMode mode,
    required String root,
    required String toolchainIdentity,
    required String sdkIdentity,
  }) async => false;
}
