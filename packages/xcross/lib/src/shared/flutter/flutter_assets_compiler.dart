// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;
import 'package:standard_message_codec/standard_message_codec.dart';
import 'package:xcross/src/shared/flutter/build/flutter_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/build/icon_tree_shaker.dart';
import 'package:xcross/src/shared/flutter/build/impeller_shader_compiler.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/models/internal/resolved_flutter_asset.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_info_reader.dart';
import 'package:xcross/src/shared/packages/package_config_resolver.dart';

@internal
final class FlutterAssetsCompiler {
  FlutterAssetsCompiler({
    required this.fileSystem,
    required this.paths,
    required this.projectRoot,
    required this.flutterRoot,
    this.flavor,
    this.assembledFonts,
    this.assetSection,
  }) : packageConfigs = PackageConfigResolver(
         fileSystem: fileSystem,
         paths: paths,
       );
  final PackageConfigResolver packageConfigs;
  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final String projectRoot;
  final String flutterRoot;

  /// `--flavor`, which selects flavored asset and shader entries.
  final String? flavor;

  /// Optional pre-subsetted fonts and additional pubspec asset section.
  final String? assembledFonts;
  final String? assetSection;

  /// Fragment programs Flutter bundles for every app, as asset key to the
  /// framework source, mirroring flutter_tools' `_getFrameworkShaders`.
  @visibleForTesting
  Map<String, String> frameworkShaders() {
    final library = paths.join(
      flutterRoot,
      'packages',
      'flutter',
      'lib',
      'src',
    );
    final candidates = {
      'shaders/ink_sparkle.frag': [
        paths.join(library, 'material', 'shaders', 'ink_sparkle.frag'),
      ],
      'shaders/stretch_effect.frag': [
        paths.join(library, 'widgets', 'shaders', 'stretch_effect.frag'),
        paths.join(library, 'material', 'shaders', 'stretch_effect.frag'),
      ],
    };
    return {
      for (final MapEntry(:key, :value) in candidates.entries)
        if (value.where((path) => fileSystem.file(path).existsSync())
            case final sources when sources.isNotEmpty)
          key: sources.first,
    };
  }

  Future<void> bundle<T extends PlatformHostInterface>({
    required String assetsDir,
    required String appDill,
    required String vmSnapshotData,
    required String isolateSnapshotData,
    required PubspecInfo pubspec,
    required FlutterAssetTransformer<T> transformer,
    required ImpellerShaderCompiler<T> shaders,
    IconTreeShaker<T>? icons,
    bool precompiled = false,
  }) async {
    if (!precompiled) {
      await _copyDataAssets(
        assetsDir,
        vmSnapshotData,
        isolateSnapshotData,
        appDill,
      );
    }
    final manifest = await copyPubspecAssets(
      assetsDir,
      pubspec,
      transformer: transformer,
    );
    final fonts = await copyFonts(assetsDir, pubspec);
    await compileShaders(
      assetsDir,
      pubspec,
      shaders,
      manifest,
      transformer: transformer,
    );
    await icons?.shake(
      assetsDir: assetsDir,
      appDill: appDill,
      fontManifest: fonts,
    );
    writeManifests(assetsDir, manifest, fonts);
  }

