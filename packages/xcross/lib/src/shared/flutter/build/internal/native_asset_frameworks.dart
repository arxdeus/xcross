// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/mach_o_linkedit_aligner.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_linkage.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/macho_dylib_rewriter.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

const _fatMachOMagics = <int>{
  0xcafebabe, // FAT_MAGIC
  0xbebafeca, // FAT_CIGAM
  0xcafebabf, // FAT_MAGIC_64
  0xbfbafeca, // FAT_CIGAM_64
};

@internal
final class NativeAssetFrameworks<T extends PlatformHostInterface> {
  NativeAssetFrameworks({
    required this.fileSystem,
    required this.paths,
    required this.runner,
    required this.copier,
  }) {
    if (!identical(fileSystem, runner.host.fileSystem) ||
        !identical(paths, runner.host.paths.context) ||
        !identical(fileSystem, copier.fileSystem) ||
        !identical(paths, copier.paths)) {
      throw ArgumentError(
        'Native framework collaborators must share selected ports',
      );
    }
  }

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final ProcessRunner<T> runner;
  final RecursiveDirectoryCopier copier;
  late final NativeAssetLinkage _linkage = NativeAssetLinkage(
    fileSystem: fileSystem,
    paths: paths,
  );

  Future<List<String>> requiredByPlugins(
    Iterable<String> frameworks,
    Iterable<String> pluginLibraries,
  ) => _linkage.requiredByPlugins(frameworks, pluginLibraries);

  List<String> collect(
    String manifest,
    String outputDirectory, {
    String? projectRoot,
    String? nativeAssetsRoot,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(manifest);
    } on FormatException catch (error) {
      throw FlutterBuildError('Invalid native assets manifest: $error');
    }
    if (decoded is! Map<String, dynamic> ||
        decoded['native-assets'] is! Map<String, dynamic>) {
      throw FlutterBuildError(
        'Invalid native assets manifest: missing native-assets',
      );
    }
    final targets = decoded['native-assets'] as Map<String, dynamic>;
    final assets = targets['ios_arm64'];
    if (assets == null) return const [];
    if (assets is! Map<String, dynamic>) {
      throw FlutterBuildError(
        'Invalid native assets manifest: ios_arm64 is not a map',
      );
    }
    // An explicit SDK root is authoritative, even if an old assemble or
    // default build directory still contains a complete framework.
    final directories = <String>[
      paths.join(outputDirectory, 'native_assets'),
      if (projectRoot != null)
        paths.join(projectRoot, 'build', 'native_assets', 'ios'),
    ];
    final frameworks = <String, String>{};
    for (final asset in assets.values) {
      if (asset is! List || asset.length < 2 || asset[1] is! String) continue;
      if (asset[0] != 'absolute' && asset[0] != 'relative') continue;
      // Flutter 3.50+ writes dyld install names such as
      // `@rpath/objective_c.framework/objective_c` instead of paths relative
      // to the native_assets directory. Strip the loader prefix so they
      // resolve like the legacy relative entries.
      final path = _stripDyldPrefix((asset[1] as String).replaceAll(r'\', '/'));
      final component = path
          .split('/')
          .lastIndexWhere((part) => part.endsWith('.framework'));
      if (component < 0) continue;
      final frameworkPath = path.split('/').take(component + 1).join('/');
      final candidates = nativeAssetsRoot != null
          ? [paths.join(nativeAssetsRoot, paths.basename(frameworkPath))]
          : paths.isAbsolute(frameworkPath)
          ? [frameworkPath]
          : [
              for (final directory in directories)
                paths.normalize(paths.join(directory, frameworkPath)),
            ];
      final found = candidates
          .where(
            (path) => nativeAssetsRoot == null
                ? fileSystem.directory(path).existsSync()
                : fileSystem
                      .file(
                        paths.join(path, paths.basenameWithoutExtension(path)),
                      )
                      .existsSync(),
          )
          .toList();
      if (found.isEmpty) {
        throw FlutterBuildError(
          'Native asset framework not found: $frameworkPath',
        );
      }
      // The active assemble output precedes the package-local fallback. A
      // previous build may leave the same framework in both locations; choose
      // one source now and carry that exact path through repair and embedding.
      final selected = found.first;
      final name = paths.basename(selected);
      final previous = frameworks[name];
      if (previous != null && !paths.equals(previous, selected)) {
        throw FlutterBuildError('Native asset framework name collision: $name');
      }
      frameworks[name] = selected;
    }
    return frameworks.values.toList();
  }

  static final _dyldPrefix = RegExp(
    '^@(?:rpath|executable_path|loader_path)/(?:Frameworks/)?',
  );

  static String _stripDyldPrefix(String path) =>
      path.replaceFirst(_dyldPrefix, '');

  /// Makes disposable copies before thinning and repairing Flutter-owned outputs.
  ///
  /// Every symlink is checked first: repairs write through staged links, so a
  /// link that escapes its framework would let them modify the original hook
  /// output, and a bundled link would carry a host path onto the device.
  Future<List<String>> stage(
    Iterable<String> sources,
    String outputDirectory,
  ) async {
    final checkedSources = sources.toList();
    for (final source in checkedSources) {
      await _validateFrameworkLinks(source);
    }
    final stagePath = paths.join(outputDirectory, 'xcross_staged_frameworks');
    final stage = fileSystem.directory(stagePath);
    if (stage.existsSync()) await stage.delete(recursive: true);
    await stage.create(recursive: true);
    final frameworks = <String>[];
    for (final source in checkedSources) {
      final destination = paths.join(stagePath, paths.basename(source));
      await copier.copy(source, destination);
      frameworks.add(destination);
    }
    return frameworks;
  }

  /// Relative links are portable only when both their spelled and fully resolved
  /// targets stay inside this framework. In particular, resolving a link chain
  /// must not hide an escape through a directory symlink.
  Future<void> _validateFrameworkLinks(String source) async {
    final directory = fileSystem.directory(source);
    final lexicalRoot = paths.normalize(directory.path);
    final root = await directory.resolveSymbolicLinks();
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! Link) continue;
      final target = await entity.target();
      final localTarget = paths.normalize(
        paths.join(paths.dirname(entity.path), target),
      );
      String? resolved;
      try {
        resolved = await entity.resolveSymbolicLinks();
      } on FileSystemException {
        // Dangling links and cycles cannot be proven safe to repair or bundle.
      }
      if (paths.isAbsolute(target) ||
          !paths.isWithin(lexicalRoot, localTarget) ||
          resolved == null ||
          !paths.isWithin(root, resolved)) {
        throw FlutterBuildError(
          'Unsafe native asset framework symlink: ${entity.path} -> $target. '
          'Only resolvable framework-relative links within the same framework '
          'can be staged safely.',
        );
      }
    }
  }

