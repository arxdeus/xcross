// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:apple_developer_kit/shared/appstoreconnect/distribution_method.dart';
import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/swift_backend_option.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/cli/shared/ipa_packager.dart';
import 'package:xcross/src/shared/compose/models/compose_build_options.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';

part 'compose_build_command.g.dart';

@internal
typedef ComposeCliPackOperation =
    Future<PackResult> Function({
      required ComposeBuildOptions options,
      required bool requireRunnableApp,
      required String targetPlatform,
    });
@internal
typedef ComposeIpaPackage = Future<String> Function(String appPath);
@internal
typedef ComposeSign =
    Future<String> Function({
      required String appPath,
      required String bundleId,
      required String? projectRoot,
      required String? udid,
      required String? deviceSelector,
    });
@internal
typedef ComposeDistributionSign =
    Future<String> Function({
      required String appPath,
      required String bundleId,
      required DistributionMethod method,
    });
@internal
typedef ComposeLogDone = void Function(String message);

@internal
@CliOptions()
final class ComposeBuildArgs {
  @swiftBackendOption
  late String? swiftBackend;

  @CliOption(
    defaultsTo: ComposeConfiguration.debug,
    help: 'Build configuration: debug or release.',
  )
  late ComposeConfiguration configuration;

  @CliOption(help: 'Override CFBundleIdentifier.')
  late String? bundleId;

  @CliOption(help: 'Override the iOS product name.')
  late String? appName;

  @CliOption(
    negatable: false,
    help:
        'Output a .ipa file instead of a .app when the project produces an app.',
  )
  late bool ipa;

  @CliOption(
    negatable: false,
    help:
        'Build only the Kotlin/Native framework, even when the project has a Swift app or a Kotlin entry point.',
  )
  late bool framework;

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
        'app-store needs --configuration release.',
  )
  late String exportMethod;

  @CliOption(
    defaultsTo: ComposeEntryPreference.auto,
    help:
        'App entry point: auto (the SwiftUI @main host in the iOS app folder '
        'when present, else the Kotlin ComposeUIViewController), swift, or '
        'kotlin.',
  )
  late ComposeEntryPreference entry;

  @CliOption(
    valueHelp: 'path',
    help:
        'The iOS app folder (Xcode project, SwiftUI host, Info.plist), '
        'relative to the project root. Defaults to the ios_app_dir project '
        'setting, then iosApp or a single <dir>/iosApp.',
  )
  late String? iosAppDir;

  @CliOption(
    defaultsTo: 'iphone',
    help: 'Target platform: iphone or simulator.',
  )
  late String targetPlatform;

  @CliOption(
    abbr: 'v',
    help: 'Show full Gradle, Kotlin/Native, and linker output.',
    negatable: false,
  )
  late bool verbose;
}

