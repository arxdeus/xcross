// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_build_upload.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_session_store.dart';
import 'package:archive/archive_io.dart';
import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';

part 'upload_command.g.dart';

/// Options for `xcross upload`.
@internal
@CliOptions()
final class UploadArgs {
  @CliOption(
    help:
        'App Store Connect app id (the number in the app URL). Looked up '
        'from the bundle id when omitted.',
  )
  late String? appId;

  @CliOption(
    defaultsTo: true,
    help:
        'Wait until App Store Connect finishes processing the upload and '
        'report its verdict.',
  )
  late bool wait;

  @CliOption(
    defaultsTo: 30,
    valueHelp: 'minutes',
    help: 'How long --wait waits for upload processing before giving up.',
  )
  late int timeout;

  @CliOption(
    negatable: false,
    help: 'Check the .ipa and look up the app, but do not upload anything.',
  )
  late bool dryRun;
}

/// What `xcross upload` learned from the `.ipa` before talking to Apple.
@internal
@immutable
final class IpaUploadInfo {
  const IpaUploadInfo({
    required this.appName,
    required this.bundleId,
    required this.version,
    required this.buildNumber,
    required this.warnings,
    required this.notes,
  });

  final String appName;
  final String bundleId;
  final String version;
  final String buildNumber;

  /// Problems TestFlight is known to reject, reported before the upload so
  /// they do not cost a 10 minute processing round trip.
  final List<String> warnings;

  /// Informational lines, such as the export compliance hint.
  final List<String> notes;
}

typedef UploaderFactory =
    AscBuildUploader Function(AscCredentials credentials, http.Client client);

/// `xcross upload <ipa>`: sends a signed `.ipa` to App Store Connect
/// (TestFlight) through Apple's Build Uploads API with the API key saved by
/// `xcross auth`, so no Xcode, altool or Transporter is needed on any host.
@internal
final class UploadCommand extends ParsedCommand<UploadArgs, void> {
  UploadCommand({
    required this.log,
    required this.hostServices,
    required this.createHttpClient,
    this.credentialsPath,
    UploaderFactory? createUploader,
  }) : createUploader =
           createUploader ??
           ((credentials, client) =>
               AscBuildUploader(credentials, httpClient: client));

  final Log log;
  final AppleHostServices hostServices;
  final http.Client Function() createHttpClient;

  /// Overrides the default `appstoreconnect.json` location (tests).
  final String? credentialsPath;
  final UploaderFactory createUploader;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateUploadArgsParser(parser);

  @override
  UploadArgs parseOptions(ArgResults results) =>
      _$parseUploadArgsResult(results);

  @override
  String get name => 'upload';

  @override
  String get description =>
      'Upload a signed .ipa to App Store Connect (TestFlight) with the API '
      'key saved by "xcross auth".';

  @override
  String get invocation => 'xcross upload <path/to/App.ipa> [arguments]';

