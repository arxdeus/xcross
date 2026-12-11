// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/podspec.dart';

/// A pod with a known Swift package.
@internal
final class KnownPackage {
  const KnownPackage(this.url, this.package, this.product);

  final String url;

  /// SwiftPM package identity (last URL path component).
  final String package;
  final String product;
}

/// Swift packages for pods that plugins commonly depend on.
@internal
KnownPackage? knownPackageFor(String pod) {
  final base = pod.split('/').first;
  if (base == 'Firebase' || base.startsWith('Firebase')) {
    final product = pod.contains('/') ? 'Firebase${pod.split('/').last}' : base;
    return KnownPackage(
      'https://github.com/firebase/firebase-ios-sdk',
      'firebase-ios-sdk',
      product == 'FirebaseCore' || product == 'Firebase'
          ? 'FirebaseCore'
          : product,
    );
  }
  return switch (base) {
    'GoogleMaps' => const KnownPackage(
      'https://github.com/googlemaps/ios-maps-sdk',
      'ios-maps-sdk',
      'GoogleMaps',
    ),
    'Google-Maps-iOS-Utils' => const KnownPackage(
      'https://github.com/googlemaps/google-maps-ios-utils',
      'google-maps-ios-utils',
      'GoogleMapsUtils',
    ),
    'PusherSwift' => const KnownPackage(
      'https://github.com/pusher/pusher-websocket-swift',
      'pusher-websocket-swift',
      'PusherSwift',
    ),
    'Alamofire' => const KnownPackage(
      'https://github.com/Alamofire/Alamofire',
      'Alamofire',
      'Alamofire',
    ),
    'SDWebImage' => const KnownPackage(
      'https://github.com/SDWebImage/SDWebImage',
      'SDWebImage',
      'SDWebImage',
    ),
    'Kingfisher' => const KnownPackage(
      'https://github.com/onevcat/Kingfisher',
      'Kingfisher',
      'Kingfisher',
    ),
    _ => null,
  };
}

/// The SwiftPM version requirement for a CocoaPods [requirement]:
/// `~> 8.4` → up to next major from 8.4.0, `~> 8.4.1` → up to next minor,
/// `>= 2.0` / `2.0` → from / exact.
@internal
String swiftRequirement(String? requirement) {
  final raw = requirement?.trim() ?? '';
  String full(String v) {
    final parts = v.split('.');
    while (parts.length < 3) {
      parts.add('0');
    }
    return parts.take(3).join('.');
  }

  final pessimistic = RegExp(r'^~>\s*([\d.]+)$').firstMatch(raw);
  if (pessimistic != null) {
    final version = pessimistic.group(1)!;
    return version.split('.').length >= 3
        ? '.upToNextMinor(from: "${full(version)}")'
        : '.upToNextMajor(from: "${full(version)}")';
  }
  final atLeast = RegExp(r'^>=?\s*([\d.]+)').firstMatch(raw);
  if (atLeast != null) return 'from: "${full(atLeast.group(1)!)}"';
  final exact = RegExp(r'^=?\s*([\d.]+)$').firstMatch(raw);
  if (exact != null) return 'exact: "${full(exact.group(1)!)}"';
  return 'from: "1.0.0" /* TODO: pick a version */';
}

/// A drafted `Package.swift` and what the user must review.
@internal
final class PackageSwiftDraft {
  const PackageSwiftDraft(this.text, this.notes);

  final String text;
  final List<String> notes;
}

