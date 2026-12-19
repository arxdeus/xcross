// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'ios_app_install_command.dart';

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

IosAppInstallArgs _$parseIosAppInstallArgsResult(ArgResults result) =>
    IosAppInstallArgs()
      ..target = result['target'] as String
      ..flavor = result['flavor'] as String?
      ..dartDefine = result['dart-define'] as List<String>
      ..dartDefineFromFile = result['dart-define-from-file'] as List<String>
      ..pub = result['pub'] as bool
      ..swiftBackend = result['swift-backend'] as String?
      ..app = result['app'] as String?
      ..release = result['release'] as bool
      ..profile = result['profile'] as bool
      ..debug = result['debug'] as bool
      ..buildName = result['build-name'] as String?
      ..buildNumber = result['build-number'] as String?
      ..treeShakeIcons = result['tree-shake-icons'] as bool
      ..splitDebugInfo = result['split-debug-info'] as String?
      ..obfuscate = result['obfuscate'] as bool
      ..deviceId = result['device-id'] as String?
      ..udid = result['udid'] as String?
      ..usb = result['usb'] as bool
      ..wifi = result['wifi'] as bool
      ..deviceConnection = _$enumValueHelper(
        _$DeviceConnectionEnumMapBuildCli,
        result['device-connection'] as String,
      )
      ..verbose = result['verbose'] as bool;

const _$DeviceConnectionEnumMapBuildCli = <DeviceConnection, String>{
  DeviceConnection.attached: 'attached',
  DeviceConnection.wireless: 'wireless',
  DeviceConnection.both: 'both',
};

ArgParser _$populateIosAppInstallArgsParser(ArgParser parser) => parser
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
    help: 'Run the SDK pub get command before building.',
    defaultsTo: true,
  )
  ..addOption(
    'swift-backend',
    help:
        'SwiftPM build engine. Overrides swift_backend in project settings (default: swiftbuild).',
    allowed: ['swiftbuild', 'native-legacy'],
  )
  ..addOption(
    'app',
    help:
        'Install an existing .app bundle instead of building the current project.',
  )
  ..addFlag(
    'release',
    help: 'Build and install an ahead-of-time compiled release app (default).',
    negatable: false,
  )
  ..addFlag(
    'profile',
    help: 'Build and install an ahead-of-time compiled profile app.',
    negatable: false,
  )
  ..addFlag(
    'debug',
    help:
        'Build and install a debug (JIT) app (cannot launch without a debugger attached).',
    negatable: false,
  )
  ..addOption('build-name', help: 'Version name (CFBundleShortVersionString).')
  ..addOption('build-number', help: 'Version code (CFBundleVersion).')
  ..addFlag(
    'tree-shake-icons',
    help:
        'Tree shake icon fonts so that only glyphs used by the application remain. Applies to profile and release builds.',
    defaultsTo: true,
  )
  ..addOption(
    'split-debug-info',
    help:
        'Write Dart debug symbols to this directory instead of the app. Applies to profile and release builds.',
  )
  ..addFlag(
    'obfuscate',
    help:
        'Obfuscate Dart symbol names. Requires --split-debug-info; applies to profile and release builds.',
    negatable: false,
  )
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
  ..addFlag('verbose', abbr: 'v', help: 'Verbose output.', negatable: false);

final _$parserForIosAppInstallArgs = _$populateIosAppInstallArgsParser(
  ArgParser(),
);

IosAppInstallArgs parseIosAppInstallArgs(List<String> args) {
  final result = _$parserForIosAppInstallArgs.parse(args);
  return _$parseIosAppInstallArgsResult(result);
}
