// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/constants.dart';

/// The two Swift modules cannot import each other. In mixed builds expose a
/// C thunk per registration, numbered within its own archive. Runner can then
/// interleave the calls in Flutter discovery order without importing modules.
final class PluginRegistration {
  const PluginRegistration(this.symbols, {this.individual = false});

  factory PluginRegistration.discover(
    Iterable<IosPlugin> plugins, {
    required Set<String> installedPods,
  }) {
    final providers = <String>[];
    for (final plugin in plugins) {
      if (plugin.pluginClassIos == null) continue;
      if (installedPods.contains(plugin.name)) {
        providers.add(GeneratedPluginsConstants.podRegistrantSymbol);
      } else if (plugin.usesSwiftPackageManager) {
        providers.add(GeneratedPluginsConstants.registrantSymbol);
      }
    }
    final archives = providers.toSet();
    if (archives.length < 2) return PluginRegistration(archives.toList());
    final indices = <String, int>{};
    return PluginRegistration([
      for (final provider in providers)
        symbol(
          provider,
          indices.update(provider, (n) => n + 1, ifAbsent: () => 0),
        ),
    ], individual: true);
  }

  static const empty = PluginRegistration([]);
  static const swiftPm = PluginRegistration([
    GeneratedPluginsConstants.registrantSymbol,
  ]);

  static String symbol(String provider, int index) => '${provider}_$index';

  final List<String> symbols;
  final bool individual;

  String get declarations => [
    for (final name in symbols)
      'extern void $name(NSObject<FlutterPluginRegistry>* registry);\n',
  ].join();

  String calls(String registry) =>
      [for (final name in symbols) '  $name($registry);\n'].join();
}
