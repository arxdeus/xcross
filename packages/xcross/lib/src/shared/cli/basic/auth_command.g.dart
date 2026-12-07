// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'auth_command.dart';

// **************************************************************************
// CliGenerator
// **************************************************************************

AuthArgs _$parseAuthArgsResult(ArgResults result) => AuthArgs()
  ..issuerId = result['issuer-id'] as String?
  ..issuerIdWasParsed = result.wasParsed('issuer-id')
  ..keyId = result['key-id'] as String?
  ..keyIdWasParsed = result.wasParsed('key-id')
  ..privateKey = result['private-key'] as String?
  ..privateKeyWasParsed = result.wasParsed('private-key')
  ..appleId = result['apple-id'] as String?
  ..appleIdWasParsed = result.wasParsed('apple-id')
  ..password = result['password'] as String?
  ..anisetteUrl = result['anisette-url'] as String?
  ..anisetteUrlWasParsed = result.wasParsed('anisette-url')
  ..importDistribution = result['import-distribution'] as String?
  ..importDistributionWasParsed = result.wasParsed('import-distribution')
  ..distributionKey = result['distribution-key'] as String?
  ..distributionKeyWasParsed = result.wasParsed('distribution-key');

ArgParser _$populateAuthArgsParser(ArgParser parser) => parser
  ..addOption(
    'issuer-id',
    help: 'App Store Connect API "Issuer ID" (one per team).',
  )
  ..addOption(
    'key-id',
    help: 'The API key\'s "Key ID", shown next to it in App Store Connect.',
  )
  ..addOption(
    'private-key',
    help: 'Path to the downloaded AuthKey_<keyId>.p8 file.',
  )
  ..addOption(
    'apple-id',
    help: 'Use Apple ID/password login. If omitted, xcross prompts.',
    valueHelp: 'email',
  )
  ..addOption(
    'password',
    help: 'Apple ID password (optional; prompted if omitted).',
  )
  ..addOption(
    'anisette-url',
    help:
        'Omnisette Mac-anisette server for Apple ID login. Defaults to https://mac-ani.jkcoxson.com. Any omnisette-server v3 deployment works (self-hosted or public). Can also be set with XCROSS_ANISETTE_URL.',
    valueHelp: 'url',
  )
  ..addOption(
    'import-distribution',
    help:
        'Import an existing Apple Distribution identity for the saved App Store Connect key: a PEM with the certificate and its unencrypted private key, or a certificate (.cer/.pem) with --distribution-key.',
    valueHelp: 'file',
  )
  ..addOption(
    'distribution-key',
    help: 'Unencrypted PEM private key for --import-distribution.',
    valueHelp: 'file',
  );

final _$parserForAuthArgs = _$populateAuthArgsParser(ArgParser());

AuthArgs parseAuthArgs(List<String> args) {
  final result = _$parserForAuthArgs.parse(args);
  return _$parseAuthArgsResult(result);
}
