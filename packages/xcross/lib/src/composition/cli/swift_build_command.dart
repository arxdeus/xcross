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
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';

part 'swift_build_command.g.dart';

@internal
typedef SwiftCliPackOperation =
    Future<PackResult> Function({
      required SwiftBuildOptions options,
      required String targetPlatform,
    });

@internal
typedef SwiftIpaPackage = Future<String> Function(String appPath);

@internal
typedef SwiftSign =
    Future<String> Function({
      required String appPath,
      required String bundleId,
      required String? projectRoot,
      required String? udid,
      required String? deviceSelector,
    });

@internal
typedef SwiftDistributionSign =
    Future<String> Function({
      required String appPath,
      required String bundleId,
      required DistributionMethod method,
    });

@internal
typedef SwiftLogDone = void Function(String message);

/// Options for `xcross swift build`.
@internal
@CliOptions()
final class SwiftBuildArgs {
  @swiftBackendOption
  late String? swiftBackend;

  @CliOption(
    defaultsTo: SwiftConfiguration.debug,
    help: 'Build configuration: debug or release.',
  )
  late SwiftConfiguration configuration;

  @CliOption(
    valueHelp: 'path',
    help: 'Path to .xcodeproj, .xcworkspace, or Package.swift.',
  )
  late String? project;

  @CliOption(help: 'Xcode scheme name to build (.xcodeproj or .xcworkspace).')
  late String? scheme;

  @CliOption(help: 'SwiftPM product or Xcode target name to build.')
  late String? product;

  @CliOption(help: 'Override CFBundleIdentifier.')
  late String? bundleId;

  @CliOption(help: 'Override the iOS product name.')
  late String? appName;

  @CliOption(negatable: false, help: 'Output a .ipa file instead of a .app.')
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
        'app-store needs --configuration release.',
  )
  late String exportMethod;

  @CliOption(
    defaultsTo: 'iphone',
    help: 'Target platform: iphone or simulator.',
  )
  late String targetPlatform;

  @CliOption(
    abbr: 'v',
    help: 'Show full Swift, clang, and linker output.',
    negatable: false,
  )
  late bool verbose;
}

/// `xcross swift build` — build a SwiftPM or Xcode iOS `.app` (or `.ipa`)
/// without Xcode.
@internal
final class SwiftBuildCommand<T extends PlatformHostInterface>
    extends ParsedCommand<SwiftBuildArgs, void> {
  SwiftBuildCommand(XcrossRuntime<T> runtime, Pymd pymd)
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
        packOperation: ({required options, required targetPlatform}) =>
            composeBuildFeatures(
              targetPlatform,
              runtime,
              swiftBackend: options.swiftBackend,
              ipa: options.ipa,
            ).swiftAppOperation.pack(options: options),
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

  SwiftBuildCommand.withSeams({
    required this.log,
    required SwiftCliPackOperation packOperation,
    required SwiftIpaPackage packageIpa,
    required SwiftLogDone logDone,
    required SwiftSign sign,
    SwiftDistributionSign? signDistribution,
  }) : _sign = sign,
       _signDistribution = signDistribution,
       _packOperation = packOperation,
       _packageIpa = packageIpa,
       _logDone = logDone;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateSwiftBuildArgsParser(parser);

  @override
  SwiftBuildArgs parseOptions(ArgResults results) =>
      _$parseSwiftBuildArgsResult(results);

  final Log log;
  final SwiftCliPackOperation _packOperation;
  final SwiftIpaPackage _packageIpa;
  final SwiftLogDone _logDone;
  final SwiftSign _sign;
  final SwiftDistributionSign? _signDistribution;

  SwiftDistributionSign get _distributionSign =>
      _signDistribution ??
      ({required appPath, required bundleId, required method}) =>
          throw StateError('no distribution signer for $appPath');

  @override
  String get name => 'build';

  @override
  String get description => 'Build a SwiftPM or Xcode iOS .app without Xcode.';

  @override
  Future<void> run() async {
    if (options.verbose) log.setVerbose();
    final distribution = validateExportMethod(
      exportMethod: options.exportMethod,
      udid: options.udid,
      deviceSelector: options.deviceId,
      deviceBuild: options.targetPlatform == 'iphone',
      releaseBuild: options.configuration == SwiftConfiguration.release,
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
    if (options.sign && options.targetPlatform != 'iphone') {
      usageException('--sign applies to iphone builds only.');
    }

    final buildOptions = SwiftBuildOptions(
      configuration: options.configuration,
      swiftBackend: options.swiftBackend,
      projectPath: options.project,
      scheme: options.scheme,
      product: options.product,
      bundleId: options.bundleId,
      appName: options.appName,
      ipa: options.ipa,
    );
    final result = await _packOperation(
      options: buildOptions,
      targetPlatform: options.targetPlatform,
    );
    final isApp = result.kind == PackOutputKind.app;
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
        'Wrote unsigned $finalPath (use --sign, xcross swift run, or an '
            'external re-signer)',
      null => 'Wrote $finalPath',
    });
    log.events?.event('artifact', {
      'kind': options.ipa && isApp ? 'ipa' : result.kind.name,
      'path': finalPath,
    });
  }
}