  /// Compile the framework shaders and every `shaders:` entry of the app and
  /// its dependencies. Declared shaders join [manifest], as in flutter_tools.
  @visibleForTesting
  Future<void> compileShaders<T extends PlatformHostInterface>(
    String assetsDir,
    PubspecInfo pubspec,
    ImpellerShaderCompiler<T> compiler,
    Map<String, List<String>> manifest, {
    required FlutterAssetTransformer<T> transformer,
  }) async {
    final sources = <String, ResolvedFlutterAsset>{};
    Future<void> declare(PubspecInfo info, String root, String? package) async {
      final owner = package == null ? 'pubspec.yaml' : '$package/pubspec.yaml';
      for (final shader in info.shaders) {
        if (!shader.appliesTo(flavor: flavor, platform: 'ios')) continue;
        _rejectShaderAsset(info, shader.path, owner);
        final asset = await _resolveEntry(
          shader.path,
          root,
          package,
          transformers: shader.transformers,
          canReuseAssembly: shader.platforms.isEmpty && shader.flavors.isEmpty,
        );
        if (!fileSystem.file(asset.source).existsSync()) {
          throw FlutterBuildError('$owner: shader not found: ${asset.key}');
        }
        sources[asset.key] = asset;
        manifest[asset.key] = [asset.key];
      }
    }

    await declare(pubspec, projectRoot, null);
    for (final package in await _dependencyPubspecs(pubspec)) {
      await declare(package.info, package.root, package.name);
    }
    for (final MapEntry(:key, :value) in frameworkShaders().entries) {
      sources.putIfAbsent(
        key,
        () => ResolvedFlutterAsset(key: key, source: value),
      );
    }
    for (final asset in sources.values) {
      await transformer.process(
        asset,
        shader: true,
        consume: (input) => compiler.compile(
          source: input,
          includeDirectory: paths.dirname(asset.source),
          output: paths.joinAll([
            assetsDir,
            ...encodedAssetPath(asset.key).split('/'),
          ]),
        ),
      );
    }
  }

  static void _rejectShaderAsset(
    PubspecInfo pubspec,
    String shader,
    String owner,
  ) {
    for (final asset in pubspec.assets) {
      if (asset == shader) {
        throw FlutterBuildError(
          '$owner: shader "$shader" is also defined as an asset. Shaders '
          'should only be defined in the "shaders" section of the '
          'pubspec.yaml, not in the "assets" section.',
        );
      }
      if (asset.endsWith('/') && shader.startsWith(asset)) {
        throw FlutterBuildError(
          '$owner: shader "$shader" is included in the asset directory '
          '"$asset". Shaders should only be defined in the "shaders" section '
          'of the pubspec.yaml, not in the "assets" section.',
        );
      }
    }
  }

  /// Resolve a pubspec path [entry] declared by [package] (`null` for the
  /// app) rooted at [root] into its bundle key and source file.
  ///
  /// Mirrors flutter_tools' `_resolvePackageAsset`: an entry spelled
  /// `packages/<pkg>/<path>` that is not a file under [root] names `<path>`
  /// inside `<pkg>`'s `lib/` directory and keeps its key verbatim (e.g.
  /// material_ui's `packages/material_ui/shaders/ink_sparkle.frag`).
  Future<ResolvedFlutterAsset> _resolveEntry(
    String entry,
    String root,
    String? package, {
    List<PubspecAssetTransformer> transformers = const [],
    bool canReuseAssembly = true,
  }) async {
    final segments = p.url.split(entry);
    final local = paths.joinAll([root, ...segments]);
    final directory = entry.endsWith('/');
    if (segments.length >= (directory ? 2 : 3) &&
        segments.first == 'packages' &&
        !(directory ? fileSystem.directory(local) : fileSystem.file(local))
            .existsSync()) {
      final config = await _packageConfig();
      final target = config[segments[1]]?.packageUriRoot;
      if (target != null && target.scheme == 'file') {
        return ResolvedFlutterAsset(
          key: entry,
          source: paths.joinAll([paths.fromUri(target), ...segments.skip(2)]),
          transformers: transformers,
          canReuseAssembly: canReuseAssembly,
        );
      }
    }
    return ResolvedFlutterAsset(
      key: package == null ? entry : p.url.join('packages', package, entry),
      source: local,
      transformers: transformers,
      canReuseAssembly: canReuseAssembly,
    );
  }

  PackageConfig? _cachedPackageConfig;

  Future<PackageConfig> _packageConfig() async =>
      _cachedPackageConfig ??= await loadPackageConfig(
        fileSystem.file(await packageConfigs.require(projectRoot)),
      );

