// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/src/shared/appstoreconnect/asc_jwt.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

/// Progress reported by [AscBuildUploader.upload], so the CLI can print
/// something during a transfer that may take minutes.
sealed class AscBuildUploadEvent {
  const AscBuildUploadEvent();
}

/// The build upload record exists; its id is what App Store Connect support
/// and the API know the attempt by.
final class AscBuildUploadCreated extends AscBuildUploadEvent {
  const AscBuildUploadCreated(this.uploadId);
  final String uploadId;
}

final class AscBuildUploadPartSent extends AscBuildUploadEvent {
  const AscBuildUploadPartSent({
    required this.completed,
    required this.total,
    this.bytesSent = 0,
    this.totalBytes = 0,
  });
  final int completed;
  final int total;
  final int bytesSent;
  final int totalBytes;
}

/// The file was committed (`uploaded: true`); Apple now processes it.
final class AscBuildUploadCommitted extends AscBuildUploadEvent {
  const AscBuildUploadCommitted();
}

/// One status poll while waiting, with App Store Connect's own state name.
final class AscBuildUploadPolled extends AscBuildUploadEvent {
  const AscBuildUploadPolled(this.state);
  final String state;
}

/// Outcome of an upload. [state] is `COMPLETE` when Apple accepted the build
/// upload after waiting, otherwise whatever Apple reported last.
/// This is not the related build's processingState or TestFlight readiness.
@immutable
final class AscBuildUploadResult {
  const AscBuildUploadResult({
    required this.uploadId,
    required this.state,
    this.warnings = const [],
    this.infos = const [],
  });

  final String uploadId;
  final String state;
  final List<String> warnings;
  final List<String> infos;
}

/// Apple rejected the build upload.
final class AscBuildUploadFailed extends AppleError {
  AscBuildUploadFailed({
    required this.uploadId,
    required this.errors,
    this.warnings = const [],
  }) : super(
         'App Store Connect rejected the build (upload $uploadId):\n'
         '${(errors.isEmpty ? ['no details were provided'] : errors).map((e) => '- $e').join('\n')}',
       );

  final String uploadId;
  final List<String> errors;
  final List<String> warnings;
}

/// Processing did not finish within the timeout. The build may still
/// complete later, so the message says where to look rather than claiming a
/// failure.
final class AscBuildUploadTimedOut extends AppleError {
  const AscBuildUploadTimedOut({required this.uploadId, required this.state})
    : super(
        'Timed out waiting for App Store Connect: upload $uploadId is still '
        '$state. It may still complete; check TestFlight in App Store Connect.',
      );

  final String uploadId;
  final String state;
}

/// Uploads a signed `.ipa` to App Store Connect through Apple's public Build
/// Uploads API (`/v1/buildUploads`, `/v1/buildUploadFiles`).
///
/// This is what lets xcross ship to TestFlight from Linux or Windows: the
/// API replaces altool and Transporter, which only exist on macOS. The flow
/// is create upload, reserve file (Apple answers with pre-signed part URLs),
/// send parts, commit with an MD5 checksum, then optionally poll until Apple
/// finishes processing the upload (not the related build).
final class AscBuildUploader {
  AscBuildUploader(
    this.credentials, {
    required http.Client httpClient,
    this.pollInterval = const Duration(seconds: 10),
    this.maxPartAttempts = 4,
    this.requestTimeout = const Duration(minutes: 2),
    this.retryDelay = const Duration(seconds: 2),
    Future<void> Function(Duration)? sleep,
    DateTime Function()? now,
  }) : _http = httpClient,
       _sleep = sleep ?? Future<void>.delayed,
       _now = now ?? DateTime.now;

  final AscCredentials credentials;
  final Duration pollInterval;

  /// Tries per pre-signed part upload. Part PUTs are idempotent (same bytes
  /// to the same range), so retrying a flaky network is safe, unlike the
  /// ASC POSTs, which would create a second upload record.
  final int maxPartAttempts;

