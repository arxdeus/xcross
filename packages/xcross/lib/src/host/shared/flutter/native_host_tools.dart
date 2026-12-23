// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/apple_host_tools.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';

@internal
abstract interface class NativeHostTools<T extends PlatformHostInterface>
    implements AppleHostTools<T> {
  @override
  T get host;
  String get artifactPlatform;

  /// SDK-only builds must use the host artifacts cached by [sdkRoot]'s Dart,
  /// which may run under emulation even when xcross itself is native.
  String engineCacheDirectory({String? sdkRoot});

  /// Whether flutter_tools downloads and refreshes the Flutter SDK's iOS
  /// engine artifacts (`bin/cache/artifacts/engine/ios`) on this host.
  ///
  /// When it does not, the `ios-sdk` artifact set is platform-filtered to
  /// nothing, yet updating it still rewrites `ios-sdk.stamp` to the current
  /// engine. That stamp then says nothing about the files on disk.
  bool get flutterManagesIosEngineArtifacts;
  @override
  ToolchainPluginLayoutInterface get toolchainPluginLayout;
  @override
  Future<HostCompiler> compiler(String clang);
  @override
  Future<String> forwarder(String executable, String? launcher);

  /// Makes [path] read the existing [target]: a link where the host can make
  /// one, else, for a file a hard link cannot reach (another volume), a copy
  /// that keeps the target's size and modification time.
  Future<void> link(String path, String target);
}

/// A host-specific launch failure that can be recognized in Flutter's output.
@internal
abstract interface class NativeAssetLaunchDiagnostics {
  NativeAssetLaunchDiagnostic? nativeAssetLaunchDiagnostic(
    String workspaceRoot,
  );
}

@internal
final class NativeAssetLaunchDiagnostic {
  const NativeAssetLaunchDiagnostic({
    required this.outputFragment,
    required this.hint,
  });

  final String outputFragment;
  final String hint;
}
