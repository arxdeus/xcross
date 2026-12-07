// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/setup/setup_result.dart';
import 'package:xcross/src/shared/setup/setup_script_host.dart';

@internal
typedef SetupScriptDownload = Future<List<int>> Function(Uri uri);
@internal
typedef SetupScriptExecute =
    Future<void> Function(
      String executable,
      List<String> arguments,
      Map<String, String> environment,
    );

/// What the user is shown before a setup script runs.
@internal
typedef SetupScriptApproval = ({
  String name,
  String source,
  String path,
  String sha256,
  List<String> command,
});

@internal
final class SetupScriptManager {
  SetupScriptManager({
    required this.host,
    required this.createHttpClient,
    required ProcessRunner runner,
    required SetupScriptHost policy,
    this.source,
    this.interpreter,
    this.kind = 'setup script',
    SetupScriptDownload? download,
    SetupScriptExecute? execute,
  }) : _policy = policy,
       _log = runner.log,
       _download =
           download ?? ((uri) => _downloadBytes(uri, createHttpClient, kind)),
       _execute =
           execute ??
           ((executable, arguments, environment) => runner.runChecked(
             executable,
             arguments,
             environment: environment,
             // The script talks to the user (progress, sudo, UAC, its own
             // confirmation prompts), so it gets the terminal directly.
             inheritStdio: true,
             label: 'setup script',
           ));
  static const _downloadTimeout = Duration(seconds: 30);
  static const _maxDownloadBytes = 4 << 20;
  static const _maxRedirects = 5;
  static const _redirectStatuses = {301, 302, 303, 307, 308};
  static const _maxResultBytes = 64 << 10;
  static final _contentHashPattern = RegExp(r'^[0-9a-f]{64}$');

  final PlatformHostInterface host;
  final http.Client Function() createHttpClient;
  final String? source;

  /// Command and arguments the script path is appended to; derived from the
  /// script's extension when null.
  final List<String>? interpreter;

  /// Default interpreters by script extension.
  static const defaultInterpreters = {
    '.sh': ['/bin/sh'],
    // Client Windows defaults to the Restricted execution policy, which
    // refuses every -File script; the user has already approved this one.
    '.ps1': ['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File'],
  };

  /// What [source] is, for messages (`setup script`, `setup manifest`).
  final String kind;
  final SetupScriptHost _policy;
  final Log _log;
  final SetupScriptDownload _download;
  final SetupScriptExecute _execute;

  bool get isRemote => source != null && _remoteUri(source!) != null;

  Future<File?> resolve() async {
    final configuredSource = source;
    if (configuredSource == null) return null;

    final uri = _remoteUri(configuredSource);
    if (uri == null) return host.fileSystem.file(configuredSource);

    final cached = _cachedScript(uri);
    if (cached != null) return cached;
    final refreshed = await refresh();
    return refreshed;
  }

  /// The local file for [source]; with [refreshFirst], fresh content when
  /// the network allows, else the last cached copy.
  Future<File?> fetch({bool refreshFirst = false}) =>
      refreshFirst ? _refreshOrCached() : resolve();

  Future<File?> refresh() async {
    final configuredSource = source;
    if (configuredSource == null) return null;

    final uri = _remoteUri(configuredSource);
    if (uri == null) return host.fileSystem.file(configuredSource);

    final contents = await _download(uri);
    if (contents.isEmpty) {
      throw XcrossError('${_capitalized(kind)} is empty: $uri');
    }

    final contentHash = sha256.convert(contents).toString();
    final cachedScript = _cachedFile(contentHash, uri);
    cachedScript.parent.createSync(recursive: true);
    if (!_hasDigest(cachedScript, contentHash)) {
      _writeBytesAtomically(cachedScript, contents);
    }
    _writeStringAtomically(_cachePointer(uri), contentHash);
    return cachedScript;
  }

  /// Runs the script after [approve] accepts it. Returns null, without
  /// running anything, when no script is configured or [approve] declines;
  /// otherwise what the script reported through `XCROSS_SETUP_RESULT`.
  ///
  /// [assumeYes] is forwarded as `XCROSS_SETUP_ASSUME_YES=1` so the script
  /// can skip its own per-installer prompts too.
  Future<SetupResult?> run({
    required bool Function(SetupScriptApproval script) approve,
    bool assumeYes = false,
    bool refreshFirst = false,
  }) async {
    final script = await fetch(refreshFirst: refreshFirst);
    if (script == null) return null;
    if (!script.existsSync()) {
      throw XcrossError('${_capitalized(kind)} does not exist: ${script.path}');
    }

    final source = this.source!;
    final uri = _remoteUri(source);
    final command = _command(uri?.path ?? source);
    final approved = approve((
      name: host.paths.context.basename(uri?.path ?? source),
      source: uri == null ? source : _displayUri(uri),
      path: script.path,
      sha256: sha256.convert(script.readAsBytesSync()).toString(),
      command: [...command, script.path],
    ));
    if (!approved) return null;

    final executable = await _policy.locate(command.first);
    final resultDirectory = host.fileSystem
        .directory(host.paths.temporaryRoot)
        .createTempSync('xcross-setup-');
    try {
      final resultFile = host.fileSystem.file(
        host.paths.context.join(resultDirectory.path, 'result'),
      )..writeAsStringSync('');
      await _execute(
        executable,
        [...command.skip(1), script.path],
        {
          if (assumeYes) 'XCROSS_SETUP_ASSUME_YES': '1',
          SetupResult.environmentVariable: resultFile.path,
        },
      );
      if (resultFile.existsSync() &&
          resultFile.lengthSync() > _maxResultBytes) {
        throw XcrossError('Setup result file is too large; ignoring it.');
      }
      return SetupResult.parse(
        resultFile.existsSync() ? resultFile.readAsStringSync() : '',
        onUnknown: (line) => _log.logTrace('Ignoring setup result line: $line'),
      );
    } finally {
      try {
        resultDirectory.deleteSync(recursive: true);
      } on FileSystemException {
        _log.logTrace('Could not remove ${resultDirectory.path}');
      }
    }
  }

