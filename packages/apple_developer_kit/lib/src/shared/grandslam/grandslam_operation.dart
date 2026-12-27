// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// Shared builder/sender for GrandSlam `o=...` operation requests.
///
/// `o=init`, `o=complete`, and `o=apptokens` share one plist envelope and
/// one `cpd` (client provisioning data) shape; keeping both here stops the
/// app-token layer from drifting away from the SRP layer.
library;

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/grandslam/anisette/grandslam_endpoints.dart';
import 'package:apple_developer_kit/src/shared/grandslam/anisette/anisette_headers.dart';
import 'package:apple_developer_kit/src/shared/grandslam/internal/grandslam_response_decoder.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';

@internal
abstract final class GrandSlamOperation {
  /// The `cpd` dict: Anisette values echoed into the request body, where
  /// GrandSlam expects `X-Apple-I-MD-RINFO` as an integer rather than the
  /// decimal string the header carries.
  static Map<String, Object?> grandSlamClientProvisioningData(
    Map<String, String> anisette, {
    String locale = 'en_US',
  }) {
    String requiredHeader(String name) {
      final value = anisette[name];
      if (value == null || value.isEmpty) {
        throw AppleError('Missing required Anisette header "$name"');
      }
      return value;
    }

    final routingInfo = int.tryParse(requiredHeader('X-Apple-I-MD-RINFO'));
    if (routingInfo == null) {
      throw const AppleError('Invalid decimal Anisette routing info');
    }

    return {
      'bootstrap': true,
      'icscrec': true,
      'pbe': false,
      'prkgen': true,
      'svct': 'iCloud',
      'capp': grandSlamAppName,
      'loc': locale,
      'X-Apple-I-Client-Time': requiredHeader('X-Apple-I-Client-Time'),
      'X-Apple-I-MD': requiredHeader('X-Apple-I-MD'),
      'X-Apple-I-MD-LU': requiredHeader('X-Apple-I-MD-LU'),
      'X-Apple-I-MD-M': requiredHeader('X-Apple-I-MD-M'),
      'X-Apple-I-MD-RINFO': routingInfo,
      'X-Apple-I-SRL-NO': grandSlamSerialNumber,
      'X-Apple-I-TimeZone': requiredHeader('X-Apple-I-TimeZone'),
      'X-Apple-Locale': locale,
      'X-Mme-Device-Id': requiredHeader('X-Mme-Device-Id'),
    };
  }

  static String encodeGrandSlamOperationRequest({
    required String operation,
    required String username,
    required Map<String, String> anisette,
    required Map<String, Object?> extraParams,
    String locale = 'en_US',
  }) => PropertyListSerialization.stringWithPropertyList({
    'Header': {'Version': '1.0.1'},
    'Request': <String, Object?>{
      'o': operation,
      'u': username,
      'cpd': grandSlamClientProvisioningData(anisette, locale: locale),
      ...extraParams,
    },
  });

  /// POSTs one `o=<operation>` request and returns its unwrapped
  /// `Response` dict, throwing [GrandSlamOperationError] on a non-zero
  /// `Status.ec`.
  static Future<Map<String, Object?>> postGrandSlamOperation({
    required http.Client httpClient,
    required String gsService,
    required String operation,
    required String username,
    required Future<Map<String, String>> Function() fetchAnisetteHeaders,
    required Map<String, Object?> extraParams,
    String locale = 'en_US',
  }) async {
    final anisette = await fetchAnisetteHeaders();
    final response = await GrandSlamEndpoints.sendGrandSlamRequest(
      httpClient,
      method: 'POST',
      url: gsService,
      operation: 'o=$operation',
      headers: {
        'Content-Type': 'text/x-xml-plist',
        'Accept': '*/*',
        'User-Agent': anisette['User-Agent'] ?? anisetteAkdUserAgent,
        'X-MMe-Client-Info':
            anisette['X-MMe-Client-Info'] ?? anisetteClientInfo,
      },
      body: encodeGrandSlamOperationRequest(
        operation: operation,
        username: username,
        anisette: anisette,
        extraParams: extraParams,
        locale: locale,
      ),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppleError(
        'GrandSlam o=$operation request failed (HTTP ${response.statusCode})',
      );
    }
    return GrandSlamResponse.decodeGrandSlamResponse(response.body);
  }
}