  /// Bounds both response headers and response body reads.
  final Duration requestTimeout;
  final Duration retryDelay;
  final http.Client _http;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _now;

  static const _baseUrl = 'https://api.appstoreconnect.apple.com/v1';

  /// The App Store Connect app id for [bundleId], or null when no app record
  /// exists. The filter is not guaranteed to be exact, so the exact match is
  /// picked out of the page.
  Future<String?> findAppId(String bundleId) async {
    final page = await _request(
      'GET',
      '/apps?filter[bundleId]=${Uri.encodeQueryComponent(bundleId)}'
          '&fields[apps]=bundleId&limit=200',
    );
    for (final entry in (page['data'] as List<Object?>?) ?? const <Object?>[]) {
      if (entry case {
        'id': final String id,
        'attributes': {'bundleId': final String found},
      } when found == bundleId) {
        return id;
      }
    }
    return null;
  }

  /// Uploads [ipa] as build [version] ([buildNumber]) of app [appId].
  ///
  /// With [wait], polls until Apple reports `COMPLETE` (returned) or `FAILED`
  /// ([AscBuildUploadFailed]), giving up after [timeout]
  /// ([AscBuildUploadTimedOut]).
  Future<AscBuildUploadResult> upload({
    required File ipa,
    required String appId,
    required String version,
    required String buildNumber,
    String platform = 'IOS',
    bool wait = true,
    Duration timeout = const Duration(minutes: 30),
    void Function(AscBuildUploadEvent event)? onEvent,
  }) async {
    if (maxPartAttempts < 1 || requestTimeout <= Duration.zero) {
      throw ArgumentError('Attempts and requestTimeout must be positive.');
    }
    final size = await ipa.length();
    if (size < 1) throw const AppleError('Cannot upload an empty IPA.');
    // Hashed before anything is created on Apple's side, so an unreadable
    // file never leaves an orphaned upload record behind.
    final checksum = (await md5.bind(ipa.openRead()).first).toString();

    // Not retried: a lost response would otherwise leave two upload records
    // for the same build number.
    final created = await _request('POST', '/buildUploads', {
      'data': {
        'type': 'buildUploads',
        'attributes': {
          'cfBundleShortVersionString': version,
          'cfBundleVersion': buildNumber,
          'platform': platform,
        },
        'relationships': {
          'app': {
            'data': {'type': 'apps', 'id': appId},
          },
        },
      },
    });
    final uploadId = _id(created);
    onEvent?.call(AscBuildUploadCreated(uploadId));

    final reserved = await _request('POST', '/buildUploadFiles', {
      'data': {
        'type': 'buildUploadFiles',
        'attributes': {
          'assetType': 'ASSET',
          'fileName': ipa.uri.pathSegments.last,
          'fileSize': size,
          'uti': 'com.apple.ipa',
        },
        'relationships': {
          'buildUpload': {
            'data': {'type': 'buildUploads', 'id': uploadId},
          },
        },
      },
    });
    final fileId = _id(reserved);
    final operations = _operations(reserved);
    if (operations.isEmpty) {
      throw const AppleError(
        'Unexpected response from App Store Connect: the file reservation '
        'has no upload operations.',
      );
    }

    // Validate the entire plan before sending any bytes or committing it.
    var end = 0;
    final ordered = [...operations]
      ..sort((a, b) => a.offset.compareTo(b.offset));
    for (final operation in ordered) {
      if (operation.offset != end ||
          operation.length <= 0 ||
          operation.offset + operation.length > size) {
        throw const AppleError(
          'Unexpected response from App Store Connect: upload ranges must '
          'cover the file exactly once.',
        );
      }
      end += operation.length;
    }
    if (end != size) {
      throw const AppleError(
        'Unexpected response from App Store Connect: incomplete upload ranges.',
      );
    }

    var completed = 0;
    var bytesSent = 0;
    for (final operation in operations) {
      await _sendPart(ipa, operation, size);
      bytesSent += operation.length;
      onEvent?.call(
        AscBuildUploadPartSent(
          completed: ++completed,
          total: operations.length,
          bytesSent: bytesSent,
          totalBytes: size,
        ),
      );
    }

    await _request('PATCH', '/buildUploadFiles/$fileId', {
      'data': {
        'type': 'buildUploadFiles',
        'id': fileId,
        'attributes': {
          'uploaded': true,
          'sourceFileChecksums': {
            'file': {'hash': checksum, 'algorithm': 'MD5'},
          },
        },
      },
    });
    onEvent?.call(const AscBuildUploadCommitted());

    final deadline = _now().add(timeout);
    while (true) {
      final status = await _status(uploadId);
      onEvent?.call(AscBuildUploadPolled(status.state));
      if (status.state == 'FAILED') {
        throw AscBuildUploadFailed(
          uploadId: uploadId,
          errors: status.errors,
          warnings: status.result.warnings,
        );
      }
      if (!wait || status.state == 'COMPLETE') return status.result;
      if (!_now().isBefore(deadline)) {
        throw AscBuildUploadTimedOut(uploadId: uploadId, state: status.state);
      }
      await _sleep(pollInterval);
    }
  }

