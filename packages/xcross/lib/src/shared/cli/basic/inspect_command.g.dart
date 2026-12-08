// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'inspect_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

InspectArgs _$parseInspectArgsResult(ArgResults result) => InspectArgs()
  ..json = result['json'] as bool
  ..normalize = result['normalize'] as bool;

ArgParser _$populateInspectArgsParser(ArgParser parser) => parser
  ..addFlag(
    'json',
    help: 'Print one JSON document (schema v1).',
    negatable: false,
  )
  ..addFlag(
    'normalize',
    help: 'Normalize volatile fields in JSON output.',
    negatable: false,
  );

final _$parserForInspectArgs = _$populateInspectArgsParser(ArgParser());

InspectArgs parseInspectArgs(List<String> args) {
  final result = _$parserForInspectArgs.parse(args);
  return _$parseInspectArgsResult(result);
}
