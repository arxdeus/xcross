// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'logs_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

LogsArgs _$parseLogsArgsResult(ArgResults result) => LogsArgs()
  ..udid = result['udid'] as String?
  ..app = result['app'] as String?
  ..process = result['process'] as List<String>
  ..grep = result['grep'] as String?
  ..level = result['level'] as String
  ..preset = result['preset'] as String?
  ..save = result['save'] as String?
  ..json = result['json'] as bool
  ..duration = result['duration'] as String?
  ..showSensitive = result['show-sensitive'] as bool;

ArgParser _$populateLogsArgsParser(ArgParser parser) => parser
  ..addOption('udid', help: 'Device UDID (when several are connected).')
  ..addOption('app', help: 'Only this app (bundle id); follows relaunches.')
  ..addMultiOption('process', help: 'Process name or pid (repeatable).')
  ..addOption('grep', help: 'Case-insensitive regex on the message.')
  ..addOption(
    'level',
    help: 'Minimum level.',
    defaultsTo: 'debug',
    allowed: ['debug', 'info', 'notice', 'error', 'fault'],
  )
  ..addOption(
    'preset',
    help: 'push/crash need --app.',
    allowed: ['push', 'crash', 'flutter'],
  )
  ..addOption('save', help: 'Also write the shown lines to this file.')
  ..addFlag('json', help: 'NDJSON events on stdout.', negatable: false)
  ..addOption('duration', help: 'Stop after this many seconds.')
  ..addFlag(
    'show-sensitive',
    help: 'Do not mask UDIDs, push tokens and emails.',
    negatable: false,
  );

final _$parserForLogsArgs = _$populateLogsArgsParser(ArgParser());

LogsArgs parseLogsArgs(List<String> args) {
  final result = _$parserForLogsArgs.parse(args);
  return _$parseLogsArgsResult(result);
}
