// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'swift_new_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

SwiftNewArgs _$parseSwiftNewArgsResult(ArgResults result) => SwiftNewArgs()
  ..orgId = result['org-id'] as String
  ..bundleId = result['bundle-id'] as String?
  ..executable = result['executable'] as bool
  ..skipLsp = result['skip-lsp'] as bool
  ..force = result['force'] as bool
  ..directory = result['directory'] as String?;

ArgParser _$populateSwiftNewArgsParser(ArgParser parser) => parser
  ..addOption(
    'org-id',
    help:
        'Reverse-DNS organization identifier used to derive the bundle ID when --bundle-id is omitted.',
    defaultsTo: 'com.example',
  )
  ..addOption(
    'bundle-id',
    help:
        'Explicit CFBundleIdentifier (stored as swift.bundle_id in xcross_project.yaml instead of swift.org_id).',
  )
  ..addFlag(
    'executable',
    help:
        'Generate an executable Package.swift product instead of a library product.',
    negatable: false,
  )
  ..addFlag(
    'skip-lsp',
    help:
        'Skip generating .sourcekit-lsp/config.json and set swift.skip_lsp: true in xcross_project.yaml.',
    negatable: false,
  )
  ..addFlag(
    'force',
    help: 'Overwrite existing files in a non-empty target directory.',
    negatable: false,
  )
  ..addOption(
    'directory',
    help:
        'Parent directory where <name> is created (defaults to the current directory).',
    valueHelp: 'path',
  );

final _$parserForSwiftNewArgs = _$populateSwiftNewArgsParser(ArgParser());

SwiftNewArgs parseSwiftNewArgs(List<String> args) {
  final result = _$parserForSwiftNewArgs.parse(args);
  return _$parseSwiftNewArgsResult(result);
}
