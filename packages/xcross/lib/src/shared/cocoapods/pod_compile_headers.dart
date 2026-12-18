// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

part of 'pod_build.dart';

/// Recreate Xcode's flattened framework header layout without symlinks.
/// Forwarding headers preserve quoted includes relative to the source file.
String? _prepareHeaders(
  HostFileSystemInterface fs,
  p.Context paths,
  String root,
  String include,
  String module,
  String work,
  List<PbxHeaderFile> headers,
  String? moduleMap,
  bool swift, {
  required bool distribution,
}) {
  final dir = paths.join(include, module);
  fs.directory(dir).createSync(recursive: true);
  void forward(String path) {
    final header = fs.file(paths.join(dir, paths.basename(path)));
    header.writeAsStringSync('#include "${path.replaceAll(r'\', '/')}"\n');
  }

  // A classic ObjC plugin shim can import <Pod/Pod-Swift.h> during this
  // same request: NativeTargetCompiler runs swiftc before the clang units.
  if (swift) forward(paths.join(work, 'generated-headers', '$module-Swift.h'));
  final exposed = <String>[];
  for (final header in headers) {
    if (header.role == PbxHeaderRole.private) continue;
    forward(header.resolvedPath);
    exposed.add(paths.basename(header.resolvedPath));
  }
  // Swift's separate .swiftinterface compilation needs to discover the
  // underlying Clang module by directory, not just -fmodule-map-file.
  final map = fs.file(
    paths.join(dir, distribution ? 'module.modulemap' : '$module.modulemap'),
  );
  if (moduleMap != null && moduleMap.isNotEmpty) {
    final source = fs.file(paths.join(root, moduleMap));
    if (source.existsSync()) {
      final text = source.readAsStringSync();
      if (!text.contains('framework module')) return source.path;
      // Framework maps search Headers/ in an enclosing framework. Use
      // sibling headers instead when building the framework as an archive.
      for (final match in RegExp(r'header\s+"([^"/\\]+)"').allMatches(text)) {
        final name = match[1]!;
        final path = paths.join(source.parent.path, name);
        if (!fs.file(path).existsSync()) continue;
        // CocoaPods' generated umbrella uses quoted sibling imports. A
        // forwarding include would resolve those in Target Support Files
        // instead of the flattened public headers, breaking dependent pods.
        if (name.endsWith('-umbrella.h')) {
          fs.file(path).copySync(paths.join(dir, name));
        } else {
          forward(path);
        }
      }
      map.writeAsStringSync(text.replaceAll('framework module', 'module'));
      return map.path;
    }
  }
  if (exposed.isEmpty) return null;
  map.writeAsStringSync(
    [
      'module $module {',
      for (final name in exposed) '  header "$name"',
      '  export *',
      '}',
    ].join('\n'),
  );
  return map.path;
}
