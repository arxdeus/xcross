// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'swift_run_command.dart';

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

SwiftRunArgs _$parseSwiftRunArgsResult(ArgResults result) => SwiftRunArgs()
  ..targetPlatform = result['target-platform'] as String
  ..swiftBackend = result['swift-backend'] as String?
  ..deviceId = result['device-id'] as String?
  ..udid = result['udid'] as String?
  ..usb = result['usb'] as bool
  ..wifi = result['wifi'] as bool
  ..deviceConnection = _$enumValueHelper(
    _$DeviceConnectionEnumMapBuildCli,
    result['device-connection'] as String,
  )
  ..configuration = _$enumValueHelper(
    _$SwiftConfigurationEnumMapBuildCli,
    result['configuration'] as String,
  )
  ..project = result['project'] as String?
  ..scheme = result['scheme'] as String?
  ..product = result['product'] as String?
  ..bundleId = result['bundle-id'] as String?
  ..appName = result['app-name'] as String?
  ..appArgument = result['app-argument'] as List<String>
  ..watch = result['watch'] as bool
  ..verbose = result['verbose'] as bool;

const _$DeviceConnectionEnumMapBuildCli = <DeviceConnection, String>{
  DeviceConnection.attached: 'attached',
  DeviceConnection.wireless: 'wireless',
  DeviceConnection.both: 'both',
};

const _$SwiftConfigurationEnumMapBuildCli = <SwiftConfiguration, String>{
  SwiftConfiguration.debug: 'debug',
  SwiftConfiguration.release: 'release',
};

ArgParser _$populateSwiftRunArgsParser(ArgParser parser) => parser
  ..addOption(
    'target-platform',
    help: 'Target platform. Simulator requires --udid of a booted simulator.',
    defaultsTo: 'iphone',
    allowed: ['iphone', 'simulator'],
  )
  ..addOption(
    'swift-backend',
    help:
        'SwiftPM build engine. Overrides swift_backend in project settings (default: swiftbuild).',
    allowed: ['swiftbuild', 'native-legacy'],
  )
  ..addOption(
    'device-id',
    abbr: 'd',
    help: 'Target device id or name (flutter-style).',
  )
  ..addOption('udid', abbr: 'u', help: 'Target device UDID.')
  ..addFlag('usb', help: 'Search USB devices only.', negatable: false)
  ..addFlag('wifi', help: 'Search Wi-Fi devices only.', negatable: false)
  ..addOption(
    'device-connection',
    help: 'Discovery: attached (USB), wireless (Wi-Fi), or both.',
    defaultsTo: 'both',
    allowed: ['attached', 'wireless', 'both'],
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
  ..addMultiOption(
    'app-argument',
    abbr: 'a',
    help: 'Pass arguments to the app main() (repeatable).',
  )
  ..addFlag(
    'watch',
    abbr: 'w',
    help:
        'Watch Swift/Xcode sources and rebuild, reinstall, and relaunch on "r".',
    negatable: false,
  )
  ..addFlag('verbose', abbr: 'v', help: 'Verbose output.', negatable: false);

final _$parserForSwiftRunArgs = _$populateSwiftRunArgsParser(ArgParser());

SwiftRunArgs parseSwiftRunArgs(List<String> args) {
  final result = _$parserForSwiftRunArgs.parse(args);
  return _$parseSwiftRunArgsResult(result);
}