  Future<({String state, List<String> errors, AscBuildUploadResult result})>
  _status(String uploadId) async {
    final json = await _request('GET', '/buildUploads/$uploadId');
    final attributes = _attributes(json);
    final state = (attributes['state'] as Map?)?.cast<String, dynamic>();
    final name = state?['state']?.toString() ?? 'UNKNOWN';
    return (
      state: name,
      errors: _details(state?['errors']),
      result: AscBuildUploadResult(
        uploadId: uploadId,
        state: name,
        warnings: _details(state?['warnings']),
        infos: _details(state?['infos']),
      ),
    );
  }

  static List<String> _details(Object? list) => [
    for (final entry in (list as List?) ?? const [])
      if (entry is Map)
        switch ((entry['code'], entry['description'])) {
          (final Object code, final Object description) =>
            '$code: $description',
          (final Object code, null) => '$code',
          (null, final Object description) => '$description',
          _ => 'unknown',
        },
  ];

  /// Sends one byte range to its pre-signed URL.
  ///
  /// Never adds the Authorization header: the URL points at Apple's storage
  /// backend and is already signed, so the JWT would only leak to a third
  /// party. Neither the URL nor the response body is put in error messages,
  /// because a pre-signed URL is itself a credential until it expires.
  Future<void> _sendPart(File ipa, AscUploadOperation op, int size) async {
    if (op.offset < 0 || op.length < 0 || op.offset + op.length > size) {
      throw AppleError(
        'Unexpected response from App Store Connect: part ${op.partNumber} '
        'range ${op.offset}+${op.length} is outside the $size byte file.',
      );
    }
    // Only this part is held in memory, never the whole IPA.
    final builder = BytesBuilder(copy: false);
    await ipa.openRead(op.offset, op.offset + op.length).forEach(builder.add);
    final bytes = builder.takeBytes();

    Object? lastFailure;
    for (var attempt = 1; attempt <= maxPartAttempts; attempt++) {
      try {
        final request = http.Request(op.method, op.url)
          ..headers.addAll(op.headers)
          ..bodyBytes = bytes;
        final code = await (() async {
          final response = await _http.send(request);
          await response.stream.drain<void>();
          return response.statusCode;
        })().timeout(requestTimeout);
        if (code >= 200 && code < 300) return;
        lastFailure = 'HTTP $code';
        // A 4xx other than a timeout or throttle will not get better.
        if (code >= 400 && code < 500 && code != 408 && code != 429) break;
      } on http.ClientException {
        lastFailure = 'network error';
      } on SocketException {
        lastFailure = 'network error';
      } on TimeoutException {
        lastFailure = 'timed out';
      }
      if (attempt < maxPartAttempts) await _sleep(retryDelay * attempt);
    }
    throw AppleError(
      'Uploading part ${op.partNumber} of the build failed: $lastFailure',
    );
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    final request = http.Request(method, Uri.parse('$_baseUrl$path'))
      ..headers.addAll({
        'Authorization': 'Bearer ${await AscJwt.generate(credentials)}',
        'Content-Type': 'application/json',
      });
    if (body != null) request.body = jsonEncode(body);
    return _decode(
      await (() async {
        final response = await http.Response.fromStream(
          await _http.send(request),
        );
        return response;
      })().timeout(requestTimeout),
    );
  }