  /// Flutter already stripped active assemble outputs with matching symbols.
  /// Check the staged arm64 slice, not the possibly universal source binary.
  Future<bool> stageMatchingDsym(
    String source,
    String staged,
    String outputDirectory,
  ) async {
    final active = paths.join(outputDirectory, 'native_assets');
    final symbols = '$source.dSYM';
    if (!paths.equals(paths.dirname(source), active) ||
        fileSystem.link(active).existsSync() ||
        fileSystem.link(source).existsSync() ||
        fileSystem.link(symbols).existsSync() ||
        !fileSystem.directory(symbols).existsSync()) {
      return false;
    }
    await _validateFrameworkLinks(symbols);
    final name = paths.basenameWithoutExtension(staged);
    final dwarf = paths.join(symbols, 'Contents', 'Resources', 'DWARF', name);
    final uuid = await _arm64Uuid(paths.join(staged, name), 0x6); // MH_DYLIB
    if (uuid == null || uuid != await _arm64Uuid(dwarf, 0xa)) {
      return false;
    } // MH_DSYM
    await copier.copy(symbols, '$staged.dSYM');
    return true;
  }

  // Read only the header and load commands, even for large DWARF files.
  Future<(int, int)?> _arm64Uuid(String path, int fileType) async {
    final file = fileSystem.file(path);
    if (!file.existsSync()) return null;
    final input = await file.open();
    try {
      const le = Endian.little;
      final header = ByteData.sublistView(await input.read(32));
      if (header.lengthInBytes != 32 ||
          header.getUint32(0, le) != 0xfeedfacf ||
          header.getUint32(4, le) != 0x0100000c ||
          header.getUint32(12, le) != fileType) {
        return null;
      }
      final count = header.getUint32(16, le);
      final size = header.getUint32(20, le);
      if (size > 16 * 1024 * 1024 || size > await input.length() - 32) {
        return null;
      }
      final commands = ByteData.sublistView(await input.read(size));
      if (commands.lengthInBytes != size) return null;
      (int, int)? uuid;
      var offset = 0;
      for (var i = 0; i < count; i++) {
        if (offset + 8 > size) return null;
        final length = commands.getUint32(offset + 4, le);
        if (length < 8 || length % 8 != 0 || offset + length > size) {
          return null;
        }
        if (commands.getUint32(offset, le) == 0x1b) {
          // LC_UUID
          if (length != 24 || uuid != null) return null;
          uuid = (
            commands.getUint64(offset + 8),
            commands.getUint64(offset + 16),
          );
        }
        offset += length;
      }
      return offset == size && uuid != (0, 0) ? uuid : null;
    } finally {
      await input.close();
    }
  }

