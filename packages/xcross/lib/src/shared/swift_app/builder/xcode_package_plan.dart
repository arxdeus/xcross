// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

/// A target of an Xcode project and the package products it links.
@internal
typedef XcodePackageConsumer = ({
  String key,
  Set<String> products,

  /// A static library or framework, linked into another image.
  bool isArchive,

  /// A dynamic framework or library, loaded into the app's process.
  bool sharesProcess,
});

/// How the targets of an Xcode project link their Swift packages.
///
/// Each app, extension or framework gets a static library with exactly its
/// own products, as Xcode links them. When a dynamic framework and another
/// image both use packages, two static copies could meet in one process, so
/// all products stay in one shared dynamic library.
@internal
final class XcodePackagePlan {
  const XcodePackagePlan._(this.groups, this.groupOf, {required this.isStatic});

  factory XcodePackagePlan.of(List<XcodePackageConsumer> consumers) {
    final images = consumers.where((c) => !c.isArchive).toList();
    final isShared =
        images.length > 1 && images.any((image) => image.sharesProcess);
    if (isShared) {
      return XcodePackagePlan._(
        [
          {for (final consumer in consumers) ...consumer.products},
        ],
        {for (final consumer in consumers) consumer.key: 0},
        isStatic: false,
      );
    }
    final groups = <Set<String>>[];
    final groupOf = <String, int>{};
    int add(Set<String> products) {
      final known = groups.indexWhere(
        (group) =>
            group.length == products.length && group.containsAll(products),
      );
      if (known >= 0) return known;
      groups.add(products);
      return groups.length - 1;
    }

    for (final image in images) {
      groupOf[image.key] = add(image.products);
    }
    // Archives only need the modules, which any group with them provides.
    for (final archive in consumers.where((c) => c.isArchive)) {
      final group = groups.indexWhere((g) => g.containsAll(archive.products));
      groupOf[archive.key] = group >= 0 ? group : add(archive.products);
    }
    return XcodePackagePlan._(groups, groupOf, isStatic: true);
  }

  final List<Set<String>> groups;

  /// Index into [groups] by target key.
  final Map<String, int> groupOf;
  final bool isStatic;

  static const _name = 'AppPackageDependencies';
  static final _generated = RegExp('^$_name\\d*(?:LinkPlan)?\$');

  static String productName(int group) =>
      group == 0 ? _name : '$_name${group + 1}';

  /// Whether [product] only exists to build the packages.
  static bool isGenerated(String product) => _generated.hasMatch(product);
}

/// The built packages one target links.
@internal
final class XcodePackageLink {
  const XcodePackageLink({required this.result, required this.isStatic});

  final SwiftPmBuildResult result;

  /// Whether the packages are linked into the target itself.
  final bool isStatic;

  /// Bundles of the targets linked into the image. They are looked up beside
  /// that image, so an extension or framework needs its own copy.
  List<SwiftPmResourceBundle> get ownBundles => [
    if (isStatic)
      for (final bundle in result.resourceBundles)
        if (result.linkedTargets.contains(bundle.targetName)) bundle,
  ];

  /// What the app embeds for [links]: every dynamic product and framework, and
  /// the bundles except those used only by images other than the app ([app]).
  static SwiftPmBuildResult? appContents(
    Iterable<XcodePackageLink> links,
    XcodePackageLink? app,
  ) {
    final first = app ?? links.firstOrNull;
    if (first == null) return null;
    final elsewhere = {
      for (final link in links)
        if (link.isStatic && !identical(link, app))
          ...link.result.linkedTargets,
    }..removeAll(app?.result.linkedTargets ?? const {});
    // The products directory is kept between builds and may hold the
    // aggregate library of an earlier one.
    final products = <String, SwiftPmDynamicProduct>{
      for (final product in first.result.dynamicProducts)
        if (!XcodePackagePlan.isGenerated(product.productName) ||
            (!first.isStatic &&
                product.libraryPath == first.result.libraryPath))
          product.libraryPath: product,
    };
    return SwiftPmBuildResult(
      libraryPath: first.result.libraryPath,
      dylibPaths: products.keys.toList(),
      dynamicProducts: products.values.toList(),
      frameworkPaths: first.result.frameworkPaths,
      resourceBundles: [
        for (final bundle in first.result.resourceBundles)
          if (!elsewhere.contains(bundle.targetName)) bundle,
      ],
      modulesDir: first.result.modulesDir,
    );
  }
}
