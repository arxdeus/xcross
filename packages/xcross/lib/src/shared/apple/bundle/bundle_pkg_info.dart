// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/artifact/plist_xml.dart';
import 'package:xml/xml.dart';

/// Writes the legacy `PkgInfo` file Xcode emits into every application
/// bundle: the 4-char `CFBundlePackageType` followed by the 4-char
/// `CFBundleSignature` (`APPL????` for a default iOS app).
@internal
abstract final class BundlePkgInfo {
  static const String fileName = 'PkgInfo';

  /// Contents derived from [infoPlistXml], padded or truncated to 4 chars
  /// per field like Xcode's ProcessInfoPlistFile.
  static String contentsFor(String infoPlistXml) {
    final root = XmlDocument.parse(infoPlistXml).rootElement.getElement('dict');
    String field(String key, String fallback) {
      final value = root == null ? null : PlistXml.valueFor(root, key);
      final text = value?.name.local == 'string' ? value!.innerText : '';
      final chosen = text.isEmpty ? fallback : text;
      return chosen.padRight(4, '?').substring(0, 4);
    }

    return field('CFBundlePackageType', 'APPL') +
        field('CFBundleSignature', '????');
  }

  /// [contentsFor] for a plist already held as a dict: a non-string or
  /// empty value falls back like a missing one.
  static String contentsForDict(Map<String, Object?> infoPlist) {
    String field(String key, String fallback) {
      final text = switch (infoPlist[key]) {
        final String value => value,
        _ => '',
      };
      final chosen = text.isEmpty ? fallback : text;
      return chosen.padRight(4, '?').substring(0, 4);
    }

    return field('CFBundlePackageType', 'APPL') +
        field('CFBundleSignature', '????');
  }
}
