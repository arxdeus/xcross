// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'inspect_project_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

InspectProjectArgs _$parseInspectProjectArgsResult(ArgResults result) =>
    InspectProjectArgs()..json = result['json'] as bool;

ArgParser _$populateInspectProjectArgsParser(ArgParser parser) => parser
  ..addFlag(
    'json',
    help: 'Print one JSON object instead of text.',
    negatable: false,
  );

final _$parserForInspectProjectArgs = _$populateInspectProjectArgsParser(
  ArgParser(),
);

InspectProjectArgs parseInspectProjectArgs(List<String> args) {
  final result = _$parserForInspectProjectArgs.parse(args);
  return _$parseInspectProjectArgsResult(result);
}
