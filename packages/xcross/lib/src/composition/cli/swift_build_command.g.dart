// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'swift_build_command.dart';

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

SwiftBuildArgs _$parseSwiftBuildArgsResult(ArgResults result) =>
    SwiftBuildArgs()
      ..swiftBackend = result['swift-backend'] as String?
      ..configuration = _$enumValueHelper(
        _$SwiftConfigurationEnumMapBuildCli,
        result['configuration'] as String,
      )
      ..project = result['project'] as String?
      ..scheme = result['scheme'] as String?
      ..product = result['product'] as String?
      ..bundleId = result['bundle-id'] as String?
      ..appName = result['app-name'] as String?
      ..ipa = result['ipa'] as bool
      ..sign = result['sign'] as bool
      ..deviceId = result['device-id'] as String?
      ..udid = result['udid'] as String?
      ..exportMethod = result['export-method'] as String
      ..targetPlatform = result['target-platform'] as String
      ..verbose = result['verbose'] as bool;

const _$SwiftConfigurationEnumMapBuildCli = <SwiftConfiguration, String>{
  SwiftConfiguration.debug: 'debug',
  SwiftConfiguration.release: 'release',
};

ArgParser _$populateSwiftBuildArgsParser(ArgParser parser) => parser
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
  ..addOption(
    'project',
    help: 'Path to .xcodeproj, .xcworkspace, or Package.swift.',
    valueHelp: 'path',
  )
  ..addOption(
    'scheme',
    help: 'Xcode scheme name to build (.xcodeproj or .xcworkspace).',
  )
  ..addOption('product', help: 'SwiftPM product or Xcode target name to build.')
  ..addOption('bundle-id', help: 'Override CFBundleIdentifier.')
  ..addOption('app-name', help: 'Override the iOS product name.')
  ..addFlag(
    'ipa',
    help: 'Output a .ipa file instead of a .app.',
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
    'target-platform',
    help: 'Target platform: iphone or simulator.',
    defaultsTo: 'iphone',
  )
  ..addFlag(
    'verbose',
    abbr: 'v',
    help: 'Show full Swift, clang, and linker output.',
    negatable: false,
  );

final _$parserForSwiftBuildArgs = _$populateSwiftBuildArgsParser(ArgParser());

SwiftBuildArgs parseSwiftBuildArgs(List<String> args) {
  final result = _$parserForSwiftBuildArgs.parse(args);
  return _$parseSwiftBuildArgsResult(result);
}