  Future<void> _copyDataAssets(
    String assetsDir,
    String vmSnapshotData,
    String isolateSnapshotData,
    String appDill,
  ) async {
    // kernel_blob.bin — Dart kernel for JIT execution.
    await fileSystem
        .file(appDill)
        .copy(paths.join(assetsDir, 'kernel_blob.bin'));
    // Snapshot data files (name remap: .bin suffix dropped, stem changed).
    await fileSystem
        .file(vmSnapshotData)
        .copy(paths.join(assetsDir, 'vm_snapshot_data'));
    await fileSystem
        .file(isolateSnapshotData)
        .copy(paths.join(assetsDir, 'isolate_snapshot_data'));
  }

  /// Copy the `flutter: assets:` entries of the app and of every transitive
  /// dependency into `flutter_assets/`, and build the `AssetManifest` map of
  /// asset key to variant keys, sorted by key.
  ///
  /// Mirrors flutter_tools' `ManifestAssetBundle.build`: directory entries are
  /// non-recursive, `<n>x/` sibling directories hold resolution variants,
  /// `flavors:`/`platforms:` filter entries, and font files join the manifest.
  /// Dependency entries get `packages/<name>/` keys.
  @visibleForTesting
  Future<Map<String, List<String>>>
  copyPubspecAssets<T extends PlatformHostInterface>(
    String assetsDir,
    PubspecInfo pubspec, {
    required FlutterAssetTransformer<T> transformer,
  }) async {
    final variants = <String, List<ResolvedFlutterAsset>>{};
    await _collectAssets(variants, pubspec, projectRoot, null);
    for (final package in await _dependencyPubspecs(pubspec)) {
      await _collectAssets(variants, package.info, package.root, package.name);
    }
    // Explicit variants can overlap directory entries. Resolve them in
    // declaration order, then run only the final chain for each bundle key.
    final outputs = {
      for (final files in variants.values)
        for (final file in files) file.key: file,
    };
    for (final file in outputs.values) {
      await transformer.process(
        file,
        consume: (input) => _copyAssetFile(input, assetsDir, file.key),
      );
    }
    return {
      for (final key in variants.keys.toList()..sort())
        key: [for (final file in variants[key]!) file.key],
    };
  }

  Future<void> _collectAssets(
    Map<String, List<ResolvedFlutterAsset>> result,
    PubspecInfo info,
    String root,
    String? package,
  ) async {
    final owner = package == null ? 'pubspec.yaml' : '$package/pubspec.yaml';
    final directories = <String, List<String>>{};
    void addFile(ResolvedFlutterAsset asset) {
      final files = [
        if (fileSystem.file(asset.source).existsSync()) asset,
        // A variant is always one scale directory below the primary file.
        // Directory listings can have a Windows long-path prefix that the
        // declared source lacks, so don't relativize one against the other.
        for (final file in _variantFiles(asset.source, directories))
          ResolvedFlutterAsset(
            key: p.url.normalize(
              p.url.join(
                p.url.dirname(asset.key),
                paths.basename(paths.dirname(file)),
                paths.basename(file),
              ),
            ),
            source: file,
            transformers: asset.transformers,
            canReuseAssembly: asset.canReuseAssembly,
          ),
      ];
      if (files.isEmpty) {
        throw FlutterBuildError('$owner: asset not found: ${asset.key}');
      }
      result[asset.key] = files;
    }

    for (final asset in info.assetEntries) {
      if (!asset.appliesTo(flavor: flavor, platform: 'ios')) continue;
      final resolved = await _resolveEntry(
        asset.path,
        root,
        package,
        transformers: asset.transformers,
        canReuseAssembly: asset.platforms.isEmpty && asset.flavors.isEmpty,
      );
      if (asset.isDirectory) {
        final dir = fileSystem.directory(resolved.source);
        if (!dir.existsSync()) {
          throw FlutterBuildError(
            '$owner: asset directory not found: ${asset.path}',
          );
        }
        // Non-recursive, matching flutter_tools' folder-entry semantics.
        final files = dir.listSync().whereType<File>().toList()
          ..sort((a, b) => a.path.compareTo(b.path));
        for (final file in files) {
          addFile(
            ResolvedFlutterAsset(
              key: p.url.join(resolved.key, paths.basename(file.path)),
              source: file.path,
              transformers: resolved.transformers,
              canReuseAssembly: resolved.canReuseAssembly,
            ),
          );
        }
      } else {
        addFile(resolved);
      }
    }
    for (final family in info.fonts) {
      for (final font in family.fonts) {
        final asset = await _resolveFont(font.asset, root, package);
        if (!fileSystem.file(asset.source).existsSync()) {
          throw FlutterBuildError(
            '$owner: font asset not found: ${font.asset}',
          );
        }
        result[asset.key] = [asset];
      }
    }
  }

