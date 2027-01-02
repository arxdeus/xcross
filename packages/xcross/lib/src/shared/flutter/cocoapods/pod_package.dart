// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/apple_native_helpers.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_files.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_framework_slice.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/plugins/plugin_class_availability_scanner.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';

String _quote(String text) => jsonEncode(text);
String _product(String name) => name.replaceAll('_', '-');
String _unix(String path) => p.split(path).join('/');

const _headers = {'.h', '.hh', '.hpp', '.hxx'};
const _implementations = {'.m', '.mm', '.c', '.cc', '.cpp', '.cxx', '.s', '.S'};

/// Materializes an isolated SwiftPM package in an already cleaned directory.
@internal
Future<void> writePodPackage({
  required HostFileSystemInterface fileSystem,
  required PodInput pod,
  required String packageName,
  required String destination,
  required List<String> dependencyPackages,
  String? pluginClass,
}) async {
  final (:spec, :root) = pod;
  final module = spec.module;
  Never fail(String reason) =>
      throw FlutterBuildError('Pod ${spec.name}: $reason');
  if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(module)) {
    fail('invalid module name "$module".');
  }
  for (final name in [
    ...spec.frameworks,
    ...spec.weakFrameworks,
    ...spec.libraries,
  ]) {
    if (!RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.+-]*$').hasMatch(name)) {
      fail('invalid framework or library name "$name".');
    }
  }
  if (spec.vendoredLibraries.isNotEmpty) {
    fail('vendored libraries require XCFramework packaging.');
  }
  Future<void> write(String path, String content) async {
    final file = fileSystem.file(p.join(destination, path));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<void> copy(String path, String to) async {
    final file = fileSystem.file(p.join(destination, to));
    await file.parent.create(recursive: true);
    await fileSystem.file(p.join(root, path)).copy(file.path);
  }

  List<String> files(List<String> patterns) =>
      podFiles(fileSystem, root, patterns, exclude: spec.excludeFiles);
  try {
    final sources = files(spec.sourceFiles);
    final swift = sources.where((s) => s.endsWith('.swift')).toList();
    final clang = sources
        .where((s) => _implementations.contains(p.extension(s)))
        .toList();
    final public = files(spec.publicHeaders).toSet();
    final private = files(spec.privateHeaders).toSet();
    final headers = {
      ...sources,
      ...public,
      ...private,
    }.where((s) => _headers.contains(p.extension(s))).toSet();
    final targets = <String>[];
    final products = <String>[];
    final dependencies = [
      for (final name in dependencyPackages)
        '.product(name: ${_quote(_product(name))}, package: ${_quote(name)})',
    ];
    final binaries = podFiles(
      fileSystem,
      root,
      spec.vendoredFrameworks,
      includeDirectories: true,
    );
    if (spec.vendoredFrameworks.isNotEmpty && binaries.isEmpty) {
      fail('no vendored frameworks matched ${spec.vendoredFrameworks}.');
    }
    for (final binary in binaries) {
      final isXcframework = binary.endsWith('.xcframework');
      final isFramework = binary.endsWith('.framework');
      if (!isXcframework && !isFramework) {
        fail('expected a vendored .xcframework or .framework, found $binary.');
      }
      final name = p.basenameWithoutExtension(binary);
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
        fail('invalid framework module name "$name".');
      }
      if (products.contains(name)) {
        fail('more than one vendored framework is named "$name".');
      }
      final path = 'Frameworks/$name.xcframework';
      final directory = fileSystem.directory(p.join(root, binary));
      PodFrameworkSlice? slice;
      if (isFramework) {
        final executable = fileSystem.file(p.join(directory.path, name));
        if (!executable.existsSync()) fail('missing $binary/$name.');
        try {
          slice = PodFrameworkSlice.read(await executable.readAsBytes());
        } on FormatException catch (error) {
          fail('cannot use $binary: ${error.message}.');
        }
        await write(
          p.join(path, 'Info.plist'),
          slice.xcframeworkInfoPlist(name),
        );
      } else if (!fileSystem
          .file(p.join(directory.path, 'Info.plist'))
          .existsSync()) {
        fail('missing $binary/Info.plist.');
      }
      final contents = slice == null
          ? path
          : p.join(path, slice.libraryIdentifier, '$name.framework');
      await for (final entry in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entry is Link) {
          fail('unsupported symlink in $binary: ${entry.path}.');
        }
        if (entry is File) {
          final relative = p.relative(entry.path, from: directory.path);
          if (slice != null && relative == name) continue;
          await copy(p.join(binary, relative), p.join(contents, relative));
        }
      }
      if (slice != null) {
        final executable = fileSystem.file(p.join(destination, contents, name));
        await executable.parent.create(recursive: true);
        await executable.writeAsBytes(slice.bytes);
      }
      targets.add(
        '.binaryTarget(name: ${_quote(name)}, path: ${_quote(path)})',
      );
      dependencies.add(_quote(name));
      products.add(name);
    }

    // SwiftPM cannot build a Clang target that imports its own Swift target.
    // Replace only the conventional single-method Flutter registration shim.
    String? alias;
    if (swift.isNotEmpty &&
        pluginClass != null &&
        RegExp(r'^\w+$').hasMatch(pluginClass)) {
      for (final file in clang.toList()) {
        if (p.basename(file) != '$pluginClass.m') continue;
        final text = await fileSystem.file(p.join(root, file)).readAsString();
        final body = text
            .replaceAll(
              RegExp(r'/\*[\s\S]*?\*/|//[^\n]*|^\s*#[^\n]*', multiLine: true),
              '',
            )
            .replaceAll(RegExp(r'\s+'), '');
        final match = RegExp(
          '^@implementation$pluginClass'
          r'\+\(void\)registerWithRegistrar:\((?:id<FlutterPluginRegistrar>|NSObject<FlutterPluginRegistrar>\*)\)(\w+)\{\[(\w+)registerWithRegistrar:\1\];\}@end$',
        ).firstMatch(body);
        if (match == null) continue;
        // The removed umbrella header exported Flutter and UIKit to every
        // Swift file. Preserve that visibility and the implementation's iOS
        // availability both here and at the generated registration call.
        final implementation = match[2]!;
        final scanner = PluginClassAvailabilityScanner(implementation);
        for (final source in swift) {
          scanner.scan(fileSystem.file(p.join(root, source)));
        }
        alias = [
          '@_exported import Flutter',
          '@_exported import UIKit',
          if (scanner.requiredVersion case final version?)
            '@available(iOS $version, *)',
          'public typealias $pluginClass = $implementation',
        ].join('\n');
        clang.remove(file);
        headers.removeWhere((h) => p.basename(h) == '$pluginClass.h');
      }
    }
    final hasClang = clang.isNotEmpty || headers.isNotEmpty;
    final clangName = swift.isEmpty ? module : '${module}ObjC';
    final links = _linkSettings(spec);
    if (hasClang) {
      final base = p.join('Sources', clangName);
      for (final file in [...clang, ...headers]) {
        if (swift.isNotEmpty &&
            (file.endsWith('.m') || file.endsWith('.mm')) &&
            (await fileSystem.file(p.join(root, file)).readAsString()).contains(
              '-Swift.h',
            )) {
          fail(
            'mixed target $file imports a generated Swift header, creating a cyclic dependency.',
          );
        }
        await copy(file, p.join(base, 'src', file));
      }
      if (clang.isEmpty) {
        await write(p.join(base, 'empty.c'), '// Header-only pod.\n');
      }
      final map = StringBuffer('module $clangName {\n');
      final exported = <String>{};
      for (final file in headers) {
        if (private.contains(file) ||
            (spec.publicHeaders.isNotEmpty && !public.contains(file))) {
          continue;
        }
        final mapping = spec.headerMappingsDir;
        final relative = mapping == null
            ? p.basename(file)
            : p.relative(file, from: mapping);
        if (p.isAbsolute(relative) || p.split(relative).contains('..')) {
          fail('$file is outside header_mappings_dir $mapping.');
        }
        for (final prefix in {'', module, ?spec.headerDir}) {
          if (prefix.contains(RegExp(r'[/\\:]')) || prefix == '..') {
            fail('invalid header_dir $prefix.');
          }
          final path = p.join(prefix, relative);
          if (!exported.add(path)) fail('duplicate public header $path.');
          final include = p.relative(
            p.join(base, 'src', file),
            from: p.dirname(p.join(base, 'include', path)),
          );
          await write(
            p.join(base, 'include', path),
            '#include ${_quote(_unix(include))}\n',
          );
        }
        map.writeln('  header ${_quote('../src/${_unix(file)}')}');
      }
      map.write('  export *\n}\n');
      await write(p.join(base, 'include', 'module.modulemap'), map.toString());
      final settings = _clangSettings(spec, headers, clang);
      targets.add(
        '.target(name: "$clangName", dependencies: $dependencies, publicHeadersPath: "include", cSettings: $settings, linkerSettings: $links)',
      );
      dependencies.add('"$clangName"');
      products.add(clangName);
    }
    if (swift.isNotEmpty || !products.contains(module)) {
      if (swift.isEmpty &&
          products.isEmpty &&
          (spec.sourceFiles.isNotEmpty || pluginClass != null)) {
        fail('no supported source files matched ${spec.sourceFiles}.');
      }
      for (final file in swift) {
        await copy(file, p.join('Sources', module, 'src', file));
      }
      if (hasClang || alias != null || swift.isEmpty) {
        await write(
          p.join('Sources', module, 'PodExports.swift'),
          [
            if (hasClang) '@_exported import $clangName',
            if (swift.isEmpty)
              for (final name in products) '@_exported import $name',
            ?alias,
            '',
          ].join('\n'),
        );
      }
      final conditions = {
        'COCOAPODS',
        ..._words(spec.xcconfig['SWIFT_ACTIVE_COMPILATION_CONDITIONS']),
      };
      for (final name in conditions) {
        if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
          fail('invalid Swift compilation condition "$name".');
        }
      }
      final settings = [
        for (final name in conditions) '.define(${_quote(name)})',
      ];
      targets.add(
        '.target(name: "$module", dependencies: $dependencies, swiftSettings: $settings, linkerSettings: $links)',
      );
      products.add(module);
    }
    final packages = [
      for (final name in dependencyPackages)
        '.package(name: ${_quote(name)}, path: ${_quote('../$name')})',
    ];
    // A pod can specify a compiler release (e.g. 5.9), but swiftc expects a
    // language mode (5).
    final version = spec.swiftVersion ?? spec.xcconfig['SWIFT_VERSION'];
    var language = '';
    if (swift.isNotEmpty && version != null) {
      final mode = AppleNativeHelpers.normalizeSwiftVersion(version);
      if (!AppleNativeHelpers.swiftLanguageModes.contains(mode)) {
        fail('unsupported Swift version "$version".');
      }
      language = ',\n    swiftLanguageVersions: [.version("$mode")]';
    }
    await write('Package.swift', '''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: ${_quote(packageName)},
    platforms: [.iOS(${_quote(spec.deploymentTarget ?? '12.0')})],
    products: [.library(name: ${_quote(_product(packageName))}, targets: ${products.map(_quote).toList()})],
    dependencies: $packages,
    targets: [
        ${targets.join(',\n        ')}
    ]$language
)
''');
  } on FileSystemException catch (e) {
    fail('could not stage package: $e');
  }
}

