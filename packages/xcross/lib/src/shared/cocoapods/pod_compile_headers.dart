// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

part of 'pod_build.dart';

final _publicHeadersPath = RegExp(
  r'^\$[({]PUBLIC_HEADERS_FOLDER_PATH[)}](?:/(.*))?$',
);

final _objcHeader = RegExp(
  r'^[ \t]*(?:#[ \t]*import\b|@(?:import|interface|protocol|class)\b)',
  multiLine: true,
);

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
  List<PbxCopyFilesPhase> copyPhases,
  String? moduleMap,
  bool swift, {
  required Set<String> sdkHeaders,
  required bool distribution,
}) {
  final dir = paths.join(include, module);
  fs.directory(dir).createSync(recursive: true);
  // Real headers by forwarder name, relative to the module folder.
  final staged = <String, String>{};
  void forward(String path, [String subdirectory = '.']) {
    final header = fs.file(
      paths.normalize(paths.join(dir, subdirectory, paths.basename(path))),
    );
    staged[paths.split(paths.relative(header.path, from: dir)).join('/')] =
        path;
    header.parent.createSync(recursive: true);
    // Objective-C headers rely on #import instead of include guards, and one
    // may be reached both here and by its real path. C headers and .inc files
    // may be meant to be included repeatedly.
    final target = fs.file(path);
    // Latin-1 because older pods have headers that are not valid UTF-8.
    final objc =
        target.existsSync() &&
        _objcHeader.hasMatch(latin1.decode(target.readAsBytesSync()));
    header.writeAsStringSync(
      '#${objc ? 'import' : 'include'} "${path.replaceAll(r'\', '/')}"\n',
    );
  }

  // A classic ObjC plugin shim can import <Pod/Pod-Swift.h> during this
  // same request: NativeTargetCompiler runs swiftc before the clang units.
  if (swift) {
    forward(paths.join(work, 'generated-headers', '$module-Swift.h'));
    // It gets a submodule of its own once the pod is compiled.
    staged.clear();
  }
  final exposed = <String>[];
  for (final header in headers) {
    if (header.role == PbxHeaderRole.private) continue;
    final name = paths.basename(header.resolvedPath);
    // Xcode does not copy project headers. Tolerate imports of them, unless
    // that would keep the whole folder from being searched for <Name.h>.
    if (header.role == PbxHeaderRole.project &&
        sdkHeaders.contains(name.toLowerCase())) {
      continue;
    }
    forward(header.resolvedPath);
    exposed.add(name);
  }
  // With header_mappings_dir, CocoaPods copies public headers into nested
  // folders and its umbrella imports them by that path. Last, so they win over
  // a flattened project header of the same name.
  for (final phase in copyPhases) {
    final match = _publicHeadersPath.firstMatch(phase.dstPath);
    if (match == null) continue;
    for (final file in phase.files) {
      if (file.resolvedPath case final path?) forward(path, match[1] ?? '.');
    }
  }
  // Swift's separate .swiftinterface compilation needs to discover the
  // underlying Clang module by directory, not just -fmodule-map-file.
  final mapPath = paths.join(
    dir,
    distribution ? 'module.modulemap' : '$module.modulemap',
  );
  final map = fs.file(mapPath);
  if (moduleMap != null && moduleMap.isNotEmpty) {
    final sourcePath = paths.join(root, moduleMap);
    final source = fs.file(sourcePath);
    if (source.existsSync()) {
      final text = source.readAsStringSync();
      if (!text.contains('framework module')) return sourcePath;
      // Framework maps search Headers/ in an enclosing framework. Use
      // sibling headers instead when building the framework as an archive.
      for (final match in RegExp(r'header\s+"([^"/\\]+)"').allMatches(text)) {
        final name = match[1]!;
        final path = paths.join(paths.dirname(sourcePath), name);
        if (!fs.file(path).existsSync()) continue;
        // CocoaPods' generated umbrella uses quoted sibling imports. A
        // forwarding include would resolve those in Target Support Files
        // instead of the flattened public headers, breaking dependent pods.
        if (name.endsWith('-umbrella.h')) {
          fs.file(path).copySync(paths.join(dir, name));
          staged[name] = path;
        } else {
          forward(path);
        }
      }
      map.writeAsStringSync(
        mergeInferredSubmodules(
          text.replaceAll('framework module', 'module'),
          module: module,
          staged: staged,
          fileSystem: fs,
          paths: paths,
        ),
      );
      return mapPath;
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
  return mapPath;
}
