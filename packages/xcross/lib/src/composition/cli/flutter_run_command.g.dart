// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'flutter_run_command.dart';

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

FlutterRunArgs _$parseFlutterRunArgsResult(ArgResults result) =>
    FlutterRunArgs()
      ..target = result['target'] as String
      ..flavor = result['flavor'] as String?
      ..dartDefine = result['dart-define'] as List<String>
      ..dartDefineFromFile = result['dart-define-from-file'] as List<String>
      ..pub = result['pub'] as bool
      ..deviceId = result['device-id'] as String?
      ..udid = result['udid'] as String?
      ..usb = result['usb'] as bool
      ..wifi = result['wifi'] as bool
      ..deviceConnection = _$enumValueHelper(
        _$DeviceConnectionEnumMapBuildCli,
        result['device-connection'] as String,
      )
      ..route = result['route'] as String?
      ..dartEntrypointArgs = result['dart-entrypoint-args'] as List<String>
      ..verbose = result['verbose'] as bool
      ..debug = result['debug'] as bool
      ..profile = result['profile'] as bool
      ..release = result['release'] as bool
      ..sim = result['sim'] as String?
      ..useApplicationBinary = result['use-application-binary'] as String?
      ..simHome = result['sim-home'] as String?
      ..simData = result['sim-data'] as String?;

const _$DeviceConnectionEnumMapBuildCli = <DeviceConnection, String>{
  DeviceConnection.attached: 'attached',
  DeviceConnection.wireless: 'wireless',
  DeviceConnection.both: 'both',
};

ArgParser _$populateFlutterRunArgsParser(ArgParser parser) => parser
  ..addOption(
    'target',
    abbr: 't',
    help: 'The main entry-point file of the application.',
    defaultsTo: 'lib/main.dart',
  )
  ..addOption(
    'flavor',
    help: 'Build a custom app flavor (sets FLUTTER_APP_FLAVOR).',
  )
  ..addMultiOption(
    'dart-define',
    abbr: 'D',
    help: 'Pass a KEY=VALUE define to the Dart compiler.',
  )
  ..addMultiOption(
    'dart-define-from-file',
    help: 'Load dart-defines from a .json or .env file.',
  )
  ..addFlag(
    'pub',
    help: 'Run "flutter pub get" before building.',
    defaultsTo: true,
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
  ..addOption('route', help: 'Initial route the app navigates to on launch.')
  ..addMultiOption(
    'dart-entrypoint-args',
    abbr: 'a',
    help: 'Pass arguments to the app main() (repeatable).',
  )
  ..addFlag('verbose', abbr: 'v', help: 'Verbose output.', negatable: false)
  ..addFlag(
    'debug',
    help: 'Run a debug (JIT) build (default).',
    negatable: false,
  )
  ..addFlag(
    'profile',
    help: 'Run an ahead-of-time compiled profile build, without hot reload.',
    negatable: false,
  )
  ..addFlag(
    'release',
    help: 'Run an ahead-of-time compiled release build, without hot reload.',
    negatable: false,
  )
  ..addOption(
    'sim',
    help:
        'Run the iOS release build in the simulator on this PC as this device profile (A or B, see `xcross sim devices`); no iPhone needed. First stage.',
  )
  ..addOption(
    'use-application-binary',
    help:
        'With --sim: run this .app or .ipa (full path) instead of building the project.',
  )
  ..addOption(
    'sim-home',
    help:
        'Development: the simulator head folder (else XCROSS_SIM_HOME, then the engine bundle).',
  )
  ..addOption(
    'sim-data',
    help: "The simulator's data folder (else XCROSS_SIM_DATA).",
  );

final _$parserForFlutterRunArgs = _$populateFlutterRunArgsParser(ArgParser());

FlutterRunArgs parseFlutterRunArgs(List<String> args) {
  final result = _$parserForFlutterRunArgs.parse(args);
  return _$parseFlutterRunArgsResult(result);
}
