// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:apple_developer_kit/shared/appstoreconnect/distribution_method.dart';
import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/cli/shared/ipa_packager.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';

part 'flutter_build_command.g.dart';

@internal
typedef FlutterBuildPack =
    Future<PackResult> Function(FlutterBuildOptions options);

@internal
typedef FlutterBuildSign =
    Future<String> Function({
      required String appPath,
      required String bundleId,
      required String projectRoot,
    });

@internal
typedef FlutterBuildDistributionSign =
    Future<String> Function({
      required String appPath,
      required String bundleId,
      required DistributionMethod method,
    });

@internal
typedef FlutterBuildIpa = Future<String> Function(String appPath);

/// Shared `flutter build`/`flutter run` options: entry-point target, flavor,
/// dart-defines, and `--pub`.
@internal
class CommonFlutterArgs {
  @CliOption(
    abbr: 't',
    defaultsTo: 'lib/main.dart',
    help: 'The main entry-point file of the application.',
  )
  late String target;

  @CliOption(help: 'Build a custom app flavor (sets FLUTTER_APP_FLAVOR).')
  late String? flavor;

  @CliOption(abbr: 'D', help: 'Pass a KEY=VALUE define to the Dart compiler.')
  late List<String> dartDefine;

  @CliOption(help: 'Load dart-defines from a .json or .env file.')
  late List<String> dartDefineFromFile;

  @CliOption(help: 'Run "flutter pub get" before building.', defaultsTo: true)
  late bool pub;
}

/// The single build mode selected by `--debug`/`--profile`/`--release`.
@internal
FlutterBuildMode flutterBuildModeOf({
  required bool debug,
  required bool profile,
  required bool release,
  required Never Function(String message) usageException,
  FlutterBuildMode defaultMode = FlutterBuildMode.debug,
}) {
  final selected = [
    if (debug) FlutterBuildMode.debug,
    if (profile) FlutterBuildMode.profile,
    if (release) FlutterBuildMode.release,
  ];
  if (selected.length > 1) {
    usageException('Choose only one of --debug, --profile or --release.');
  }
  return selected.singleOrNull ?? defaultMode;
}

/// Options for `xcross flutter build`.
@internal
@CliOptions()
final class FlutterBuildArgs extends CommonFlutterArgs {
  @CliOption(
    defaultsTo: 'iphone',
    help: 'Target platform: iphone or simulator.',
  )
  late String targetPlatform;

  @CliOption(negatable: false, help: 'Build a debug (JIT) app (default).')
  late bool debug;

  @CliOption(
    negatable: false,
    help: 'Build an ahead-of-time compiled profile app (devices only).',
  )
  late bool profile;

  @CliOption(
    negatable: false,
    help: 'Build an ahead-of-time compiled release app (devices only).',
  )
  late bool release;

  @CliOption(help: 'Version name (CFBundleShortVersionString).')
  late String? buildName;

  @CliOption(help: 'Version code (CFBundleVersion).')
  late String? buildNumber;

  @CliOption(
    defaultsTo: true,
    help:
        'Tree shake icon fonts so that only glyphs used by the application '
        'remain. Applies to profile and release builds.',
  )
  late bool treeShakeIcons;

  @CliOption(
    help:
        'Write Dart debug symbols to this directory instead of the app. '
        'Applies to profile and release builds.',
  )
  late String? splitDebugInfo;

  @CliOption(
    negatable: false,
    help:
        'Obfuscate Dart symbol names. Requires --split-debug-info; applies '
        'to profile and release builds.',
  )
  late bool obfuscate;

  @CliOption(
    abbr: 'i',
    negatable: false,
    help: 'Output a .ipa file instead of a .app.',
  )
  late bool ipa;

  @CliOption(
    negatable: false,
    help:
        'Sign the app with the account saved by "xcross auth" and a '
        'development profile for one device: --udid, else --device-id, else '
        'the connected device.',
  )
  late bool sign;

  @CliOption(
    abbr: 'd',
    help: 'Connected device id or name to sign for (with --sign).',
  )
  late String? deviceId;

  @CliOption(
    abbr: 'u',
    help:
        'Device UDID to sign for (with --sign); the device need not be '
        'connected. Wins if both selectors are set.',
  )
  late String? udid;

  @CliOption(
    defaultsTo: 'development',
    allowed: exportMethodNames,
    help:
        'How the app will be distributed. app-store and ad-hoc sign with an '
        'Apple Distribution certificate and the real bundle id, using the App '
        'Store Connect key saved by "xcross auth" (implies --sign; no device). '
        'app-store needs --release.',
  )
  late String exportMethod;
}

/// `xcross flutter build` — build a Flutter iOS `.app` (optionally ipa).
///
/// `build` produces an unsigned bundle unless `--sign` or a distribution
/// `--export-method` is given. Otherwise signing happens on install.
@internal
final class FlutterBuildCommand<T extends PlatformHostInterface>
    extends IosAppBuildCommand<T> {
  FlutterBuildCommand(super.runtime, super.pymd);

  @visibleForTesting
  FlutterBuildCommand.withSeams(
    super.runtime,
    super.pymd, {
    required super.pack,
    required super.sign,
    required super.packageIpa,
    super.signDistribution,
  }) : super.withSeams();

  @override
  String get description => 'Build a Flutter iOS .app without Xcode.';

  @override
  String get signingHint =>
      'use --sign, xcross flutter run, or an external re-signer';

  @override
  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  ) => FlutterPackOperation.pack(
    runtime: buildRuntime,
    projectRoot: projectRoot,
    options: buildOptions,
  );
}