/// Drafts a `Package.swift` for [plugin] from [spec]. [files] are the
/// plugin's files relative to the podspec folder (`ios/` or `darwin/`),
/// with `/` separators; they decide the language split. The staged package
/// root is that folder (feature 006), so paths are relative to it.
@internal
PackageSwiftDraft draftPackageSwift({
  required String plugin,
  required Podspec spec,
  required List<String> files,
  String? pluginVersion,
}) {
  final notes = <String>[];
  final targetPath = _commonDirectory(spec.sourceFiles);
  final inTarget = [
    for (final file in files)
      if (targetPath == '.')
        file
      else if (file.startsWith('$targetPath/'))
        file.substring(targetPath.length + 1),
  ];
  final swift = inTarget.where((f) => f.endsWith('.swift')).toList();
  final native = inTarget
      .where((f) => RegExp(r'\.(m|mm|c|cc|cpp)$').hasMatch(f))
      .toList();
  final headers = inTarget.where((f) => f.endsWith('.h')).toList();
  final headerDirectory = _commonDirectory(spec.publicHeaderFiles);
  final publicHeaders =
      spec.publicHeaderFiles.isNotEmpty &&
          headerDirectory != '.' &&
          (targetPath == '.' || headerDirectory.startsWith('$targetPath/'))
      ? (targetPath == '.'
            ? headerDirectory
            : headerDirectory.substring(targetPath.length + 1))
      : '.';
  if (swift.isEmpty && native.isEmpty) {
    notes.add(
      'No Swift or Objective-C sources were found under "$targetPath"; '
      'check the target path.',
    );
  }

  final dependencyLines = <String>[
    '.package(name: "FlutterFramework", path: "../FlutterFramework")',
  ];
  final productLines = <String>[
    '.product(name: "FlutterFramework", package: "FlutterFramework")',
  ];
  final todo = <String>[];
  final seenPackages = <String>{};
  for (final dependency in spec.dependencies) {
    if (dependency.name == 'Flutter') continue;
    final known = knownPackageFor(dependency.name);
    if (known == null) {
      todo.add(
        "// TODO: pod '$dependency' has no known Swift package; add it here.",
      );
      notes.add('Add a Swift package for pod $dependency.');
      continue;
    }
    if (seenPackages.add(known.package)) {
      dependencyLines.add(
        '.package(url: "${known.url}", '
        '${swiftRequirement(dependency.requirement)})',
      );
    }
    productLines.add(
      '.product(name: "${known.product}", package: "${known.package}")',
    );
  }

  final linker = [
    for (final f in spec.frameworks) '.linkedFramework("$f")',
    for (final f in spec.weakFrameworks) '.linkedFramework("$f")',
    for (final l in spec.libraries) '.linkedLibrary("$l")',
  ];

  final resourceLines = <String>[];
  for (final path in [...spec.resourceBundles.values.expand((v) => v)]) {
    if (targetPath == '.' || path.startsWith('$targetPath/')) {
      final relative = targetPath == '.'
          ? path
          : path.substring(targetPath.length + 1);
      resourceLines.add('.process("$relative")');
    } else {
      notes.add(
        'Resource "$path" is outside "$targetPath"; copy it into the override '
        'folder under $targetPath/ or drop it (privacy manifests are optional '
        'for development builds).',
      );
    }
  }

  final mixed = swift.isNotEmpty && native.isNotEmpty;
  if (mixed) {
    notes.add(
      'Swift and Objective-C cannot share a SwiftPM target, so the draft '
      'splits them: "$plugin" (Objective-C, the registered plugin class) and '
      '"${plugin}_swift". In the Objective-C files replace '
      '#import "$plugin-Swift.h" (or <$plugin/$plugin-Swift.h>) with '
      '@import ${plugin}_swift; and keep the Swift classes @objc public.',
    );
  }

  final product = plugin.replaceAll('_', '-');
  final platform = spec.deploymentTarget ?? '13.0';
  String list(List<String> items, String indent) =>
      items.map((i) => '$indent$i,').join('\n');

  String block(String label, List<String> items) => [
    '            $label: [',
    list(items, '                '),
    '            ]',
  ].join('\n');

  String target({
    required String name,
    required List<String> dependencies,
    List<String> exclude = const [],
    bool objc = false,
  }) {
    // No trailing comma after the last argument: Swift accepts that only
    // from 6.1 on.
    final arguments = <String>[
      '            name: "$name"',
      block('dependencies', dependencies),
      '            path: "$targetPath"',
      if (exclude.isNotEmpty)
        block('exclude', [for (final e in exclude) '"$e"']),
      if (objc && headers.isNotEmpty)
        '            publicHeadersPath: "$publicHeaders"',
      if (resourceLines.isNotEmpty && name == plugin)
        block('resources', resourceLines),
      if (linker.isNotEmpty && name == plugin) block('linkerSettings', linker),
    ];
    return ['        .target(', arguments.join(',\n'), '        ),'].join('\n');
  }

  final targets = mixed
      ? [
          target(
            name: '${plugin}_swift',
            dependencies: productLines,
            exclude: [...native, ...headers],
          ),
          target(
            name: plugin,
            dependencies: [...productLines, '"${plugin}_swift"'],
            exclude: swift,
            objc: true,
          ),
        ]
      : [target(name: plugin, dependencies: productLines, objc: swift.isEmpty)];

  final text = StringBuffer()
    ..writeln('// swift-tools-version: 5.9')
    ..writeln(
      '// DRAFT generated by `xcross plugin shim` from $plugin.podspec'
      '${pluginVersion == null ? '' : ' ($plugin $pluginVersion)'}.',
    )
    ..writeln('// Review it before use; see the notes printed by the command.')
    ..writeln('import PackageDescription')
    ..writeln()
    ..writeln('let package = Package(')
    ..writeln('    name: "$plugin",')
    ..writeln('    platforms: [.iOS("$platform")],')
    ..writeln(
      '    products: [.library(name: "$product", targets: ["$plugin"])],',
    )
    ..writeln('    dependencies: [')
    ..writeln(list(dependencyLines, '        '));
  for (final line in todo) {
    text.writeln('        $line');
  }
  text
    ..writeln('    ],')
    ..writeln('    targets: [')
    ..writeln(targets.join('\n'))
    ..writeln('    ]')
    ..writeln(')');
  return PackageSwiftDraft(text.toString(), notes);
}

/// The directory every pattern starts with (`Classes/**/*` → `Classes`),
/// or `.` when they share none.
String _commonDirectory(List<String> patterns) {
  if (patterns.isEmpty) return 'Classes';
  List<String> fixed(String pattern) {
    final parts = pattern.replaceAll(r'\', '/').split('/');
    final out = <String>[];
    for (final part in parts.take(parts.length - 1)) {
      if (RegExp(r'[*?{\[]').hasMatch(part)) break;
      out.add(part);
    }
    return out;
  }

  var common = fixed(patterns.first);
  for (final pattern in patterns.skip(1)) {
    final next = fixed(pattern);
    var i = 0;
    while (i < common.length && i < next.length && common[i] == next[i]) {
      i++;
    }
    common = common.take(i).toList();
  }
  return common.isEmpty ? '.' : common.join('/');
}
