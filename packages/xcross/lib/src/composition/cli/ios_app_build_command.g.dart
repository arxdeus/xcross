// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'ios_app_build_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

FlutterBuildArgs _$parseFlutterBuildArgsResult(ArgResults result) =>
    FlutterBuildArgs()
      ..target = result['target'] as String
      ..flavor = result['flavor'] as String?
      ..dartDefine = result['dart-define'] as List<String>
      ..dartDefineFromFile = result['dart-define-from-file'] as List<String>
      ..pub = result['pub'] as bool
      ..swiftBackend = result['swift-backend'] as String?
      ..targetPlatform = result['target-platform'] as String
      ..debug = result['debug'] as bool
      ..profile = result['profile'] as bool
      ..release = result['release'] as bool
      ..buildName = result['build-name'] as String?
      ..buildNumber = result['build-number'] as String?
      ..treeShakeIcons = result['tree-shake-icons'] as bool
      ..splitDebugInfo = result['split-debug-info'] as String?
      ..obfuscate = result['obfuscate'] as bool
      ..ipa = result['ipa'] as bool
      ..sign = result['sign'] as bool
      ..deviceId = result['device-id'] as String?
      ..udid = result['udid'] as String?
      ..exportMethod = result['export-method'] as String;

ArgParser _$populateFlutterBuildArgsParser(ArgParser parser) => parser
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
    'target-platform',
    help: 'Target platform: iphone or simulator.',
    defaultsTo: 'iphone',
  )
  ..addFlag(
    'debug',
    help: 'Build a debug (JIT) app (default).',
    negatable: false,
  )
  ..addFlag(
    'profile',
    help: 'Build an ahead-of-time compiled profile app (devices only).',
    negatable: false,
  )
  ..addFlag(
    'release',
    help: 'Build an ahead-of-time compiled release app (devices only).',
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
  ..addFlag(
    'ipa',
    abbr: 'i',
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
        'How the app will be distributed. app-store and ad-hoc sign with an Apple Distribution certificate and the real bundle id, using the App Store Connect key saved by "xcross auth" (implies --sign; no device). app-store needs --release.',
    defaultsTo: 'development',
    allowed: ['development', 'app-store', 'ad-hoc'],
  );

final _$parserForFlutterBuildArgs = _$populateFlutterBuildArgsParser(
  ArgParser(),
);

FlutterBuildArgs parseFlutterBuildArgs(List<String> args) {
  final result = _$parserForFlutterBuildArgs.parse(args);
  return _$parseFlutterBuildArgsResult(result);
}