  Future<bool> isFat(String path) async {
    final file = fileSystem.file(path);
    if (!file.existsSync() || await file.length() < 4) return false;
    final bytes = await file.openRead(0, 4).expand((chunk) => chunk).toList();
    final magic = ByteData.sublistView(Uint8List.fromList(bytes)).getUint32(0);
    return _fatMachOMagics.contains(magic);
  }

  /// Repairs native-asset binaries whose LINKEDIT string table `ld64.lld`
  /// left 4-byte aligned, which dyld on iOS 26 refuses to load.
  ///
  /// Runs over every framework because any of them can carry the layout that
  /// triggers it (an odd indirect-symbol count); binaries that are already
  /// aligned are left untouched.
  Future<void> align(Iterable<String> frameworks) async {
    for (final framework in frameworks) {
      final binary = paths.join(
        framework,
        paths.basenameWithoutExtension(framework),
      );
      final file = fileSystem.file(binary);
      if (!file.existsSync()) continue;
      final bytes = await file.readAsBytes();
      if (MachOLinkeditAligner.alignBytes(
        bytes,
        source: binary,
        invalid: (message) => throw FlutterBuildError(message),
      )) {
        await file.writeAsBytes(bytes, flush: true);
        runner.log.logTrace('realigned LINKEDIT string table in $binary');
      }
    }
  }

  Future<void> normalize(Iterable<String> frameworks) async {
    final installNames = <String, String>{};
    final binaries = <String, String>{};
    for (final framework in frameworks) {
      final name = paths.basenameWithoutExtension(framework);
      final binary = paths.join(framework, name);
      binaries[name] = binary;
      final installName = '@rpath/$name.framework/$name';
      installNames[name] = installName;
      installNames['$name.dylib'] = installName;
      installNames['lib$name.dylib'] = installName;
    }
    for (final entry in binaries.entries) {
      final file = fileSystem.file(entry.value);
      final bytes = await file.readAsBytes();
      final changed = MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: paths.basename(entry.value),
        producedDylibNames: const {},
        installName: installNames[entry.key],

        producedInstallNames: installNames,
        source: entry.value,
      );
      if (changed) await file.writeAsBytes(bytes, flush: true);
    }
  }

  Future<void> thinEmbedded(
    Iterable<String> frameworks, {
    required Future<String> Function() lipo,
  }) async {
    final fat = [
      for (final framework in frameworks)
        if (await isFat(
          paths.join(framework, paths.basenameWithoutExtension(framework)),
        ))
          framework,
    ];
    if (fat.isEmpty) return;
    await thin(fat, lipo: await lipo());
  }

  Future<void> thin(Iterable<String> frameworks, {required String lipo}) async {
    for (final framework in frameworks) {
      final binary = paths.join(
        framework,
        paths.basenameWithoutExtension(framework),
      );
      if (!await isFat(binary)) continue;

      final thin = '$binary.xcross-thin';
      try {
        await runner.runChecked(lipo, [
          '-thin',
          'arm64',
          binary,
          '-output',
          thin,
        ], label: 'llvm-lipo');
        // File.rename cannot replace an existing file on Windows. copy() can,
        // and keeps the original intact until lipo has completed successfully.
        await fileSystem.file(thin).copy(fileSystem.file(binary).path);
      } finally {
        final temporary = fileSystem.file(thin);
        if (temporary.existsSync()) await temporary.delete();
      }
    }
  }
}