  List<String> _command(String path) {
    if (interpreter case final command? when command.isNotEmpty) {
      return command;
    }
    final extension = p.extension(path.replaceAll(r'\', '/')).toLowerCase();
    return defaultInterpreters[extension] ??
        (throw XcrossError(
          'No default interpreter for ${_capitalized(kind)} $path; '
          'set `interpreter` in the setup manager manifest.',
        ));
  }

  /// Fresh content when the network allows, else the last cached copy.
  Future<File?> _refreshOrCached() async {
    try {
      return await refresh();
    } on XcrossError {
      final uri = source == null ? null : _remoteUri(source!);
      final cached = uri == null ? null : _cachedScript(uri);
      if (cached == null) rethrow;
      return cached;
    }
  }

  File? _cachedScript(Uri uri) {
    final pointer = _cachePointer(uri);
    if (!pointer.existsSync()) return null;

    try {
      final contentHash = pointer.readAsStringSync().trim();
      if (!_contentHashPattern.hasMatch(contentHash)) return null;

      final script = _cachedFile(contentHash, uri);
      return _hasDigest(script, contentHash) ? script : null;
    } on FileSystemException {
      return null;
    }
  }

  File _cachedFile(String contentHash, Uri uri) {
    final extension = p.url.extension(uri.path);
    return _policy.cachedFile(
      contentHash,
      extension: extension.length > 1 ? extension.substring(1) : null,
    );
  }

  static String _capitalized(String value) =>
      value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);

  bool _hasDigest(File file, String expected) {
    if (!file.existsSync()) return false;
    try {
      return sha256.convert(file.readAsBytesSync()).toString() == expected;
    } on FileSystemException {
      return false;
    }
  }

  void _writeBytesAtomically(File destination, List<int> contents) {
    final temporary = _temporaryFile(destination);
    try {
      temporary.writeAsBytesSync(contents, flush: true);
      _policy.replace(temporary, destination);
    } finally {
      _deleteTemporaryFile(temporary);
    }
  }

  void _writeStringAtomically(File destination, String contents) {
    final temporary = _temporaryFile(destination);
    try {
      temporary.writeAsStringSync(contents, flush: true);
      _policy.replace(temporary, destination);
    } finally {
      _deleteTemporaryFile(temporary);
    }
  }

  void _deleteTemporaryFile(File temporary) {
    try {
      if (temporary.existsSync()) temporary.deleteSync();
    } on FileSystemException {
      return;
    }
  }

  File _temporaryFile(File destination) => host.fileSystem.file(
    '${destination.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
  );

  File _cachePointer(Uri uri) => _policy.cachePointer(
    sha256.convert(utf8.encode(uri.toString())).toString(),
  );

  static Uri? _remoteUri(String value) =>
      XcrossConfig.remoteSetupScriptUri(value);

  static Future<List<int>> _downloadBytes(
    Uri uri,
    http.Client Function() createClient,
    String kind,
  ) async {
    http.Client? client;
    try {
      client = createClient();
      var current = uri;
      var response = await _sendWithoutRedirect(client, current);
      for (
        var hops = 0;
        _redirectStatuses.contains(response.statusCode);
        hops++
      ) {
        final location = response.headers['location'];
        final next = location == null
            ? null
            : _remoteUri(current.resolve(location).toString());
        if (next == null || hops >= _maxRedirects) {
          throw XcrossError(
            'Failed to download $kind: refusing redirect from '
            '${_displayUri(current)}'
            '${location == null ? '' : ' to $location'}',
          );
        }
        await response.stream.drain<void>();
        current = next;
        response = await _sendWithoutRedirect(client, current);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw XcrossError(
          'Failed to download $kind: '
          'HTTP ${response.statusCode}',
        );
      }
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(_downloadTimeout)) {
        bytes.addAll(chunk);
        if (bytes.length > _maxDownloadBytes) {
          throw XcrossError(
            'Failed to download $kind: larger than '
            '${_maxDownloadBytes >> 20} MiB (${_displayUri(uri)})',
          );
        }
      }
      return bytes;
    } on XcrossError {
      rethrow;
    } on TimeoutException {
      throw XcrossError(
        'Failed to download $kind: '
        'request timed out after ${_downloadTimeout.inSeconds} seconds '
        '(${_displayUri(uri)})',
      );
    } on Exception catch (error) {
      throw XcrossError(
        'Failed to download $kind from '
        '${_displayUri(uri)}: $error',
      );
    } finally {
      client?.close();
    }
  }

  static Future<http.StreamedResponse> _sendWithoutRedirect(
    http.Client client,
    Uri uri,
  ) => client
      .send(http.Request('GET', uri)..followRedirects = false)
      .timeout(_downloadTimeout);

  static String _displayUri(Uri uri) {
    final sanitized = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    );
    return sanitized.toString();
  }
}
