// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/manifest_compiler.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_sdk.dart';

@internal
const swiftBuildLinkerName = 'xcross-swiftbuild-link';
@internal
const swiftBuildLinkerVariable = 'XCROSS_SWIFT_BUILD_LINKER';
@internal
const swiftBuildIbtoolName = 'xcross-ibtool';
@internal
const swiftBuildIbtoolVariable = 'XCROSS_SWIFT_BUILD_IBTOOL';

/// iOS build settings for a workspace on Linux or Windows.
@internal
final class SwiftBuildDestination {
  const SwiftBuildDestination._({
    required this.platforms,
    required this.sdk,
    required this.triple,
    required this.resources,
    required this.linkAdapter,
  });

  final String platforms;
  final String sdk;
  final String triple;
  final String resources;
  final String linkAdapter;

  static Future<SwiftBuildDestination>
  prepare<T extends PlatformHostInterface>({
    required SwiftPmFilesystem<T> filesystem,
    required AppleToolShimResolver<T> tools,
    required SwiftPmHostPolicy hostPolicy,
    required String outputDir,
    required IosDeploymentTarget target,
    required String sdkBundle,
    required String iosSdk,
    required String linker,
    required String swiftCompiler,
    required String clang,
    required String archiver,
  }) async {
    final host = filesystem.host;
    final paths = host.paths.context;
    final forwarder = await tools.resolveNativeAssetToolForwarder(
      tools.executable,
    );
    final configuration = {
      'swiftc': swiftCompiler,
      'clang': clang,
      'ar': archiver,
      'linker': linker,
      'compilerRt': ?target.compilerRuntime(sdkBundle, host.fileSystem),
      'platform': target.linkerPlatform,
      'minimum': target.version,
      'sdkVersion': darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion,
    };
    // Swift Build caches SDK settings and tool paths by directory.
    final identity = manifestCompilerPolicyDigest({
      'sdk': iosSdk,
      'tools': configuration,
      'schema': 3,
    }).substring(0, 16);
    final root = paths.join(outputDir, '.xcross', 'swb-$identity');
    final adapter = paths.join(
      root,
      host.paths.executableName(swiftBuildLinkerName),
    );
    final toolPath = SwiftPmFilesystem.jsonPath(adapter);
    final ibtool = paths.join(
      root,
      host.paths.executableName(swiftBuildIbtoolName),
    );
    final projected = await prepareSwiftBuildSdk(
      host: host,
      artifactFileSystem: filesystem.artifactFileSystem,
      iosSdk: iosSdk,
      outputDir: root,
      settings: {
        'CODE_SIGNING_ALLOWED': 'NO',
        'CODE_SIGNING_REQUIRED': 'NO',
        'AD_HOC_CODE_SIGNING_ALLOWED': 'NO',
        'CODE_SIGN_IDENTITY': '',
        'EAGER_LINKING': 'NO',
        'SUPPORTS_TEXT_BASED_API': 'NO',
        'GENERATE_TEXT_BASED_STUBS': 'NO',
        'GENERATE_INTERMEDIATE_TEXT_BASED_STUBS': 'NO',
        'COMPRESS_PNG_FILES': 'NO',
        'DEBUG_INFORMATION_FORMAT': 'dwarf',
        'IBC_EXEC': SwiftPmFilesystem.jsonPath(ibtool),
        'LD': toolPath,
        'LDPLUSPLUS': toolPath,
        'LIBTOOL': toolPath,
      },
    );
    await hostPolicy.installSwiftPmTool(
      host,
      name: swiftBuildLinkerName,
      variable: swiftBuildLinkerVariable,
      directory: root,
      executable: forwarder,
      configuration: jsonEncode(configuration),
    );
    await hostPolicy.installSwiftPmTool(
      host,
      name: swiftBuildIbtoolName,
      variable: swiftBuildIbtoolVariable,
      directory: root,
      executable: forwarder,
      configuration: '{}',
    );
    return SwiftBuildDestination._(
      platforms: paths.join(root, 'Platforms'),
      sdk: projected,
      triple: target.buildTriple,
      resources: darwinSwiftResourceDir(sdkBundle),
      linkAdapter: toolPath,
    );
  }
}
