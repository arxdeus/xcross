// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/appstoreconnect.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/developer_services_team_discovery_client.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/anisette_provider.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/omnisette_provider.dart';
import 'package:apple_developer_kit/shared/grandslam/app_token_exchange.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_login.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_session_store.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_two_factor.dart';
import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/auth/signing_availability.dart';
import 'package:xcross/src/shared/auth/signing_session.dart';
import 'package:xcross/src/shared/cli/command_prompt.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';

part 'auth_command.g.dart';

/// Options for `xcross auth`.
@internal
@CliOptions()
final class AuthArgs {
  @CliOption(help: 'App Store Connect API "Issuer ID" (one per team).')
  late String? issuerId;

  late bool issuerIdWasParsed;

  @CliOption(
    help: "The API key's \"Key ID\", shown next to it in App Store Connect.",
  )
  late String? keyId;

  late bool keyIdWasParsed;

  @CliOption(help: 'Path to the downloaded AuthKey_<keyId>.p8 file.')
  late String? privateKey;

  late bool privateKeyWasParsed;

  @CliOption(
    valueHelp: 'email',
    help: 'Use Apple ID/password login. If omitted, xcross prompts.',
  )
  late String? appleId;

  late bool appleIdWasParsed;

  @CliOption(help: 'Apple ID password (optional; prompted if omitted).')
  late String? password;

  @CliOption(
    valueHelp: 'url',
    help:
        'Omnisette Mac-anisette server for Apple ID login. Defaults to '
        'https://mac-ani.jkcoxson.com. Any omnisette-server v3 '
        'deployment works (self-hosted or public). Can also be set with '
        'XCROSS_ANISETTE_URL.',
  )
  late String? anisetteUrl;

  late bool anisetteUrlWasParsed;

  @CliOption(
    valueHelp: 'file',
    help:
        'Import an existing Apple Distribution identity for the saved App '
        'Store Connect key: a PEM with the certificate and its unencrypted '
        'private key, or a certificate (.cer/.pem) with --distribution-key.',
  )
  late String? importDistribution;

  late bool importDistributionWasParsed;

  @CliOption(
    valueHelp: 'file',
    help: 'Unencrypted PEM private key for --import-distribution.',
  )
  late String? distributionKey;

  late bool distributionKeyWasParsed;
}

const _authOptionNames = [
  'issuer-id',
  'key-id',
  'private-key',
  'apple-id',
  'password',
  'anisette-url',
  'import-distribution',
  'distribution-key',
];

const individualKeyProvisioningNote =
    'Apple accepts this individual API key but does not let it manage '
    'devices, certificates, bundle IDs or provisioning profiles, which '
    'signing and installing need. Use a Team key (App Store Connect → Users '
    'and Access → Integrations → Team Keys, role Admin or App Manager) or '
    'sign in with your Apple ID: xcross auth --apple-id=<email>.';

/// `xcross auth` — save credentials for the native (no-Swift) signing
/// pipeline. Supports both App Store Connect API keys and Apple ID/password
/// GrandSlam login.
@internal
final class AuthCommand extends ParsedCommand<AuthArgs, void> {
  AuthCommand({
    required this.log,
    required this.commandPrompt,
    required this.hostServices,
    required this.createHttpClient,
  });
  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateAuthArgsParser(parser);
  @override
  AuthArgs parseOptions(ArgResults results) => _$parseAuthArgsResult(results);

  final http.Client Function() createHttpClient;
  final Log log;
  final CommandPrompt commandPrompt;
  final AppleHostServices hostServices;
  @override
  String get name => 'auth';

  @override
  String get description =>
      'Save Apple credentials or import an Apple Distribution identity for '
      'the native (no-Swift) signing pipeline.';

  @override
  String get invocation =>
      'xcross auth [arguments]\n'
      '       xcross auth --import-distribution <identity.pem>\n'
      '       xcross auth clean';

  @override
  String get usageFooter =>
      '\n"xcross auth clean" signs out: it deletes the saved App Store Connect '
      'key, the Apple ID session and its machine attestation state, and every '
      'certificate, private key, and provisioning profile xcross cached or imported.';

  @override
  Future<void> run() {
    final rest = argResults!.rest;
    if (rest.isNotEmpty) {
      if (rest case ['clean']) return _clean();
      if (rest case ['clear']) {
        throw XcrossError(
          '"xcross auth clear" was renamed to "xcross auth clean".',
        );
      }
      throw XcrossError(
        'Unexpected argument "${rest.first}".\nUsage: $invocation',
      );
    }

    if (options.importDistributionWasParsed ||
        options.distributionKeyWasParsed) {
      return _importDistribution();
    }
    final usesAscKey =
        options.issuerIdWasParsed ||
        options.keyIdWasParsed ||
        options.privateKeyWasParsed;
    return usesAscKey ? _saveAscCredentials() : _appleIdLogin();
  }