@internal
final class ComposeBuildCommand<T extends PlatformHostInterface>
    extends ParsedCommand<ComposeBuildArgs, void> {
  ComposeBuildCommand(XcrossRuntime<T> runtime, Pymd pymd)
    : this.withSeams(
        sign:
            ({
              required appPath,
              required bundleId,
              required projectRoot,
              required udid,
              required deviceSelector,
            }) => signBundleForDevice(
              runtime,
              pymd,
              appPath: appPath,
              bundleId: bundleId,
              projectRoot: projectRoot,
              udid: udid,
              deviceSelector: deviceSelector,
            ),
        packOperation:
            ({
              required options,
              required requireRunnableApp,
              required targetPlatform,
            }) =>
                composeBuildFeatures(
                  targetPlatform,
                  runtime,
                  swiftBackend: options.swiftBackend,
                  ipa: options.ipa,
                ).composeOperation.pack(
                  options: options,
                  requireRunnableApp: requireRunnableApp,
                ),
        signDistribution:
            ({required appPath, required bundleId, required method}) =>
                signBundleForDistribution(
                  runtime,
                  appPath: appPath,
                  bundleId: bundleId,
                  method: method,
                ),
        packageIpa: IpaPackager(host: runtime.host).package,
        logDone: runtime.log.logDone,
        log: runtime.log,
      );

  ComposeBuildCommand.withSeams({
    required this.log,
    required ComposeCliPackOperation packOperation,
    required ComposeIpaPackage packageIpa,
    required ComposeLogDone logDone,
    required ComposeSign sign,
    ComposeDistributionSign? signDistribution,
  }) : _sign = sign,
       _signDistribution = signDistribution,
       _packOperation = packOperation,
       _packageIpa = packageIpa,
       _logDone = logDone;
  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateComposeBuildArgsParser(parser);
  @override
  ComposeBuildArgs parseOptions(ArgResults results) =>
      _$parseComposeBuildArgsResult(results);

  final Log log;
  final ComposeCliPackOperation _packOperation;
  final ComposeIpaPackage _packageIpa;
  final ComposeLogDone _logDone;
  final ComposeSign _sign;
  final ComposeDistributionSign? _signDistribution;

  ComposeDistributionSign get _distributionSign =>
      _signDistribution ??
      ({required appPath, required bundleId, required method}) =>
          throw StateError('no distribution signer for $appPath');

  @override
  String get name => 'build';

  @override
  String get description =>
      'Build a Compose Multiplatform iOS .app or .framework without Xcode.';

  @override
  Future<void> run() async {
    if (options.verbose) log.setVerbose();
    final distribution = validateExportMethod(
      exportMethod: options.exportMethod,
      udid: options.udid,
      deviceSelector: options.deviceId,
      deviceBuild: options.targetPlatform == 'iphone',
      releaseBuild: options.configuration == ComposeConfiguration.release,
      releaseFlag: '--configuration release',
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
    final signs = options.sign || distribution != null;
    if (options.sign && options.targetPlatform != 'iphone') {
      usageException('--sign applies to iphone builds only.');
    }
    if (signs && options.framework) {
      usageException(
        distribution == null
            ? '--sign cannot be combined with --framework.'
            : '--export-method ${options.exportMethod} cannot be combined '
                  'with --framework.',
      );
    }
    final buildOptions = ComposeBuildOptions(
      swiftBackend: options.swiftBackend,
      configuration: options.configuration,
      bundleId: options.bundleId,
      appName: options.appName,
      ipa: options.ipa,
      frameworkOnly: options.framework,
      entry: options.entry,
      iosAppDir: options.iosAppDir,
    );
    final result = await _packOperation(
      options: buildOptions,
      requireRunnableApp: false,
      targetPlatform: options.targetPlatform,
    );
    final isApp = result.kind == PackOutputKind.app;
    if (signs && !isApp) {
      throw XcrossError(
        '${distribution == null ? '--sign' : '--export-method ${options.exportMethod}'} '
        'needs an app, but this project built a framework.',
      );
    }
    final signed = switch (distribution) {
      final method? => await _distributionSign(
        appPath: result.appPath,
        bundleId: result.bundleId,
        method: method,
      ),
      null when options.sign => await _sign(
        appPath: result.appPath,
        bundleId: result.bundleId,
        projectRoot: result.projectRoot,
        udid: options.udid,
        deviceSelector: options.deviceId,
      ),
      null => null,
    };
    final finalPath = options.ipa && isApp
        ? await _packageIpa(result.appPath)
        : result.outputPath;
    _logDone(switch (signed) {
      final id? => 'Wrote $finalPath (signed as $id)',
      null when isApp =>
        'Wrote unsigned $finalPath (use --sign, xcross compose run, or an '
            'external re-signer)',
      null => 'Wrote $finalPath',
    });
    log.events?.event('artifact', {
      'kind': options.ipa && isApp ? 'ipa' : result.kind.name,
      'path': finalPath,
    });
  }
}
