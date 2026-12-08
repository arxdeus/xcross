// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/platform/sdk_plist_metadata.dart';
import 'package:xcross/src/shared/apple/platform/xcode_build_metadata.dart';
import 'package:xcross/src/shared/artifact/plist_xml.dart';
import 'package:xml/xml.dart';

@internal
abstract final class IosPlistMetadata {
  static Map<String, XmlElement> values(
    IosBuildPlatformInterface platform,
    String? sdkName, [
    XcodeBuildMetadata? build,
  ]) => SdkPlistMetadata(sdkName: sdkName, build: build).xmlKeys(platform);

  static String fillMissing(
    String xml, {
    required IosBuildPlatformInterface platform,
    String? sdkName,
  }) {
    final document = XmlDocument.parse(xml);
    final root = document.rootElement.getElement('dict');
    if (root == null) {
      throw const FormatException('Info.plist has no root dict');
    }
    var changed = false;
    for (final entry in values(platform, sdkName).entries) {
      if (PlistXml.valueFor(root, entry.key) != null) continue;
      root.children
        ..add(PlistXml.element('key', entry.key))
        ..add(entry.value);
      changed = true;
    }
    return changed ? document.toXmlString() : xml;
  }

  static String overwrite(
    String xml, {
    required IosBuildPlatformInterface platform,
    String? sdkName,
    XcodeBuildMetadata? build,
  }) {
    final document = XmlDocument.parse(xml);
    final root = document.rootElement.getElement('dict');
    if (root == null) {
      throw const FormatException('Info.plist has no root dict');
    }
    for (final entry in values(platform, sdkName, build).entries) {
      final current = PlistXml.valueFor(root, entry.key);
      if (current == null) {
        root.children
          ..add(PlistXml.element('key', entry.key))
          ..add(entry.value);
      } else {
        root.children[root.children.indexOf(current)] = entry.value;
      }
    }
    return document.toXmlString();
  }
}