  // ------------------------------------------------------------------ clean

  /// Per-user files and directories holding Apple authentication or signing
  /// material, under [configDirectory] (defaults to the xcross config dir).
  ///
  /// Deliberately an explicit list rather than the whole config directory:
  /// unrelated state such as the update-check cache lives there too. `adi`
  /// holds leftover Android ADI libraries from older releases.
  @visibleForTesting
  List<FileSystemEntity> authArtifacts(String configDirectory) {
    final files = hostServices.host.fileSystem;
    final paths = hostServices.host.paths.context;
    return [
      files.file(paths.join(configDirectory, 'appstoreconnect.json')),
      files.file(paths.join(configDirectory, 'grandslam-session.json')),
      files.file(paths.join(configDirectory, 'anisette-state.json')),
      files.file(paths.join(configDirectory, 'local.key')),
      files.directory(paths.join(configDirectory, 'adi')),
      files.directory(paths.join(configDirectory, 'signing')),
    ];
  }

  Future<void> _clean() async {
    final given = _authOptionNames.where(argResults!.wasParsed);
    if (given.isNotEmpty) {
      throw XcrossError(
        'xcross auth clean takes no options (got --${given.first}).',
      );
    }

    final configDirectory = hostServices.configDirectory;
    if (hasDistributionIdentity(configDirectory)) {
      log.logWarn(
        'This also deletes the private key of your Apple Distribution '
        "certificate. The certificate stays valid on Apple's side, but "
        'xcross cannot sign with it again without that key: keep a backup, '
        'or re-import it later with xcross auth --import-distribution.',
      );
    }
    final removed = await deleteAuthArtifacts(configDirectory);
    for (final name in removed) {
      log.logInfo('Removed', name);
    }

    if (removed.isEmpty) {
      log.logDone('Nothing to clean in $configDirectory');
      return;
    }
    log.logDone(
      'Signed out. Run xcross auth to sign in again.',
      configDirectory,
    );
  }

  /// Whether any account under `signing/` holds a distribution private key,
  /// which, unlike a development key, cannot be cheaply re-minted: Apple caps
  /// distribution certificates per team.
  @visibleForTesting
  bool hasDistributionIdentity(String configDirectory) {
    final files = hostServices.host.fileSystem;
    final paths = hostServices.host.paths.context;
    final signing = files.directory(
      SigningSession.signingRoot(configDirectory),
    );
    if (!signing.existsSync()) return false;
    return signing.listSync().whereType<Directory>().any(
      (account) => files
          .file(
            paths.join(
              SigningSession.signingRoot(configDirectory),
              paths.basename(account.path),
              'distribution',
              'identity',
              'key.pem',
            ),
          )
          .existsSync(),
    );
  }

  // ---------------------------------------------------- distribution import

  Future<void> _importDistribution() async {
    final others = _authOptionNames
        .where(
          (name) => name != 'import-distribution' && name != 'distribution-key',
        )
        .where(argResults!.wasParsed)
        .toList();
    if (others.isNotEmpty) {
      throw XcrossError(
        '--import-distribution cannot be combined with --${others.first}.',
      );
    }
    final source = options.importDistribution?.trim();
    if (!_present(source)) {
      throw XcrossError(
        '--distribution-key needs --import-distribution <certificate>.',
      );
    }
    final files = hostServices.host.fileSystem;
    final paths = hostServices.host.paths.context;
    final configPath = AscCredentials.defaultConfigPath(
      hostServices: hostServices,
    );
    if (!files.file(configPath).existsSync()) {
      throw XcrossError(
        'Importing a distribution identity needs the App Store Connect API '
        'key of its team. Save it first with:\n'
        '    xcross auth --issuer-id <id> --key-id <id> '
        '--private-key <path-to-AuthKey_XXXX.p8>',
      );
    }
    final credentials = await AscCredentialsLoader(
      hostServices: hostServices,
    ).load(path: configPath);

    Uint8List readBytes(String path) {
      final file = files.file(paths.absolute(path));
      if (!file.existsSync()) throw XcrossError('No file found at "$path".');
      return file.readAsBytesSync();
    }

    final bytes = readBytes(source!);
    // A `.cer` from developer.apple.com is DER; anything else is PEM text.
    final isPem = latin1.decode(bytes).contains('-----BEGIN');
    final keyPath = options.distributionKey?.trim();
    if (options.distributionKeyWasParsed && !_present(keyPath)) {
      throw XcrossError('--distribution-key requires a file path.');
    }
    final keyPem = _present(keyPath) ? utf8.decode(readBytes(keyPath!)) : null;

    final identityDir = SigningIdentity(
      identityId: credentials.issuerId,
      identityDir: SigningSession.identityDirFor(
        paths.dirname(configPath),
        'appstoreconnect-${credentials.issuerId}',
      ),
    ).distributionIdentityDir;
    final client = AscClient(credentials, httpClient: createHttpClient());
    final ImportedDistributionIdentity imported;
    try {
      imported = await log.logStep(
        'Checking the certificate with App Store Connect',
        () => AscProvisioning(hostServices: hostServices, client: client)
            .importDistributionIdentity(
              identityDir: identityDir,
              pem: isPem ? utf8.decode(bytes) : null,
              certificateDer: isPem ? null : bytes,
              privateKeyPem: keyPem,
              lookupClient: client,
            ),
      );
    } on AppleError catch (error) {
      throw XcrossError('Could not import the distribution identity: $error');
    } finally {
      client.close();
    }
    log.logInfo('Identity', imported.commonName);
    log.logInfo('Serial', imported.serialNumber);
    log.logInfo(
      'Expires',
      imported.expirationDate.toIso8601String().split('T').first,
    );
    log.logDone('Distribution identity saved to $identityDir');
  }