  /// Resolution variants of [source]: same-named files in `<n>x/` sibling
  /// directories, as flutter_tools' `_AssetDirectoryCache.variantsFor`.
  List<String> _variantFiles(
    String source,
    Map<String, List<String>> directories,
  ) {
    final directory = paths.dirname(source);
    if (!fileSystem.directory(directory).existsSync()) return const [];
    final candidates = directories.putIfAbsent(directory, () {
      final variantDirs =
          fileSystem
              .directory(directory)
              .listSync()
              .whereType<Directory>()
              .where(
                (dir) => _variantDirectory.hasMatch(paths.basename(dir.path)),
              )
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      return [
        for (final dir in variantDirs)
          for (final file in dir.listSync().whereType<File>()) file.path,
      ];
    });
    final name = paths.basename(source);
    return [
      for (final candidate in candidates)
        if (paths.basename(candidate) == name) candidate,
    ];
  }

  static final _variantDirectory = RegExp(r'/?(\d+(\.\d*)?)x$');

  /// Copy `MaterialIcons-Regular.otf` (if material design is used) and any
  /// `flutter: fonts:` families, returning `FontManifest.json` descriptors.
  @visibleForTesting
  Future<List<Map<String, Object?>>> copyFonts(
    String assetsDir,
    PubspecInfo pubspec,
  ) async {
    final fonts = <Map<String, Object?>>[];
    if (pubspec.usesMaterialDesign) {
      await _copyMaterialIcons(assetsDir, fonts);
    }
    await _copyPubspecFonts(assetsDir, pubspec, fonts);
    await _copyDependencyFonts(assetsDir, pubspec, fonts);
    return fonts;
  }

  Future<void> _copyMaterialIcons(
    String assetsDir,
    List<Map<String, Object?>> fonts,
  ) async {
    final src = paths.join(
      flutterRoot,
      'bin',
      'cache',
      'artifacts',
      'material_fonts',
      'MaterialIcons-Regular.otf',
    );
    final srcExists = fileSystem.file(src).existsSync();
    if (srcExists) {
      await _copyAssetFile(src, assetsDir, 'fonts/MaterialIcons-Regular.otf');
      fonts.add(const {
        'family': 'MaterialIcons',
        'fonts': [
          {'asset': 'fonts/MaterialIcons-Regular.otf'},
        ],
      });
    }
  }

  // Font declarations are URI paths, unlike literal filenames found when
  // listing asset directories. Decode once before resolving package prefixes.
  Future<ResolvedFlutterAsset> _resolveFont(
    String entry,
    String root,
    String? package,
  ) {
    final invalid = FlutterBuildError('Invalid font asset path: $entry');
    try {
      // Preserve literal filename delimiters instead of dropping a fragment or query.
      final uri = Uri.parse(
        entry.replaceAll('#', '%23').replaceAll('?', '%3F'),
      );
      final segments = uri.pathSegments;
      if (uri.hasScheme ||
          uri.hasAuthority ||
          uri.hasAbsolutePath ||
          segments.isEmpty ||
          segments.any(
            (part) =>
                part.isEmpty ||
                part == '.' ||
                part == '..' ||
                part.contains(RegExp(r'[/\\:\x00]')),
          )) {
        throw invalid;
      }
      return _resolveEntry(segments.join('/'), root, package);
    } on FormatException {
      throw invalid;
    }
  }

