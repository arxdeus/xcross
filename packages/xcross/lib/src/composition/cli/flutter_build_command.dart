@internal
library;

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/cli/shared/ipa_packager.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';

part 'flutter_build_command.g.dart';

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
}) {
  final selected = [
    if (debug) FlutterBuildMode.debug,
    if (profile) FlutterBuildMode.profile,
    if (release) FlutterBuildMode.release,
  ];
  if (selected.length > 1) {
    usageException('Choose only one of --debug, --profile or --release.');
  }
  return selected.singleOrNull ?? FlutterBuildMode.debug;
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
        'development profile for the device from --device-id or --udid.',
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
        'connected.',
  )
  late String? udid;
}

/// `xcross flutter build` — build a Flutter iOS `.app` (optionally ipa).
///
/// `build` produces an unsigned bundle unless `--sign` is given; otherwise
/// signing happens when `xcross flutter run` installs it.
@internal
final class FlutterBuildCommand<T extends PlatformHostInterface>
    extends ParsedCommand<FlutterBuildArgs, void> {
  FlutterBuildCommand(this.runtime, this.pymd);
  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateFlutterBuildArgsParser(parser);
  @override
  FlutterBuildArgs parseOptions(ArgResults results) =>
      _$parseFlutterBuildArgsResult(results);

  final XcrossRuntime<T> runtime;
  final Pymd pymd;
  @override
  String get name => 'build';

  @override
  String get description => 'Build a Flutter iOS .app without Xcode.';

  @override
  Future<void> run() async {
    final mode = flutterBuildModeOf(
      debug: options.debug,
      profile: options.profile,
      release: options.release,
      usageException: usageException,
    );
    if (!options.sign && (options.deviceId != null || options.udid != null)) {
      usageException('--device-id and --udid require --sign.');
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

    final result = await FlutterPackOperation.pack(
      projectRoot: projectRoot,
      runtime: buildRuntime,
      options: buildOptions,
    );

    final signed = options.sign
        ? await _sign(result.appPath, result.bundleId, projectRoot)
        : null;

    final finalPath = options.ipa
        ? await IpaPackager(host: runtime.host).package(result.appPath)
        : result.appPath;
    runtime.log.logDone(
      signed == null
          ? 'Wrote unsigned $finalPath (use --sign, xcross flutter run, or '
                'an external re-signer)'
          : 'Wrote $finalPath (signed as $signed)',
    );
  }

  Future<String> _sign(
    String appPath,
    String bundleId,
    String projectRoot,
  ) async {
    final backend = await DeviceBackend.resolve(
      pymd,
      hostServices: runtime.appleHostServices,
      createNativeLibraryLoader: runtime.createNativeLibraryLoader,
      httpClients: runtime.signingHttpClients,
      prompt: runtime.commandPrompt,
    );
    final device = switch (options.udid) {
      final udid? => Device(name: udid, udid: udid, type: ConnectionType.usb),
      null => await backend.resolveDevice(
        selector: options.deviceId,
        mode: DeviceSearchMode.all,
      ),
    };
    runtime.log.logInfo(
      'Device',
      '${device.name} ${runtime.log.dim(device.udid)}',
    );
    final signed = await backend.sign(
      appPath,
      device: device,
      bundleId: bundleId,
      projectRoot: projectRoot,
    );
    return signed;
  }
}