  /// Deletes every [authArtifacts] entry that exists under [configDirectory],
  /// returning the names removed, relative to it.
  @visibleForTesting
  Future<List<String>> deleteAuthArtifacts(String configDirectory) async {
    final removed = <String>[];
    for (final (index, artifact) in authArtifacts(configDirectory).indexed) {
      if (!artifact.existsSync()) continue;
      // Directories hold minted certificates and their private keys, so the
      // delete has to be recursive to leave nothing behind.
      await artifact.delete(recursive: true);
      removed.add(
        const [
          'appstoreconnect.json',
          'grandslam-session.json',
          'anisette-state.json',
          'local.key',
          'adi',
          'signing',
        ][index],
      );
    }
    return removed;
  }

  // ---------------------------------------------------------------- ASC key

  Future<void> _saveAscCredentials() async {
    if (options.appleIdWasParsed) {
      throw XcrossError(
        'Use either App Store Connect API key flags or --apple-id, not both.',
      );
    }
    final issuerId = options.issuerId;
    final keyId = options.keyId;
    final privateKeyPath = options.privateKey;
    if (![keyId, privateKeyPath].every(_present) ||
        (options.issuerIdWasParsed && !_present(issuerId))) {
      throw XcrossError(
        'Provide --key-id and --private-key (plus --issuer-id for a team '
        'key; leave it out for an individual key), or none of them to use '
        'Apple ID login.',
      );
    }
    for (final (name, parsed) in [
      ('--anisette-url', options.anisetteUrlWasParsed),
    ]) {
      if (parsed) {
        throw XcrossError('$name only applies to Apple ID login.');
      }
    }
    final logicalKeyPath = hostServices.host.paths.context.absolute(
      privateKeyPath!,
    );
    final keyFile = hostServices.host.fileSystem.file(logicalKeyPath);
    if (!keyFile.existsSync()) {
      throw XcrossError('No file found at "$privateKeyPath".');
    }

    final configPath = AscCredentials.defaultConfigPath(
      hostServices: hostServices,
    );
    var credentials = AscCredentials(
      issuerId: _present(issuerId) ? issuerId! : '',
      keyId: keyId!,
      privateKeyPath: logicalKeyPath,
      hostServices: hostServices,
      keyType: _present(issuerId) ? AscKeyType.team : AscKeyType.individual,
    );
    credentials = await _detectKeyType(credentials);
    await credentials.save(path: configPath);
    // Authentication mode is explicit: a newly saved ASC key should not be
    // silently shadowed by an older still-unexpired Apple ID session.
    await GrandSlamSessionStore(hostServices: hostServices).clear();

    log.logDone('App Store Connect credentials saved to $configPath');
  }

  Future<bool?> _accepted(AscCredentials credentials) async {
    AscClient? client;
    try {
      client = AscClient(credentials, httpClient: createHttpClient());
      await client.checkAccess();
      return true;
    } on Object catch (error) {
      return '$error'.contains('HTTP 401') ? false : null;
    } finally {
      client?.close();
    }
  }

