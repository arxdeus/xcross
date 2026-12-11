// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'install_command.dart';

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

InstallArgs _$parseInstallArgsResult(ArgResults result) => InstallArgs()
  ..deviceId = result['device-id'] as String?
  ..udid = result['udid'] as String?
  ..usb = result['usb'] as bool
  ..wifi = result['wifi'] as bool
  ..deviceConnection = _$enumValueHelper(
    _$DeviceConnectionEnumMapBuildCli,
    result['device-connection'] as String,
  )
  ..ddi = result['ddi'] as String?
  ..launch = result['launch'] as bool
  ..resign = result['resign'] as bool
  ..verbose = result['verbose'] as bool;

const _$DeviceConnectionEnumMapBuildCli = <DeviceConnection, String>{
  DeviceConnection.attached: 'attached',
  DeviceConnection.wireless: 'wireless',
  DeviceConnection.both: 'both',
};

ArgParser _$populateInstallArgsParser(ArgParser parser) => parser
  ..addOption('device-id', abbr: 'd', help: 'Target device id or name.')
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
    'ddi',
    help: 'DeveloperDiskImage folder for iOS 15/16 launch.',
    valueHelp: 'dir',
  )
  ..addFlag('launch', help: 'Open the app after install.', defaultsTo: true)
  ..addFlag(
    'resign',
    help:
        'Sign with your account before installing. --no-resign installs the app as it is signed.',
    defaultsTo: true,
  )
  ..addFlag('verbose', abbr: 'v', help: 'Verbose output.', negatable: false);

final _$parserForInstallArgs = _$populateInstallArgsParser(ArgParser());

InstallArgs parseInstallArgs(List<String> args) {
  final result = _$parserForInstallArgs.parse(args);
  return _$parseInstallArgsResult(result);
}
