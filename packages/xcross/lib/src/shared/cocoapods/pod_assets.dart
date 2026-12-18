// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/cocoapods/pod_aggregate.dart';
import 'package:xcross/src/shared/cocoapods/pod_resources.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:yaml/yaml.dart';

/// The selected aggregate's copy phase, not every bundle in Pods.xcodeproj.
@internal
({List<SwiftPmResourceBundle> bundles, List<SwiftPmBundleResource> resources})
podAssets({
  required HostFileSystemInterface fileSystem,
  required String directory,
  required String appTarget,
  required String configuration,
  required String minimumOs,
  String enginePod = 'Flutter',
}) {
  _validate(appTarget);
  _validate(configuration);
  final root = p.normalize(p.absolute(directory));
  final pods = p.join(root, 'Pods');
  final projectFile = fileSystem.file(
    p.join(pods, 'Pods.xcodeproj', 'project.pbxproj'),
  );
  late final project = PbxProject.parse(
    projectFile.readAsStringSync(),
    projectDirectory: pods,
  );
  final selected = projectFile.existsSync()
      ? podAggregate(project, appTarget)
      : null;
  final aggregate = selected?.string('name') ?? 'Pods-$appTarget';
  _validate(aggregate);
  final support = p.join(pods, 'Target Support Files', aggregate);
  final base = p.join(support, '$aggregate-resources');
  final list = fileSystem.file('$base-$configuration-input-files.xcfilelist');
  final script = fileSystem.file('$base.sh');
  final copyInputs = list.existsSync()
      ? list.readAsLinesSync()
      : _scriptInputs(script, configuration);
  late final developmentRoots = _developmentRoots(fileSystem, root);
  SwiftPmBundleResource resource(String path, Set<String> names) {
    final source = p.normalize(path);
    final base = p.isWithin(root, source)
        ? root
        : _developmentRoot(fileSystem, developmentRoots, source);
    if (base == null) throw XcrossError('Invalid CocoaPods resource: $path');
    return _resource(fileSystem, base, source, names);
  }

  final resources = <SwiftPmBundleResource>[];
  final bundles = <SwiftPmResourceBundle>[];
  final occupied = {...reservedPodResourceNames, appTarget.toLowerCase()};
  // With use_frameworks! CocoaPods puts assets in each dynamic framework's
  // resources phase, not in the host copy phase. We archive these targets,
  // so their assets must move to the host. A previous static installation
  // can leave obsolete file lists in Target Support Files.
  final inputs = <String>{};
  var hasDynamic = false;
  var hasStatic = false;
  if (selected != null) {
    final built = p.join(pods, '.xcross-pod-products');
    for (final id in project.topologicalBuildOrder(selected.id)) {
      final target = project.targetById(id)!;
      final name = target.string('name');
      if (id == selected.id ||
          name == enginePod ||
          project.productTypeOf(target) == PbxProductType.bundle) {
        continue;
      }
      if (project.productTypeOf(target) != PbxProductType.framework ||
          project.buildSettings(
                target,
                preferredConfiguration: configuration,
              )['MACH_O_TYPE'] ==
              'staticlib') {
        hasStatic = true;
        continue;
      }
      hasDynamic = true;
      for (final path in project.resourcesForTarget(
        id,
        builtProductsDir: built,
      )) {
        if (p.isWithin(built, path)) {
          inputs.add('\${BUILT_PRODUCTS_DIR}/$name/${p.basename(path)}');
        } else {
          resources.add(resource(path, occupied));
        }
      }
    }
  }
  if (!hasDynamic || hasStatic) inputs.addAll(copyInputs);
  for (final input in inputs) {
    if (input.trim().isEmpty || input.startsWith('#')) continue;
    final parts = input.split('/');
    final variable = parts.removeAt(0);
    if (parts.isEmpty) throw XcrossError('Invalid CocoaPods input: $input');
    if (variable == r'${PODS_ROOT}' || variable == r'$(PODS_ROOT)') {
      // Development pods are commonly siblings of Pods/.
      for (final part in parts.skipWhile((part) => part == '..')) {
        _validate(part);
      }
      final source = p.normalize(p.joinAll([pods, ...parts]));
      if (source == '$base.sh') continue;
      resources.add(resource(source, occupied));
      continue;
    }
    if (!const {
          r'${PODS_CONFIGURATION_BUILD_DIR}',
          r'$(PODS_CONFIGURATION_BUILD_DIR)',
          r'${BUILT_PRODUCTS_DIR}',
          r'$(BUILT_PRODUCTS_DIR)',
        }.contains(variable) ||
        !parts.last.endsWith('.bundle')) {
      throw XcrossError('Unsupported CocoaPods resource: $input');
    }
    for (final part in parts) {
      _validate(part);
    }
    final name = parts.last;
    final identity = p.basenameWithoutExtension(name);
    _validate(identity);
    _claim(occupied, name);
    final matches = project.nativeTargets.where(
      (target) =>
          project.productTypeOf(target) == PbxProductType.bundle &&
          project.object(target.string('productReference'))?.string('path') ==
              name,
    );
    final owner = parts.length > 1 ? parts[parts.length - 2] : identity;
    final target = matches.length == 1
        ? matches.single
        : matches
              .where((t) => t.string('name') == '$owner-$identity')
              .singleOrNull;
    if (target == null) {
      throw XcrossError('Cannot resolve CocoaPods bundle: $input');
    }
    // The embedder also reads files from existing products. Only use sources.
    final product = p.join(pods, '.xcross-pod-products', name);
    if (fileSystem.directory(product).existsSync()) {
      throw XcrossError('Unexpected CocoaPods product: $product');
    }
    final names = {...reservedPodResourceNames};
    bundles.add(
      SwiftPmResourceBundle(
        bundlePath: product,
        packageIdentity: identity,
        targetName: owner,
        minimumOsVersion: minimumOs,
        resources: [
          for (final path in project.resourcesForTarget(target.id))
            resource(path, names),
        ],
      ),
    );
  }
  return (bundles: bundles, resources: resources);
}