  Future<AscCredentials> _detectKeyType(AscCredentials credentials) async {
    var result = credentials;
    if (credentials.keyType == AscKeyType.team &&
        await _accepted(credentials) == false) {
      final individual = AscCredentials(
        hostServices: hostServices,
        issuerId: '',
        keyId: credentials.keyId,
        privateKeyPath: credentials.privateKeyPath,
        keyType: AscKeyType.individual,
      );
      if (await _accepted(individual) == true) {
        log.logInfo(
          'Key type',
          'individual API key (the Issuer ID is not needed)',
        );
        result = individual;
      }
    }
    if (result.keyType == AscKeyType.individual) {
      AscClient? client;
      try {
        client = AscClient(result, httpClient: createHttpClient());
        await client.listDevices();
      } on Object catch (error) {
        final text = '$error';
        if (text.contains('HTTP 401') || text.contains('HTTP 403')) {
          log.logWarn(individualKeyProvisioningNote);
        }
      } finally {
        client?.close();
      }
    }
    return result;
  }

  // --------------------------------------------------------------- Apple ID

  Future<void> _appleIdLogin() async {
    final appleId = options.appleId?.trim();
    if (options.appleIdWasParsed && !_present(appleId)) {
      throw XcrossError('--apple-id requires a non-empty email address.');
    }

    final anisetteUrl = resolveOmnisetteUrl();
    commandPrompt.write(
      'Heads up:\n'
      '  Anisette data comes from the remote Omnisette server at\n'
      '  $anisetteUrl — a third party you must trust with your\n'
      '  device identity (self-host an omnisette-server to avoid\n'
      '  this). Your credentials are only ever sent to Apple.\n'
      '  Consider using a secondary Apple ID since this is a\n'
      '  private API.\n',
    );

    // Credentials before any await: keeps interactive stdin simple on Windows.
    final (:username, :password) = _readAppleIdCredentials(appleId);

    final AnisetteProvider anisette = OmnisetteAnisetteProvider(
      baseUrl: anisetteUrl,
      httpClient: createHttpClient(),
      hostServices: hostServices,
    );
    GrandSlamClient? loginClient;
    GrandSlamAppTokenExchange? tokenExchange;
    try {
      final endpoints = await log.logStep(
        'Resolving GrandSlam endpoints',
        anisette.resolveGrandSlamEndpoints,
      );
      loginClient = GrandSlamClient(
        httpClient: createHttpClient(),
        endpoints: endpoints,
        fetchAnisetteHeaders: anisette.fetchAnisetteHeaders,
      );
      final loginData = await log.logStep(
        'Signing in with Apple ID',
        () => loginClient!.login(
          username: username,
          password: password,
          fetchTwoFactorCode: _promptTwoFactorCode,
        ),
      );
      tokenExchange = GrandSlamAppTokenExchange(
        httpClient: createHttpClient(),
        endpoints: endpoints,
        fetchAnisetteHeaders: anisette.fetchAnisetteHeaders,
      );
      final token = await log.logStep(
        'Fetching Developer Services session',
        () => tokenExchange!.exchange(loginData),
      );
      final team = await _selectActiveTeam(token, anisette);
      await _saveAppleIdSession(
        username: username,
        token: token,
        team: team,
        anisetteUrl: anisetteUrl,
      );
    } on XcrossError {
      rethrow;
    } on Object catch (e, st) {
      final message = appleIdLoginFailureMessage(e, anisetteUrl: anisetteUrl);
      log.logError(message);
      log.logTrace('$st');
      throw XcrossError(message);
    } finally {
      tokenExchange?.close();
      loginClient?.close();
      anisette.close();
    }
  }

  /// User-facing wrap of a failed Apple ID login, suggesting another
  /// Omnisette server when the current one looks unreachable.
  @visibleForTesting
  static String appleIdLoginFailureMessage(
    Object error, {
    required String anisetteUrl,
  }) {
    const docs = 'https://xcross.sh/docs/authentication/#remote-anisette';
    final base = 'Apple ID login failed: $error';
    final hasConnectivityFailure =
        SigningServiceUnavailable.isConnectivityFailure(error);
    if (hasConnectivityFailure) {
      return '$base\n'
          'That Omnisette server looks unreachable. Try another from $docs '
          'with --anisette-url (or $kAnisetteUrlEnvVar).';
    }
    return base;
  }

  /// The Omnisette server URL to sign in through. Defaults to
  /// [kDefaultOmnisetteUrl]. `--anisette-url` wins over
  /// `XCROSS_ANISETTE_URL`.
  @visibleForTesting
  String resolveOmnisetteUrl({String? environmentValue}) => omnisetteUrlChoice(
    flagValue: options.anisetteUrl,
    flagParsed: options.anisetteUrlWasParsed,
    environmentValue: environmentValue ?? _anisetteUrlEnvironmentValue(),
  );