  @override
  Future<void> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      usageException(
        rest.isEmpty
            ? 'Missing the .ipa path.'
            : 'Expected exactly one .ipa path, got ${rest.length}.',
      );
    }
    final options = this.options;
    if (options.timeout <= 0) {
      usageException('--timeout must be a positive number of minutes.');
    }
    final appIdOption = options.appId?.trim();
    if (options.appId != null &&
        (appIdOption!.isEmpty ||
            !RegExp(r'^[A-Za-z0-9]+$').hasMatch(appIdOption))) {
      usageException(
        '--app-id must be the numeric App Store Connect app id, got '
        '"${options.appId}".',
      );
    }
    final ipa = hostServices.host.fileSystem.file(rest.single);
    if (!ipa.existsSync()) {
      throw XcrossError(
        hostServices.host.fileSystem.directory(rest.single).existsSync()
            ? '${ipa.path} is a directory; pass the .ipa file.'
            : 'No such file: ${ipa.path}',
      );
    }

    final info = inspectIpa(ipa.path);
    log.logInfo('App', '${info.appName} (${info.bundleId})');
    log.logInfo('Version', '${info.version} (${info.buildNumber})');
    for (final warning in info.warnings) {
      log.logWarn(warning);
    }
    for (final note in info.notes) {
      log.logInfo(note);
    }

    final credentials = await _loadCredentials();
    final client = createHttpClient();
    try {
      final uploader = createUploader(credentials, client);
      final appId =
          appIdOption ??
          await log.logStep(
            'Looking up ${info.bundleId} in App Store Connect',
            () => uploader.findAppId(info.bundleId),
          );
      if (appId == null) {
        throw XcrossError(
          'App Store Connect has no app with the bundle id ${info.bundleId}. '
          'The API cannot create app records: add it under Apps > New App '
          'at https://appstoreconnect.apple.com, or pass --app-id.',
        );
      }
      if (options.dryRun) {
        log.logDone(
          'Dry run: would upload ${info.version} (${info.buildNumber}) '
          'to app $appId',
          ipa.path,
        );
        return;
      }

      Step? step;
      final AscBuildUploadResult result;
      try {
        result = await uploader.upload(
          ipa: ipa,
          appId: appId,
          version: info.version,
          buildNumber: info.buildNumber,
          wait: options.wait,
          timeout: Duration(minutes: options.timeout),
          onEvent: (event) {
            switch (event) {
              case AscBuildUploadCreated(:final uploadId):
                log.logInfo('Upload id', uploadId);
                step = log.beginStep(
                  'Uploading ${hostServices.host.paths.context.basename(ipa.path)}',
                );
              case AscBuildUploadPartSent(:final completed, :final total):
                step?.log('part $completed/$total sent');
              case AscBuildUploadCommitted():
                step?.done();
                step = options.wait
                    ? log.beginStep(
                        'Waiting for App Store Connect upload processing',
                      )
                    : null;
              case AscBuildUploadPolled(:final state):
                step?.log(state);
            }
          },
        );
        step?.done();
      } on Object {
        step?.fail();
        rethrow;
      }

      for (final warning in result.warnings) {
        log.logWarn('App Store Connect: $warning');
      }
      for (final note in result.infos) {
        log.logInfo('App Store Connect: $note');
      }
      log.logDone(
        options.wait
            ? 'Build ${info.version} (${info.buildNumber}) upload complete'
            : 'Build ${info.version} (${info.buildNumber}) uploaded, '
                  'App Store Connect upload state: ${result.state}',
        'upload ${result.uploadId}',
      );
      log.logInfo(
        'TestFlight (build processing and availability are separate)',
        'https://appstoreconnect.apple.com/apps/$appId/testflight/ios',
      );
    } on AscBuildUploadFailed catch (error) {
      for (final warning in error.warnings) {
        log.logWarn('App Store Connect: $warning');
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  Future<AscCredentials> _loadCredentials() async {
    final path =
        credentialsPath ??
        AscCredentials.defaultConfigPath(hostServices: hostServices);
    if (!hostServices.host.fileSystem.file(path).existsSync()) {
      var hasAppleId = false;
      try {
        hasAppleId =
            await GrandSlamSessionStore(hostServices: hostServices).load() !=
            null;
      } on Object {
        // An unreadable session is still not an API key.
      }
      throw XcrossError(
        hasAppleId
            ? 'Uploading needs an App Store Connect API key, but only an '
                  'Apple ID session is saved. Create a key with the App '
                  'Manager role in App Store Connect (Users and Access > '
                  'Integrations) and run: xcross auth --issuer-id <id> '
                  '--key-id <id> --private-key AuthKey_<id>.p8'
            : 'No App Store Connect API key is saved. Run: xcross auth '
                  '--issuer-id <id> --key-id <id> --private-key '
                  'AuthKey_<id>.p8',
      );
    }
    final credentials = await AscCredentialsLoader(
      hostServices: hostServices,
    ).load(path: path);
    return credentials;
  }

  /// Reads the bundle metadata and signing facts out of the `.ipa` without
  /// extracting it, so only `Info.plist` and `embedded.mobileprovision` are
  /// decompressed.
  @visibleForTesting
  static IpaUploadInfo inspectIpa(String path) {
    final input = InputFileStream(path);
    try {
      final Archive archive;
      try {
        archive = ZipDecoder().decodeStream(input);
      } on Object catch (error) {
        throw XcrossError('$path is not a valid .ipa (zip) file: $error');
      }
      final apps = <String>{
        for (final entry in archive)
          if (RegExp(r'^Payload/([^/]+\.app)/').firstMatch(entry.name)
              case final match?)
            match.group(1)!,
      };
      if (apps.length != 1) {
        throw XcrossError(
          apps.isEmpty
              ? '$path has no Payload/*.app: it is not an iOS app archive.'
              : '$path contains ${apps.length} apps in Payload/ '
                    '(${apps.join(', ')}); App Store Connect needs exactly one.',
        );
      }
      final app = apps.single;
      Uint8List? read(String name) =>
          archive.findFile('Payload/$app/$name')?.readBytes();

      final plistBytes = read('Info.plist');
      if (plistBytes == null) {
        throw XcrossError('Payload/$app has no Info.plist.');
      }
      final plist = _parsePlist(plistBytes, 'Payload/$app/Info.plist');
      String required(String key) => switch (plist[key]) {
        final String value when value.isNotEmpty => value,
        _ => throw XcrossError('Payload/$app/Info.plist has no $key.'),
      };
      final bundleId = required('CFBundleIdentifier');
      final version = required('CFBundleShortVersionString');
      final buildNumber = required('CFBundleVersion');

      final warnings = <String>[];
      final profileBytes = read('embedded.mobileprovision');
      if (profileBytes == null) {
        throw XcrossError(
          'Payload/$app has no embedded.mobileprovision: the app is not '
          'signed for distribution. Sign it with an App Store profile first.',
        );
      }
      warnings.addAll(_profileWarnings(profileBytes, bundleId));

      return IpaUploadInfo(
        appName: app,
        bundleId: bundleId,
        version: version,
        buildNumber: buildNumber,
        warnings: warnings,
        notes: [
          if (!plist.containsKey('ITSAppUsesNonExemptEncryption'))
            _exportComplianceNote,
        ],
      );
    } finally {
      input.closeSync();
    }
  }

  static const _exportComplianceNote =
      'Info.plist has no ITSAppUsesNonExemptEncryption, so TestFlight '
      'will ask about export compliance before testers can install. '
      'Set it to NO if the app only uses exempt encryption.';

  static Map<String, Object?> _parsePlist(Uint8List bytes, String name) {
    try {
      final Object parsed;
      if (bytes.length >= 6 && ascii.decode(bytes.sublist(0, 6)) == 'bplist') {
        parsed = PropertyListSerialization.propertyListWithData(
          ByteData.sublistView(bytes),
        );
      } else {
        parsed = PropertyListSerialization.propertyListWithString(
          utf8.decode(bytes),
        );
      }
      if (parsed is Map) return parsed.cast<String, Object?>();
    } on Object {
      // Reported below.
    }
    throw XcrossError('$name is not a valid property list.');
  }

  /// TestFlight only accepts App Store distribution profiles: no device
  /// list, not "all devices" (enterprise), and no `get-task-allow`.
  static List<String> _profileWarnings(Uint8List bytes, String bundleId) {
    // The profile is a CMS envelope around an XML plist; the plist is stored
    // verbatim, so slicing it out avoids a full DER parse.
    final text = latin1.decode(bytes);
    final start = text.indexOf('<?xml');
    final end = text.indexOf('</plist>');
    if (start < 0 || end < start) {
      return ['embedded.mobileprovision could not be read; skipping checks.'];
    }
    final Map<String, Object?> profile;
    try {
      profile = _parsePlist(
        Uint8List.fromList(latin1.encode(text.substring(start, end + 8))),
        'embedded.mobileprovision',
      );
    } on XcrossError {
      return ['embedded.mobileprovision could not be read; skipping checks.'];
    }
    final entitlements =
        (profile['Entitlements'] as Map?)?.cast<String, Object?>() ?? const {};
    final name = profile['Name'] ?? 'embedded profile';
    final development =
        'The app is signed with "$name", a development or ad-hoc profile '
        '(it lists devices). TestFlight rejects it: sign with an App '
        'Store distribution profile.';
    final enterprise =
        'The app is signed with "$name", an enterprise profile. App Store '
        'Connect rejects it: sign with an App Store distribution profile.';
    final debuggable =
        'The profile "$name" allows get-task-allow (a debug build). '
        'TestFlight rejects it.';
    return [
      if (profile.containsKey('ProvisionedDevices')) development,
      if (profile['ProvisionsAllDevices'] == true) enterprise,
      if (entitlements['get-task-allow'] == true) debuggable,
      if (entitlements['application-identifier'] case final String appId
          when !_matchesBundle(appId, bundleId))
        'The profile "$name" is for $appId, not $bundleId.',
    ];
  }

  static bool _matchesBundle(String applicationIdentifier, String bundleId) {
    final dot = applicationIdentifier.indexOf('.');
    final pattern = dot < 0
        ? applicationIdentifier
        : applicationIdentifier.substring(dot + 1);
    if (pattern.endsWith('*')) {
      return bundleId.startsWith(pattern.substring(0, pattern.length - 1));
    }
    return pattern == bundleId;
  }
}