// CocoaPods resolves symlinked development pods to physical paths in the
// generated project. Accept only the local roots named in the install lock.
Set<String> _developmentRoots(HostFileSystemInterface fs, String root) {
  final lock = fs.file(p.join(root, 'Pods', 'Manifest.lock'));
  if (!lock.existsSync()) return const {};
  final data = loadYaml(lock.readAsStringSync());
  if (data is! YamlMap) return const {};
  final sources = data['EXTERNAL SOURCES'];
  if (sources is! YamlMap) return const {};
  final roots = <String>{};
  for (final fields in sources.values) {
    if (fields is! YamlMap) continue;
    final local = fields[':path'];
    if (local is! String || local.isEmpty) continue;
    final dir = fs.directory(p.normalize(p.join(root, local)));
    if (!dir.existsSync()) continue;
    roots.add(dir.resolveSymbolicLinksSync());
  }
  return roots;
}

// Match both sides in the filesystem's namespace. A generated path may use
// an 8.3 alias while the lockfile resolves to an extended or UNC path. Keep
// the original spelling for the link checks inside the development root.
String? _developmentRoot(
  HostFileSystemInterface fs,
  Set<String> roots,
  String source,
) {
  if (roots.isEmpty) return null;
  for (var dir = p.dirname(source); ; dir = p.dirname(dir)) {
    final candidate = fs.directory(dir);
    if (!candidate.existsSync()) return null;
    if (roots.contains(candidate.resolveSymbolicLinksSync())) return dir;
    if (dir == p.dirname(dir)) return null;
  }
}

// Older Xcode projects inline the same inputs in the copy script. Never run it.
Iterable<String> _scriptInputs(File script, String configuration) sync* {
  if (!script.existsSync()) return;
  var selected = false;
  final install = RegExp(r'^install_resource "([^"]+)"$');
  for (final raw in script.readAsLinesSync()) {
    final line = raw.trim();
    if (line.startsWith(r'if [[ "$CONFIGURATION" == ')) {
      selected = line == 'if [[ "\$CONFIGURATION" == "$configuration" ]]; then';
    } else if (line == 'fi') {
      selected = false;
    } else if (selected && line.startsWith('install_resource ')) {
      final match = install.firstMatch(line);
      if (match == null) {
        throw XcrossError('Invalid CocoaPods input: $line');
      }
      yield match[1]!;
    }
  }
}

void _validate(String name) {
  if (name.trim().isEmpty ||
      name.endsWith('.') ||
      name.endsWith(' ') ||
      name.contains(RegExp(r'[\\/:*?"<>|\x00-\x1f]')) ||
      RegExp(
        r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
        caseSensitive: false,
      ).hasMatch(name)) {
    throw XcrossError('Invalid CocoaPods resource name: $name');
  }
}

void _claim(Set<String> names, String path) {
  if (!names.add(path.toLowerCase())) {
    throw XcrossError('CocoaPods resource collision: $path');
  }
}

SwiftPmBundleResource _resource(
  HostFileSystemInterface fs,
  String root,
  String path,
  Set<String> names,
) {
  if (!p.isWithin(root, path) || fs.link(path).existsSync()) {
    throw XcrossError('Invalid CocoaPods resource: $path');
  }
  var ancestor = root;
  final plugins = p.join(root, '.symlinks', 'plugins');
  for (final part in p.split(p.relative(path, from: root))) {
    _validate(part);
    // Flutter links each development pod into .symlinks/plugins/.
    final plugin = ancestor == plugins;
    ancestor = p.join(ancestor, part);
    if (!plugin && ancestor != path && fs.link(ancestor).existsSync()) {
      throw XcrossError('Link in CocoaPods resource: $ancestor');
    }
  }
  final dir = fs.directory(path);
  if (dir.existsSync()) {
    for (final child in dir.listSync(recursive: true, followLinks: false)) {
      if (child is Link) {
        throw XcrossError('Link in CocoaPods resource: ${child.path}');
      }
      _validate(p.basename(child.path));
    }
  } else if (!fs.file(path).existsSync()) {
    throw XcrossError('Missing CocoaPods resource: $path');
  }
  final parent = p.basename(p.dirname(path));
  final name = p.basename(path);
  final relative = parent.toLowerCase().endsWith('.lproj')
      ? p.join(parent, name)
      : name;
  _claim(names, relative);
  final compiled = switch (p.extension(name).toLowerCase()) {
    '.xib' => '.nib',
    '.storyboard' => '.storyboardc',
    _ => null,
  };
  if (compiled != null) _claim(names, p.setExtension(relative, compiled));
  return SwiftPmBundleResource(source: path, relative: relative);
}