  Future<void> _copyPubspecFonts(
    String assetsDir,
    PubspecInfo pubspec,
    List<Map<String, Object?>> fonts,
  ) async {
    for (final family in pubspec.fonts) {
      final descriptors = <Map<String, Object>>[];
      for (final font in family.fonts) {
        final asset = await _resolveFont(font.asset, projectRoot, null);
        final srcExists = fileSystem.file(asset.source).existsSync();
        if (!srcExists) {
          throw FlutterBuildError(
            'pubspec.yaml: font asset not found: ${font.asset}',
          );
        }
        await _copyFont(asset, assetsDir);
        descriptors.add({
          ...font.descriptor,
          'asset': encodedAssetPath(asset.key),
        });
      }
      fonts.add({'family': family.family, 'fonts': descriptors});
    }
  }

  Future<void> _copyDependencyFonts(
    String assetsDir,
    PubspecInfo pubspec,
    List<Map<String, Object?>> fonts,
  ) async {
    for (final package in await _dependencyPubspecs(pubspec)) {
      await _copyPackageFonts(assetsDir, package, fonts);
    }
  }

  /// Transitive non-dev dependencies with a `pubspec.yaml`, in the order
  /// flutter_tools' `computeTransitiveDependencies` visits them (which fixes
  /// the `FontManifest.json` order). Falls back to [pubspec]'s lock-file
  /// dependencies when `.dart_tool/package_graph.json` is missing.
  Future<List<FlutterAssetPackage>> _dependencyPubspecs(
    PubspecInfo pubspec,
  ) async {
    final packageConfig = await _packageConfig();
    final reader = PubspecInfoReader(fileSystem, paths);
    final names =
        await _transitiveDependencies(pubspec.name) ?? pubspec.dependencies;
    return [
      for (final packageName in names)
        if (packageName != pubspec.name)
          if (packageConfig[packageName] case final package?
              when package.root.scheme == 'file')
            if (paths.fromUri(package.root) case final packageRoot
                when fileSystem
                    .file(paths.join(packageRoot, 'pubspec.yaml'))
                    .existsSync())
              FlutterAssetPackage(
                name: packageName,
                root: packageRoot,
                info: reader.loadSync(packageRoot, assetSection: assetSection),
              ),
    ];
  }

