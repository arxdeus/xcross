// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';

@internal
String swiftAssetSymbols(AssetCatalog catalog) {
  final source = StringBuffer('''
import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
private final class ResourceBundleClass {}
private let resourceBundle = Bundle(for: ResourceBundleClass.self)
''');
  void emit(String kind, Iterable<String> names) {
    final type = '${kind}Resource';
    source.writeln('''
struct $type: Hashable, Sendable {
    fileprivate let name: String
    fileprivate let bundle: Bundle
    init(name: String, bundle: Bundle) {
        self.name = name
        self.bundle = bundle
    }
''');
    final seen = <String>{};
    for (final name in names.toList()..sort()) {
      final symbol = _symbol(name, kind);
      if (symbol == null || !seen.add(symbol)) continue;
      source.writeln(
        '    static let `$symbol` = $type(name: "${_literal(name)}", bundle: resourceBundle)',
      );
    }
    source.writeln('''
}
#if canImport(UIKit)
@available(iOS 11.0, tvOS 11.0, *)
extension UIKit.UI$kind {
    convenience init(resource: $type) {
        self.init(named: resource.name, in: resource.bundle, compatibleWith: nil)!
    }
}
#endif
#if canImport(SwiftUI)
@available(iOS 13.0, tvOS 13.0, *)
extension SwiftUI.$kind {
    init(_ resource: $type) {
        self.init(resource.name, bundle: resource.bundle)
    }
}
#endif''');
  }

  emit('Color', catalog.colorSets.map((set) => set.name));
  emit('Image', catalog.imageSets.map((set) => set.name));
  return source.toString();
}

String? _symbol(String name, String kind) {
  final words = name.split(RegExp('[^a-zA-Z0-9]+')).where((w) => w.isNotEmpty);
  if (words.isEmpty) return null;
  var joined = words.map((w) => w[0].toUpperCase() + w.substring(1)).join();
  if (joined.length > kind.length && joined.endsWith(kind)) {
    joined = joined.substring(0, joined.length - kind.length);
  }
  if (RegExp('^[0-9]').hasMatch(joined)) return '_$joined';
  return joined.replaceFirstMapped(
    RegExp(r'^[A-Z]+(?=[A-Z][a-z]|$)|^[A-Z]'),
    (match) => match[0]!.toLowerCase(),
  );
}

String _literal(String name) => name.runes.map((rune) {
  if (rune < 32 || rune == 34 || rune == 92 || rune > 126) {
    return '\\u{${rune.toRadixString(16)}}';
  }
  return String.fromCharCode(rune);
}).join();
