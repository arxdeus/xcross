// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/manifest_lexer.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

@internal
final class SwiftPmManifestDependencies {
  /// Parses remote `.package(url:)` entries out of a Swift manifest.
  ///
  /// Uses parenthesis balancing so nested forms like
  /// `.upToNextMajor(from: "1.0.0")` are not truncated at the inner `)`.
  static List<SwiftPmPackageDependency> parseUrlPackageDeps(String manifest) {
    final deps = <SwiftPmPackageDependency>[];
    final constants = SwiftPmManifestLexer.manifestStringConstants(manifest);
    var searchFrom = 0;
    final startPattern = RegExp(r'\.package\s*\(');
    while (true) {
      final startMatch = startPattern
          .allMatches(manifest, searchFrom)
          .firstOrNull;
      if (startMatch == null) break;
      final start = startMatch.start;
      final open = startMatch.end - 1; // '('
      final close = SwiftPmManifestLexer.indexOfMatchingParen(manifest, open);
      if (close < 0) break;
      final inner = manifest.substring(open + 1, close);
      final urlMatch = RegExp(
        r'url:\s*(?:"(?<literal>[^"]+)"|(?<constant>[A-Za-z_]\w*)\b(?!\s*\.))',
      ).firstMatch(inner);
      final url =
          urlMatch?.namedGroup('literal') ??
          constants[urlMatch?.namedGroup('constant')];
      if (url == null) {
        searchFrom = close + 1;
        continue;
      }
      final nameMatch = RegExp(r'name:\s*"(?<name>[^"]*)"').firstMatch(inner);
      final name = nameMatch?.namedGroup('name');
      deps.add(
        SwiftPmPackageDependency(
          name: name,
          url: url,
          identity:
              name ?? SwiftPmManifestDependencies.packageIdentityFromUrl(url),
          match: manifest.substring(start, close + 1),
        ),
      );
      searchFrom = close + 1;
    }
    return deps;
  }

  /// SwiftPM package identity implied by a git URL (last path segment, no
  /// `.git`).
  static String packageIdentityFromUrl(String url) {
    var identity = Uri.parse(url).pathSegments.lastWhere(
      (segment) => segment.isNotEmpty,
      orElse: () => 'package',
    );
    if (identity.endsWith('.git')) {
      identity = identity.substring(0, identity.length - 4);
    }
    return identity;
  }

  static Set<String> consumedProducts(String manifest, String package) {
    final products = <String>{};
    for (final call in SwiftPmManifestLexer.swiftCalls(manifest, '.product')) {
      if (SwiftPmManifestLexer.namedString(call.text, 'package') == package) {
        final name = SwiftPmManifestLexer.namedString(call.text, 'name');
        if (name != null) products.add(name);
      }
    }
    return products;
  }

  static Set<String> dependencyProductNames(String manifest) => {
    for (final call in SwiftPmManifestLexer.swiftCalls(manifest, '.product'))
      if (SwiftPmManifestLexer.namedString(call.text, 'name')
          case final String name)
        name,
  };

  static Map<String, Set<String>> consumedProductsByIdentity(
    Iterable<String> manifests,
  ) {
    final result = <String, Set<String>>{};
    for (final manifest in manifests) {
      for (final dependency in parseUrlPackageDeps(manifest)) {
        final products = consumedProducts(manifest, dependency.identity);
        if (products.isEmpty) continue;
        result
            .putIfAbsent(
              packageIdentityFromUrl(dependency.url).toLowerCase(),
              () => <String>{},
            )
            .addAll(products);
      }
    }
    return result;
  }

  static Map<String, Set<String>> mergeConsumedProducts(
    Map<String, Set<String>> left,
    Map<String, Set<String>> right,
  ) => {
    for (final identity in {...left.keys, ...right.keys})
      identity: {...?left[identity], ...?right[identity]},
  };

  static bool sameConsumedProducts(
    Map<String, Set<String>> left,
    Map<String, Set<String>> right,
  ) =>
      left.length == right.length &&
      left.entries.every((entry) {
        final products = right[entry.key];
        return products != null &&
            products.length == entry.value.length &&
            products.containsAll(entry.value);
      });
}