  Future<List<String>?> _transitiveDependencies(String rootName) async {
    final config = await packageConfigs.require(projectRoot);
    final graphFile = fileSystem.file(
      paths.join(paths.dirname(config), 'package_graph.json'),
    );
    if (!graphFile.existsSync()) return null;
    final json = jsonDecode(graphFile.readAsStringSync());
    if (json is! Map<String, Object?>) return null;
    final dependencies = <String, List<String>>{};
    final devDependencies = <String, List<String>>{};
    for (final package in json['packages'] as List<Object?>? ?? const []) {
      if (package is! Map<String, Object?>) continue;
      final name = package['name'];
      if (name is! String) continue;
      dependencies[name] = [
        ...?(package['dependencies'] as List<Object?>?)?.whereType<String>(),
      ];
      devDependencies[name] = [
        ...?(package['devDependencies'] as List<Object?>?)?.whereType<String>(),
      ];
    }
    if (!dependencies.containsKey(rootName)) return null;
    // First pass: every package reachable through dependencies and the root's
    // dev_dependencies, in visit order.
    final order = <String>{rootName};
    final stack = [...dependencies[rootName]!, ...?devDependencies[rootName]];
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      if (!order.add(current)) continue;
      stack.addAll(dependencies[current] ?? const []);
    }
    // Second pass: drop packages only reachable through dev_dependencies.
    final runtime = <String>{};
    final visit = [rootName];
    while (visit.isNotEmpty) {
      final current = visit.removeLast();
      if (!runtime.add(current)) continue;
      visit.addAll(dependencies[current] ?? const []);
    }
    return [
      for (final name in order)
        if (name != rootName && runtime.contains(name)) name,
    ];
  }

  Future<void> _copyPackageFonts(
    String assetsDir,
    FlutterAssetPackage package,
    List<Map<String, Object?>> fonts,
  ) async {
    for (final family in package.info.fonts) {
      final descriptors = <Map<String, Object>>[];
      for (final font in family.fonts) {
        final asset = await _resolveFont(
          font.asset,
          package.root,
          package.name,
        );
        final srcExists = fileSystem.file(asset.source).existsSync();
        if (!srcExists) {
          throw FlutterBuildError(
            '${package.name}/pubspec.yaml: font asset not found: ${font.asset}',
          );
        }
        await _copyFont(asset, assetsDir);
        descriptors.add({
          ...font.descriptor,
          'asset': encodedAssetPath(asset.key),
        });
      }
      fonts.add({
        'family': 'packages/${package.name}/${family.family}',
        'fonts': descriptors,
      });
    }
  }

  Future<void> _copyFont(ResolvedFlutterAsset asset, String assetsDir) async {
    final assembled = assembledFonts;
    final source = assembled == null
        ? asset.source
        : paths.joinAll([assembled, ...encodedAssetPath(asset.key).split('/')]);
    await _copyAssetFile(source, assetsDir, asset.key);
  }

  /// Copy [src] to `assetsDir/key`, creating parent directories as needed.
  Future<void> _copyAssetFile(String src, String assetsDir, String key) async {
    final dst = fileSystem.file(
      paths.joinAll([assetsDir, ...encodedAssetPath(key).split('/')]),
    );
    await dst.parent.create(recursive: true);
    await fileSystem.file(src).copy(dst.path);
  }

  /// The `dpr` of an asset [key] whose parent directory is `<n>x`, as
  /// flutter_tools' `_createAssetManifestBinary` parses it.
  @visibleForTesting
  static double? devicePixelRatio(String key) {
    final segments = key.split('/');
    if (segments.length < 2) return null;
    final match = _variantDirectory.firstMatch(segments[segments.length - 2]);
    return match == null ? null : double.parse(match.group(1)!);
  }

  void writeManifests(
    String assetsDir,
    Map<String, List<String>> assetManifest,
    List<Map<String, Object?>> fonts,
  ) {
    // AssetManifest.bin: the exact binary shape flutter_tools produces,
    // Map<String, List<{"asset": path, "dpr"?: scale}>>, StandardMessageCodec
    // encoded. Flutter 3.x no longer writes AssetManifest.json.
    // Keys sorted like `_createAssetManifest`; shaders join after copying.
    final keys = assetManifest.keys.toList()..sort();
    final binMessage = <String, Object?>{
      for (final key in keys)
        key: [
          for (final variant in assetManifest[key]!)
            {'asset': variant, 'dpr': ?devicePixelRatio(variant)},
        ],
    };
    final binBytes = const StandardMessageCodec().encodeMessage(binMessage);
    fileSystem
        .file(paths.join(assetsDir, 'AssetManifest.bin'))
        .writeAsBytesSync(
          binBytes?.buffer.asUint8List(0, binBytes.lengthInBytes) ??
              Uint8List(0),
        );

    // FontManifest.json — registers custom + Material fonts with the engine.
    fileSystem
        .file(paths.join(assetsDir, 'FontManifest.json'))
        .writeAsStringSync(jsonEncode(fonts));
  }
}
