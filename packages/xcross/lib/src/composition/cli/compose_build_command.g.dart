// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'compose_build_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

T _$enumValueHelper<T>(Map<T, String> enumValues, String source) => enumValues
    .entries
    .singleWhere(
      (e) => e.value == source,
      orElse: () => throw ArgumentError(
        '`$source` is not one of the supported values: '
        '${enumValues.values.join(', ')}',
      ),
    )
    .key;

ComposeBuildArgs _$parseComposeBuildArgsResult(ArgResults result) =>
    ComposeBuildArgs()
      ..swiftBackend = result['swift-backend'] as String?
      ..configuration = _$enumValueHelper(
        _$ComposeConfigurationEnumMapBuildCli,
        result['configuration'] as String,
      )
      ..bundleId = result['bundle-id'] as String?
      ..appName = result['app-name'] as String?
      ..ipa = result['ipa'] as bool
      ..framework = result['framework'] as bool
      ..sign = result['sign'] as bool
      ..deviceId = result['device-id'] as String?
      ..udid = result['udid'] as String?
      ..exportMethod = result['export-method'] as String
      ..entry = _$enumValueHelper(
        _$ComposeEntryPreferenceEnumMapBuildCli,
        result['entry'] as String,
      )
      ..iosAppDir = result['ios-app-dir'] as String?
      ..targetPlatform = result['target-platform'] as String
      ..verbose = result['verbose'] as bool;

const _$ComposeConfigurationEnumMapBuildCli = <ComposeConfiguration, String>{
  ComposeConfiguration.debug: 'debug',
  ComposeConfiguration.release: 'release',
};

const _$ComposeEntryPreferenceEnumMapBuildCli =
    <ComposeEntryPreference, String>{
      ComposeEntryPreference.auto: 'auto',
      ComposeEntryPreference.swift: 'swift',
      ComposeEntryPreference.kotlin: 'kotlin',
    };

ArgParser _$populateComposeBuildArgsParser(ArgParser parser) => parser
  ..addOption(
    'swift-backend',
    help:
        'SwiftPM build engine. Overrides swift_backend in project settings (default: swiftbuild).',
    allowed: ['swiftbuild', 'native-legacy'],
  )
  ..addOption(
    'configuration',
    help: 'Build configuration: debug or release.',
    defaultsTo: 'debug',
    allowed: ['debug', 'release'],
  )
  ..addOption('bundle-id', help: 'Override CFBundleIdentifier.')
  ..addOption('app-name', help: 'Override the iOS product name.')
  ..addFlag(
    'ipa',
    help:
        'Output a .ipa file instead of a .app when the project produces an app.',
    negatable: false,
  )
  ..addFlag(
    'framework',
    help:
        'Build only the Kotlin/Native framework, even when the project has a Swift app or a Kotlin entry point.',
    negatable: false,
  )
  ..addFlag(
    'sign',
    help:
        'Sign the app with the account saved by "xcross auth" and a development profile for one device: --udid, else --device-id, else the connected device.',
    negatable: false,
  )
  ..addOption(
    'device-id',
    abbr: 'd',
    help: 'Connected device id or name to sign for (with --sign).',
  )
  ..addOption(
    'udid',
    abbr: 'u',
    help:
        'Device UDID to sign for (with --sign); the device need not be connected. Wins if both selectors are set.',
  )
  ..addOption(
    'export-method',
    help:
        'How the app will be distributed. app-store and ad-hoc sign with an Apple Distribution certificate and the real bundle id, using the App Store Connect key saved by "xcross auth" (implies --sign; no device). app-store needs --configuration release.',
    defaultsTo: 'development',
    allowed: ['development', 'app-store', 'ad-hoc'],
  )
  ..addOption(
    'entry',
    help:
        'App entry point: auto (the SwiftUI @main host in the iOS app folder when present, else the Kotlin ComposeUIViewController), swift, or kotlin.',
    defaultsTo: 'auto',
    allowed: ['auto', 'swift', 'kotlin'],
  )
  ..addOption(
    'ios-app-dir',
    help:
        'The iOS app folder (Xcode project, SwiftUI host, Info.plist), relative to the project root. Defaults to the ios_app_dir project setting, then iosApp or a single <dir>/iosApp.',
    valueHelp: 'path',
  )
  ..addOption(
    'target-platform',
    help: 'Target platform: iphone or simulator.',
    defaultsTo: 'iphone',
  )
  ..addFlag(
    'verbose',
    abbr: 'v',
    help: 'Show full Gradle, Kotlin/Native, and linker output.',
    negatable: false,
  );

final _$parserForComposeBuildArgs = _$populateComposeBuildArgsParser(
  ArgParser(),
);

ComposeBuildArgs parseComposeBuildArgs(List<String> args) {
  final result = _$parserForComposeBuildArgs.parse(args);
  return _$parseComposeBuildArgsResult(result);
}