  /// Same decoding as `AscClient`: non-2xx becomes [AppleApiError] carrying
  /// Apple's `errors[].detail`.
  static Map<String, dynamic> _decode(http.Response response) {
    Object? decoded;
    try {
      decoded = response.body.isEmpty ? null : jsonDecode(response.body);
    } on FormatException {
      decoded = null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = switch (decoded) {
        {'errors': [final Map<Object?, Object?> first, ...]} =>
          (first['detail'] ?? first['title'])?.toString(),
        _ => null,
      };
      throw AppleApiError(
        response.statusCode,
        'App Store Connect API error (HTTP ${response.statusCode}): '
        '${detail ?? response.body}',
      );
    }
    if (decoded is! Map) return const {};
    return decoded.cast<String, dynamic>();
  }

  static Map<String, dynamic> _data(Map<String, dynamic> json) {
    final data = json['data'];
    if (data is! Map) {
      throw const AppleError(
        'Unexpected response from App Store Connect: missing data.',
      );
    }
    return data.cast<String, dynamic>();
  }

  static String _id(Map<String, dynamic> json) => switch (_data(json)['id']) {
    final String id when id.isNotEmpty => id,
    _ => throw const AppleError(
      'Unexpected response from App Store Connect: missing id.',
    ),
  };

  static Map<String, dynamic> _attributes(Map<String, dynamic> json) =>
      ((_data(json)['attributes'] as Map?) ?? const {}).cast<String, dynamic>();

  static List<AscUploadOperation> _operations(Map<String, dynamic> json) => [
    for (final (index, entry)
        in ((_attributes(json)['uploadOperations'] as List?) ?? const [])
            .indexed)
      AscUploadOperation.fromJson(
        (entry as Map).cast<String, dynamic>(),
        index,
      ),
  ];
}

/// One part of a reserved file as App Store Connect describes it: where to
/// send which byte range, and with which headers.
final class AscUploadOperation {
  AscUploadOperation({
    required this.method,
    required this.url,
    required this.offset,
    required this.length,
    required this.headers,
    required this.partNumber,
  });

  factory AscUploadOperation.fromJson(Map<String, dynamic> json, int index) {
    final url = json['url'];
    final offset = json['offset'];
    final length = json['length'];
    final uri = url is String ? Uri.tryParse(url) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        offset is! int ||
        length is! int) {
      throw const AppleError(
        'Unexpected response from App Store Connect: an upload operation is '
        'incomplete.',
      );
    }
    return AscUploadOperation(
      method: (json['method'] as String?) ?? 'PUT',
      url: uri,
      offset: offset,
      length: length,
      headers: {
        for (final header
            in (json['requestHeaders'] as List<Object?>?) ?? const <Object?>[])
          if (header case {
            'name': final String name,
            'value': final String value,
          })
            name: value,
      }..removeWhere((name, _) => name.toLowerCase() == 'authorization'),
      partNumber: (json['partNumber'] as num?)?.toInt() ?? index + 1,
    );
  }

  final String method;
  final Uri url;
  final int offset;
  final int length;
  final Map<String, String> headers;
  final int partNumber;
}
