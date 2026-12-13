// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';

/// The Debug-only local-network declarations Flutter's Xcode backend writes
/// into the produced app bundle for the Dart VM Service.
///
/// xcross packs debug/JIT bundles without Xcode, so this mirrors
/// `xcode_backend.dart` rather than requiring every application template to
/// carry development-only permission text in its source Info.plist.
@internal
abstract final class VmServiceDiscovery {
  static const service = '_dartVmService._tcp';
  static const bonjourServicesKey = 'NSBonjourServices';
  static const localNetworkUsageKey = 'NSLocalNetworkUsageDescription';
  static const debugLocalNetworkUsage =
      'Allow Flutter tools on your computer to connect and debug '
      'your application. This prompt will not appear on release builds.';

  /// Appends [service] to `NSBonjourServices` and adds a usage description
  /// when [plist] has none. Throws [FormatException] on mistyped values.
  static void merge(InfoPlistDict plist) {
    final services = plist[bonjourServicesKey];
    if (services != null && services is! List) {
      throw const FormatException('NSBonjourServices must be an array');
    }
    final usage = plist[localNetworkUsageKey];
    if (usage != null && usage is! String) {
      throw const FormatException(
        'NSLocalNetworkUsageDescription must be a string',
      );
    }
    final list = <Object?>[...?(services as List<Object?>?)];
    if (!list.contains(service)) {
      list.add(service);
      plist[bonjourServicesKey] = list;
    }
    plist.putIfAbsent(localNetworkUsageKey, () => debugLocalNetworkUsage);
  }
}