/// Shared argument parsing, signing and IPA export for iOS app builders.
@internal
abstract base class IosAppBuildCommand<T extends PlatformHostInterface>
    extends ParsedCommand<FlutterBuildArgs, void> {
  IosAppBuildCommand(this.runtime, this.pymd)
    : _packOverride = null,
      _signOverride = null,
      _distributionSignOverride = null,
      _ipaOverride = null;

  /// Replaces the build, signing and IPA packaging, so tests can observe the
  /// command without a Flutter SDK, an Apple account or a device.
  @protected
  IosAppBuildCommand.withSeams(
    this.runtime,
    this.pymd, {
    required FlutterBuildPack pack,
    required FlutterBuildSign sign,
    required FlutterBuildIpa packageIpa,
    FlutterBuildDistributionSign? signDistribution,
  }) : _packOverride = pack,
       _signOverride = sign,
       _distributionSignOverride = signDistribution,
       _ipaOverride = packageIpa;
  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateFlutterBuildArgsParser(parser);
  @override
  FlutterBuildArgs parseOptions(ArgResults results) =>
      _$parseFlutterBuildArgsResult(results);

  final XcrossRuntime<T> runtime;
  final Pymd pymd;
  final FlutterBuildPack? _packOverride;
  final FlutterBuildSign? _signOverride;
  final FlutterBuildDistributionSign? _distributionSignOverride;
  final FlutterBuildIpa? _ipaOverride;
  @override
  String get name => 'build';

  @protected
  String get signingHint => 'use --sign or an external re-signer';

  @protected
  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  );

  @override
  Future<void> run() async {
    final mode = flutterBuildModeOf(
      debug: options.debug,
      profile: options.profile,
      release: options.release,
      usageException: usageException,
    );
    final distribution = validateExportMethod(
      exportMethod: options.exportMethod,
      udid: options.udid,
      deviceSelector: options.deviceId,
      deviceBuild: options.targetPlatform == 'iphone',
      releaseBuild: mode == FlutterBuildMode.release,
      releaseFlag: '--release',
      usageException: usageException,
    );
    if (distribution == null) {
      validateBuildSigningArgs(
        sign: options.sign,
        udid: options.udid,
        deviceSelector: options.deviceId,
        usageException: usageException,
      );
    }
    if (options.sign && options.targetPlatform != 'iphone') {
      usageException('--sign applies to iphone builds only.');
    }
    final features = composeBuildFeatures(
      options.targetPlatform,
      runtime,
      ipa: options.ipa,
    );
    final buildRuntime = features.flutterRuntime;
    final projectRoot = runtime.host.paths.context.current;
    final buildOptions = await buildRuntime.options.resolve(
      target: options.target,
      dartDefine: options.dartDefine,
      dartDefineFromFile: options.dartDefineFromFile,
      pub: options.pub,
      buildName: options.buildName,
      buildNumber: options.buildNumber,
      flavor: options.flavor,
      buildMode: mode,
      treeShakeIcons: options.treeShakeIcons,
      splitDebugInfo: options.splitDebugInfo,
      obfuscate: options.obfuscate,
      projectRoot: projectRoot,
    );

    final result =
        await _packOverride?.call(buildOptions) ??
        await packApp(buildRuntime, projectRoot, buildOptions);

    final signed = switch (distribution) {
      final method? => await _signForDistribution(
        result.appPath,
        result.bundleId,
        method,
      ),
      null when options.sign => await _sign(
        result.appPath,
        result.bundleId,
        projectRoot,
      ),
      null => null,
    };

    final finalPath = options.ipa
        ? await (_ipaOverride ?? IpaPackager(host: runtime.host).package)(
            result.appPath,
          )
        : result.appPath;
    runtime.log.logDone(
      signed == null
          ? 'Wrote unsigned $finalPath ($signingHint)'
          : 'Wrote $finalPath (signed as $signed)',
    );
    runtime.log.events?.event('artifact', {
      'kind': options.ipa ? 'ipa' : 'app',
      'path': finalPath,
    });
  }

  Future<String> _signForDistribution(
    String appPath,
    String bundleId,
    DistributionMethod method,
  ) =>
      _distributionSignOverride?.call(
        appPath: appPath,
        bundleId: bundleId,
        method: method,
      ) ??
      signBundleForDistribution(
        runtime,
        appPath: appPath,
        bundleId: bundleId,
        method: method,
      );

  Future<String> _sign(String appPath, String bundleId, String projectRoot) =>
      _signOverride?.call(
        appPath: appPath,
        bundleId: bundleId,
        projectRoot: projectRoot,
      ) ??
      signBundleForDevice(
        runtime,
        pymd,
        appPath: appPath,
        bundleId: bundleId,
        projectRoot: projectRoot,
        udid: options.udid,
        deviceSelector: options.deviceId,
      );
}
