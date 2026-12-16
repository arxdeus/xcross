// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/build/flutter_packer.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';

@internal
abstract final class FlutterPackOperation {
  static Future<PackResult> pack<T extends PlatformHostInterface>({
    required FlutterBuildRuntime<T> runtime,
    required FlutterBuildOptions options,
    required String projectRoot,
    bool dartNative = false,
  }) async {
    options.validate(
      supportsPrecompiledModes: runtime.policy.supportsPrecompiledModes,
    );
    final bundleId = runtime.bundleIds.resolve(
      projectRoot,
      baseConfiguration: xcodeBaseConfiguration(options.buildMode),
      flavor: options.flavor,
    );
    final workspace = SwiftPmWorkspace.forProject(
      projectRoot,
      policy: runtime.policy,
      environment: runtime.runner.effectiveEnvironment,
    );
    final packer = FlutterPacker(
      resolveStep: dartNative ? DartNativeProjectResolver<T>() : null,
      runtime: runtime,
      projectRoot: projectRoot,
      bundleId: bundleId,
      options: options,
      artifactJunctionCapabilityResolver: () => runtime.plugins
          .resolveArtifactJunctionCapabilities(workspace: workspace),
    );
    runtime.runner.log.logInfo('Version', packer.request.versions.describe());
    final bundleDir = runtime.host.fileSystem.directory(
      p.join(packer.outputDirectory, '${packer.appName}.app'),
    );
    if (bundleDir.existsSync()) await bundleDir.delete(recursive: true);
    final built = await packer.pack();
    return PackResult(
      outputPath: built.appPath,
      bundleId: bundleId,
      projectRoot: projectRoot,
      dartDefines: built.dartDefines,
    );
  }
}
