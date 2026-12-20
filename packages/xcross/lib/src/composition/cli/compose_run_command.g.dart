// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'compose_run_command.dart';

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

ComposeRunArgs _$parseComposeRunArgsResult(ArgResults result) =>
    ComposeRunArgs()
      ..swiftBackend = result['swift-backend'] as String?
      ..deviceId = result['device-id'] as String?
      ..udid = result['udid'] as String?
      ..usb = result['usb'] as bool
      ..wifi = result['wifi'] as bool
      ..deviceConnection = _$enumValueHelper(
        _$DeviceConnectionEnumMapBuildCli,
        result['device-connection'] as String,
      )
      ..bundleId = result['bundle-id'] as String?
      ..appArgument = result['app-argument'] as List<String>
      ..entry = _$enumValueHelper(
        _$ComposeEntryPreferenceEnumMapBuildCli,
        result['entry'] as String,
      )
      ..iosAppDir = result['ios-app-dir'] as String?
      ..watch = result['watch'] as bool
      ..verbose = result['verbose'] as bool;

const _$DeviceConnectionEnumMapBuildCli = <DeviceConnection, String>{
  DeviceConnection.attached: 'attached',
  DeviceConnection.wireless: 'wireless',
  DeviceConnection.both: 'both',
};

const _$ComposeEntryPreferenceEnumMapBuildCli =
    <ComposeEntryPreference, String>{
      ComposeEntryPreference.auto: 'auto',
      ComposeEntryPreference.swift: 'swift',
      ComposeEntryPreference.kotlin: 'kotlin',
    };

ArgParser _$populateComposeRunArgsParser(ArgParser parser) => parser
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
    'bundle-id',
    help:
        'Override CFBundleIdentifier. An App ID your team already owns is signed as-is, keeping Sign in with Apple, passkeys and push.',
  )
  ..addMultiOption(
    'app-argument',
    abbr: 'a',
    help: 'Pass arguments to the app main() (repeatable).',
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
  ..addFlag(
    'watch',
    help:
        'Watch Kotlin sources and rebuild, reinstall, and relaunch on "r". Kotlin/Native is AOT-compiled, so this is a fast restart, not an in-place hot reload.',
    negatable: false,
  )
  ..addFlag('verbose', abbr: 'v', help: 'Verbose output.', negatable: false);

final _$parserForComposeRunArgs = _$populateComposeRunArgsParser(ArgParser());

ComposeRunArgs parseComposeRunArgs(List<String> args) {
  final result = _$parserForComposeRunArgs.parse(args);
  return _$parseComposeRunArgsResult(result);
}
