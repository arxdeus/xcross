// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/build/release_symbol_stripper.dart';
import 'package:xcross/src/shared/cocoapods/pod_install.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_toolchain.dart';
import 'package:xcross/src/shared/swift_app/builder/swiftpm_app_builder.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_project_builder.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_discovery.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Resolves the project root directory when packing without an explicit root.
@internal
typedef SwiftCurrentDirectory = String Function();

/// Seam for overriding project discovery in unit tests.
@internal
typedef SwiftDetectProject =
    Future<SwiftProject> Function(
      String root, {
      required SwiftBuildOptions options,
    });

/// Seam for overriding the underlying build backend in unit tests.
@internal
typedef SwiftPackProject =
    Future<PackResult> Function(
      SwiftProject project, {
      required SwiftBuildOptions options,
    });

/// Unified entry point for discovering and building native Xcode
/// (`.xcodeproj`/`.xcworkspace`) and SwiftPM (`Package.swift` + optional
/// `xcross_project.yaml`) iOS applications into a ready-to-run `.app` bundle.
@internal
final class SwiftAppPackOperation<T extends PlatformHostInterface> {
  SwiftAppPackOperation(
    this.target, {
    required this.runner,
    required this.darwinLocations,
    required this.swiftPmBuilder,
    required this.commandLineSpiller,
    this.sdkInstallBundle,
  }) : _currentDirectory = (() => target.host.paths.context.current),
       _detectProject = null,
       _packProject = null;

  /// Seam-injected constructor for isolated CLI / operation unit tests.
  SwiftAppPackOperation.withSeams(
    this.target, {
    required this.runner,
    required this.darwinLocations,
    required this.swiftPmBuilder,
    required this.commandLineSpiller,
    required SwiftCurrentDirectory currentDirectory,
    required SwiftPackProject packProject,
    SwiftDetectProject? detectProject,
    this.sdkInstallBundle,
  }) : _currentDirectory = currentDirectory,
       _detectProject = detectProject,
       _packProject = packProject;

  final SwiftAppTarget<T> target;
  final ProcessRunner<T> runner;
  final DarwinToolchainLocationsInterface darwinLocations;
  final SwiftPmPackageBuilder<T> swiftPmBuilder;
  final CommandLineSpiller commandLineSpiller;
  final String? sdkInstallBundle;
  final SwiftCurrentDirectory _currentDirectory;
  final SwiftDetectProject? _detectProject;
  final SwiftPackProject? _packProject;

  /// Discovers the project under [projectRoot] (or current working directory),
  /// validates target output flags, builds the app bundle, and returns
  /// [PackResult].
  Future<PackResult> pack({
    SwiftBuildOptions options = const SwiftBuildOptions(),
    String? projectRoot,
  }) async {
    target.validateOutput(ipa: options.ipa);

    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final root = paths.normalize(
      paths.absolute(projectRoot ?? _currentDirectory()),
    );

    // Installation may create the workspace and rewrite the project. Resolve
    // only the requested container's location before reading either one.
    final explicit =
        options.projectPath?.trim() ??
        SwiftProjectConfigReader(fs, paths).loadIfExists(root)?.project;
    final container = explicit == null
        ? root
        : paths.normalize(paths.absolute(root, explicit));
    final directory = switch (paths.extension(container).toLowerCase()) {
      '.xcworkspace' || '.xcodeproj' || '.swift' => paths.dirname(container),
      _ => container,
    };
    final installed = await installPods(runner: runner, directory: directory);
    final SwiftProject project;
    if (_detectProject case final detect?) {
      project = await detect(root, options: options);
    } else {
      project = SwiftProjectDiscovery(
        fs,
        paths,
      ).discover(root, options: options);
    }

    if (_packProject case final packOverride?) {
      final res = await packOverride(project, options: options);
      return res;
    }

    final toolchain = await SwiftToolchainResolver(
      runner: runner,
      target: target,
      darwinLocations: darwinLocations,
      commandLineSpiller: commandLineSpiller,
      sdkInstallBundle: sdkInstallBundle,
    ).resolve();

    final compiler = NativeTargetCompiler(runner: runner, toolchain: toolchain);
    final resources = SwiftBundleResources(
      fileSystem: fs,
      paths: paths,
      log: runner.log,
    );
    final infoPlist = SwiftInfoPlist(
      fileSystem: fs,
      paths: paths,
      target: target,
      log: runner.log,
    );
    final assembler = SwiftBundleAssembler(
      target: target,
      resources: resources,
      log: runner.log,
    );

    final symbolStripper = ReleaseSymbolStripper(
      runner: runner,
      toolchain: DarwinToolchainResolver(runner, darwinLocations),
    );

    final PackResult packResult;
    switch (project.kind) {
      case SwiftProjectKind.swiftPackage:
        packResult = await SwiftPmAppBuilder(
          runner: runner,
          target: target,
          toolchain: toolchain,
          swiftPmBuilder: swiftPmBuilder,
          compiler: compiler,
          resources: resources,
          infoPlist: infoPlist,
          assembler: assembler,
          symbolStripper: symbolStripper,
        ).build(project, options: options);
      case SwiftProjectKind.xcodeProject || SwiftProjectKind.xcodeWorkspace:
        packResult =
            await XcodeProjectBuilder(
              runner: runner,
              target: target,
              toolchain: toolchain,
              swiftPmBuilder: swiftPmBuilder,
              compiler: compiler,
              resources: resources,
              infoPlist: infoPlist,
              assembler: assembler,
              symbolStripper: symbolStripper,
            ).build(
              project,
              options: options,
              installedPodsDirectory: installed ? directory : null,
            );
    }
    return packResult;
  }
}
