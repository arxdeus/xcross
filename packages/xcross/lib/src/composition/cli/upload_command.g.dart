// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'upload_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

T _$badNumberFormat<T extends num>(
  String source,
  String type,
  String argName,
) => throw FormatException(
  'Cannot parse "$source" into `$type` for option "$argName".',
);

UploadArgs _$parseUploadArgsResult(ArgResults result) => UploadArgs()
  ..appId = result['app-id'] as String?
  ..wait = result['wait'] as bool
  ..timeout =
      int.tryParse(result['timeout'] as String) ??
      _$badNumberFormat(result['timeout'] as String, 'int', 'timeout')
  ..dryRun = result['dry-run'] as bool;

ArgParser _$populateUploadArgsParser(ArgParser parser) => parser
  ..addOption(
    'app-id',
    help:
        'App Store Connect app id (the number in the app URL). Looked up from the bundle id when omitted.',
  )
  ..addFlag(
    'wait',
    help:
        'Wait until App Store Connect finishes processing the upload and report its verdict.',
    defaultsTo: true,
  )
  ..addOption(
    'timeout',
    help: 'How long --wait waits for upload processing before giving up.',
    valueHelp: 'minutes',
    defaultsTo: '30',
  )
  ..addFlag(
    'dry-run',
    help: 'Check the .ipa and look up the app, but do not upload anything.',
    negatable: false,
  );

final _$parserForUploadArgs = _$populateUploadArgsParser(ArgParser());

UploadArgs parseUploadArgs(List<String> args) {
  final result = _$parserForUploadArgs.parse(args);
  return _$parseUploadArgsResult(result);
}