  /// Pure form of [resolveOmnisetteUrl] over the raw inputs, so the choice
  /// logic is testable without a parsed command line.
  @visibleForTesting
  static String omnisetteUrlChoice({
    required String? flagValue,
    required bool flagParsed,
    String? environmentValue,
  }) {
    final fromFlag = flagValue?.trim();
    if (flagParsed && !_present(fromFlag)) {
      throw XcrossError('--anisette-url requires a non-empty URL.');
    }
    final fromEnvironment = environmentValue?.trim();
    final url = _present(fromFlag)
        ? fromFlag!
        : (_present(fromEnvironment) ? fromEnvironment! : kDefaultOmnisetteUrl);
    final parsed = Uri.tryParse(url);
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      throw XcrossError(
        '--anisette-url must be the http(s) URL of an omnisette-server '
        '(got "$url").',
      );
    }
    return url;
  }

  String? _anisetteUrlEnvironmentValue() =>
      hostServices.host.environment.values[kAnisetteUrlEnvVar];

  Future<void> _saveAppleIdSession({
    required String username,
    required DeveloperServicesLoginToken token,
    required DeveloperServicesTeam team,
    required String anisetteUrl,
  }) async {
    final store = GrandSlamSessionStore(hostServices: hostServices);
    await store.save(
      GrandSlamSession(
        username: username,
        token: token,
        teamId: team.id,
        anisetteProvider: kOmnisetteProviderId,
        anisetteUrl: anisetteUrl,
      ),
    );
    log.logDone('Signed in as $username. Session saved to ${store.path}');
  }

  ({String username, String password}) _readAppleIdCredentials(
    String? appleId,
  ) {
    final username = _present(appleId)
        ? appleId!
        : _readRequiredLine('Apple ID: ');
    final givenPassword = options.password;
    final password = _present(givenPassword)
        ? givenPassword
        : _readHiddenLine('Password: ', valueName: 'password');
    if (password == null || password.isEmpty) {
      throw XcrossError('No password entered.');
    }
    return (username: username, password: password);
  }

  Future<DeveloperServicesTeam> _selectActiveTeam(
    DeveloperServicesLoginToken token,
    AnisetteProvider anisette,
  ) async {
    final httpClient = createHttpClient();
    final List<DeveloperServicesTeam> teams;
    try {
      teams = await log.logStep(
        'Fetching Developer Services teams',
        () => DeveloperServicesTeamDiscoveryClient(
          fetchAnisetteHeaders: anisette.fetchAnisetteHeaders,
          httpClient: httpClient,
        ).listTeams(localeName: hostServices.localeName, token: token),
      );
    } finally {
      httpClient.close();
    }

    final active = teams
        .where((team) => team.status.toLowerCase() == 'active')
        .toList();
    return switch (active) {
      [] => throw XcrossError(
        'No active Developer Services teams are available.',
      ),
      [final only] => only,
      _ => _promptForTeam(active),
    };
  }

  DeveloperServicesTeam _promptForTeam(List<DeveloperServicesTeam> teams) {
    commandPrompt.write('Multiple teams available. Choose one:\n');
    for (var i = 0; i < teams.length; i++) {
      commandPrompt.write('  [${i + 1}] ${teams[i].name} (${teams[i].id})\n');
    }
    while (true) {
      final raw = commandPrompt
          .readLine('Choice (1-${teams.length}): ')
          ?.trim();
      if (raw == null) {
        throw XcrossError('No team selection made (stdin closed).');
      }
      final choice = int.tryParse(raw);
      if (choice != null && choice >= 1 && choice <= teams.length) {
        return teams[choice - 1];
      }
      commandPrompt.write(
        'Invalid choice "$raw". Enter a number 1-${teams.length}.\n',
      );
    }
  }

  Future<String?> _promptTwoFactorCode(GrandSlamTwoFactorMode mode) async {
    log.stopStep();
    return _readRequiredLine(switch (mode) {
      GrandSlamTwoFactorMode.sms =>
        'Enter the verification code sent via SMS: ',
      GrandSlamTwoFactorMode.trustedDevice =>
        'Enter the verification code sent to your trusted device: ',
      GrandSlamTwoFactorMode.unspecified => 'Enter the verification code: ',
    });
  }

  String _readRequiredLine(String label) {
    final value = commandPrompt.readLine(label)?.trim();
    if (!_present(value)) throw XcrossError('No value entered for $label');
    return value!;
  }

  String? _readHiddenLine(String label, {required String valueName}) =>
      commandPrompt.readSecret(label, valueName: valueName);

  static bool _present(String? value) => value != null && value.isNotEmpty;
}
