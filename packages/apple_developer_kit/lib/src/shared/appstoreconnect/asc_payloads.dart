// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// JSON:API request bodies shared by `AscClient` and
/// `DeveloperServicesClient`.
///
/// Both backends accept the same resource schema; only the endpoint host,
/// the auth headers, and the certificate type differ. Keeping the bodies in
/// one place means a payload tweak can't drift between the two clients.
library;

import 'package:meta/meta.dart';

@internal
abstract final class AscPayloads {
  static Map<String, dynamic> certificate({
    required String certificateType,
    required String csrPem,
  }) => {
    'data': {
      'type': 'certificates',
      'attributes': {'certificateType': certificateType, 'csrContent': csrPem},
    },
  };

  /// Switches on one App ID capability. Apple's API accepts the type alone: only
  /// `ICLOUD_VERSION`, `DATA_PROTECTION_PERMISSION_LEVEL` and
  /// `APPLE_ID_AUTH_APP_CONSENT` take a setting, and sending a setting for
  /// anything else is a 409 naming those three.
  ///
  /// [linkCapability] also relates the create to the `capabilities` resource
  /// itself. developerservices2 refuses the create with a 409 without it, and
  /// App Store Connect's public schema has no such relationship.
  static Map<String, dynamic> capability({
    required String bundleIdResourceId,
    required String capabilityType,
    bool linkCapability = false,
  }) => {
    'data': {
      'type': 'bundleIdCapabilities',
      'attributes': {'capabilityType': capabilityType},
      'relationships': {
        'bundleId': {
          'data': {'type': 'bundleIds', 'id': bundleIdResourceId},
        },
        if (linkCapability)
          'capability': {
            'data': {'type': 'capabilities', 'id': capabilityType},
          },
      },
    },
  };

  static Map<String, dynamic> device({
    required String udid,
    required String name,
  }) => {
    'data': {
      'type': 'devices',
      'attributes': {'name': name, 'platform': 'IOS', 'udid': udid},
    },
  };

  static Map<String, dynamic> bundleId({
    required String identifier,
    required String name,
  }) => {
    'data': {
      'type': 'bundleIds',
      'attributes': {'identifier': identifier, 'name': name, 'platform': 'IOS'},
    },
  };

  static Map<String, dynamic> profile({
    required String name,
    required String bundleIdResourceId,
    required List<String> certificateResourceIds,
    required List<String> deviceResourceIds,
    String profileType = 'IOS_APP_DEVELOPMENT',
  }) => {
    'data': {
      'type': 'profiles',
      'attributes': {'name': name, 'profileType': profileType},
      'relationships': {
        'bundleId': {
          'data': {'type': 'bundleIds', 'id': bundleIdResourceId},
        },
        'certificates': {
          'data': [
            for (final id in certificateResourceIds)
              {'type': 'certificates', 'id': id},
          ],
        },
        // An App Store profile carries no devices: the relationship is left
        // out rather than sent empty, matching what Apple documents for it.
        if (deviceResourceIds.isNotEmpty ||
            profileType == 'IOS_APP_DEVELOPMENT')
          'devices': {
            'data': [
              for (final id in deviceResourceIds) {'type': 'devices', 'id': id},
            ],
          },
      },
    },
  };
}