List<String> _linkSettings(PodSpec spec) => [
  for (final framework in spec.frameworks)
    if (framework != 'Flutter') '.linkedFramework(${_quote(framework)})',
  for (final library in spec.libraries) '.linkedLibrary(${_quote(library)})',
  for (final framework in spec.weakFrameworks)
    '.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", ${_quote(framework)}])',
];

Iterable<String> _words(String? value) => (value ?? '')
    .split(RegExp(r'\s+'))
    .where(
      (word) =>
          word.isNotEmpty && word != r'$(inherited)' && word != r'${inherited}',
    );

// Podspecs can come from the network. Never pass through arbitrary driver
// options such as response files, host plugins, output paths or linker flags.
final _supportedClangFlag = RegExp(
  r'^-(?:D[A-Za-z_]\w*(?:=[^\s\x00]+)?|U[A-Za-z_]\w*|W[\w=-]+|w|'
  'std=[A-Za-z0-9+]+|f(?:no-)?(?:objc-arc|objc-weak|blocks|exceptions|'
  'objc-exceptions|rtti|modules|strict-aliasing|omit-frame-pointer)|'
  r'fvisibility=(?:hidden|default)|O[0-3sz])$',
);

List<String> _clangSettings(
  PodSpec spec,
  Set<String> headers,
  List<String> clang,
) {
  final flags = [
    if (clang.any((s) => s.endsWith('.m') || s.endsWith('.mm')))
      if (spec.requiresArc) '-fobjc-arc' else '-fno-objc-arc',
    for (final flags in spec.compilerFlags) ..._words(flags),
    ..._words(spec.xcconfig['OTHER_CFLAGS']),
    for (final macro in SwiftBuildHelpers.splitSettingList(
      spec.xcconfig['GCC_PREPROCESSOR_DEFINITIONS'],
    ))
      '-D$macro',
  ];
  for (final flag in flags) {
    if (!_supportedClangFlag.hasMatch(flag)) {
      throw FlutterBuildError(
        'Pod ${spec.name}: unsupported compiler flag "$flag".',
      );
    }
  }
  return [
    '.define("COCOAPODS", to: "1")',
    for (final dir in {
      'src',
      for (final file in headers) p.dirname(p.join('src', file)),
    })
      '.headerSearchPath(${_quote(_unix(dir))})',
    if (flags.isNotEmpty) '.unsafeFlags(${flags.map(_quote).toList()})',
  ];
}
