// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/adhoc_bundle_signer.dart';
import 'package:xcross/src/shared/apple/bundle/adhoc_signature_refresher.dart';
import 'package:xcross/src/shared/apple/bundle/apple_resource_stager.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcscheme_reader.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_watch_session.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_build_settings.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_discovery.dart';
import 'package:xcross/src/target/simulator/swift_app/simulator_swift_app_target.dart';

import '../../host_operations_fixtures.dart';
import '../support/linkable_macho_fixture.dart';

const String _extendedPrefix = r'\\?\';

String _stripExtendedPrefix(String path) => path.startsWith(_extendedPrefix)
    ? path.substring(_extendedPrefix.length)
    : path;

String _addExtendedPrefix(String path) =>
    path.startsWith(_extendedPrefix) ? path : '$_extendedPrefix$path';

FileSystemEntity _wrapEntity(FileSystemEntity entity) => switch (entity) {
  Directory() => ExtendedDirectory(entity),
  File() => ExtendedFile(entity),
  Link() => ExtendedLink(entity),
  _ => entity,
};

/// Simulates Windows `NativeFileSystem` returning `\\?\`-prefixed paths from
/// `.path` and directory listings across all host platforms.
@internal
final class ExtendedPathPrefixedFileSystem implements HostFileSystemInterface {
  const ExtendedPathPrefixedFileSystem(this.inner);

  final HostFileSystemInterface inner;

  @override
  File file(String path) =>
      ExtendedFile(inner.file(_stripExtendedPrefix(path)));

  @override
  Directory directory(String path) =>
      ExtendedDirectory(inner.directory(_stripExtendedPrefix(path)));

  @override
  Link link(String path) =>
      ExtendedLink(inner.link(_stripExtendedPrefix(path)));

  @override
  void makeExecutable(String path) =>
      inner.makeExecutable(_stripExtendedPrefix(path));

  @override
  void setPermissions(String path, int mode) =>
      inner.setPermissions(_stripExtendedPrefix(path), mode);

  @override
  Future<void> createArchiveLink(String destination, String target) =>
      inner.createArchiveLink(
        _stripExtendedPrefix(destination),
        _stripExtendedPrefix(target),
      );
}

@internal
final class ExtendedDirectory implements Directory {
  ExtendedDirectory(this.inner);

  final Directory inner;

  @override
  String get path => _addExtendedPrefix(inner.path);

  @override
  Directory get parent => ExtendedDirectory(inner.parent);

  @override
  bool existsSync() => inner.existsSync();

  @override
  FileStat statSync() => inner.statSync();

  @override
  String resolveSymbolicLinksSync() =>
      _addExtendedPrefix(inner.resolveSymbolicLinksSync());

  @override
  void createSync({bool recursive = false}) =>
      inner.createSync(recursive: recursive);

  @override
  Future<Directory> create({bool recursive = false}) async =>
      ExtendedDirectory(await inner.create(recursive: recursive));

  @override
  void deleteSync({bool recursive = false}) =>
      inner.deleteSync(recursive: recursive);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      _wrapEntity(await inner.delete(recursive: recursive));

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => inner
      .listSync(recursive: recursive, followLinks: followLinks)
      .map(_wrapEntity)
      .toList();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => inner
      .list(recursive: recursive, followLinks: followLinks)
      .map(_wrapEntity);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class ExtendedFile implements File {
  ExtendedFile(this.inner);

  final File inner;

  @override
  String get path => _addExtendedPrefix(inner.path);

  @override
  Directory get parent => ExtendedDirectory(inner.parent);

  @override
  bool existsSync() => inner.existsSync();

  @override
  FileStat statSync() => inner.statSync();

  @override
  int lengthSync() => inner.lengthSync();

  @override
  Future<int> length() => inner.length();

  @override
  Uint8List readAsBytesSync() => inner.readAsBytesSync();

  @override
  Future<Uint8List> readAsBytes() => inner.readAsBytes();

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      inner.readAsStringSync(encoding: encoding);

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      inner.readAsString(encoding: encoding);

  @override
  void writeAsBytesSync(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => inner.writeAsBytesSync(bytes, mode: mode, flush: flush);

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async =>
      ExtendedFile(await inner.writeAsBytes(bytes, mode: mode, flush: flush));

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => inner.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async => ExtendedFile(
    await inner.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    ),
  );

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      inner.openSync(mode: mode);

  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      inner.openRead(start, end);

  @override
  void deleteSync({bool recursive = false}) =>
      inner.deleteSync(recursive: recursive);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      _wrapEntity(await inner.delete(recursive: recursive));

  @override
  File copySync(String newPath) =>
      ExtendedFile(inner.copySync(_stripExtendedPrefix(newPath)));

  @override
  Future<File> copy(String newPath) async =>
      ExtendedFile(await inner.copy(_stripExtendedPrefix(newPath)));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class ExtendedLink implements Link {
  ExtendedLink(this.inner);

  final Link inner;

  @override
  String get path => _addExtendedPrefix(inner.path);

  @override
  Directory get parent => ExtendedDirectory(inner.parent);

  @override
  bool existsSync() => inner.existsSync();

  @override
  FileStat statSync() => inner.statSync();

  @override
  String targetSync() => inner.targetSync();

  @override
  Future<String> target() => inner.target();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory root;
  late PlatformHostInterface host;
  late ExtendedPathPrefixedFileSystem fs;
  late p.Context paths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('xcross-ext-path-');
    host = detectPlatformHost();
    fs = ExtendedPathPrefixedFileSystem(host.fileSystem);
    paths = host.paths.context;
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('Apple & Swift helpers never leak extended-length path prefix', () async {
    // 1) darwinCompilerRtLibrary
    final sdkBundle = paths.join(root.path, 'sdk.artifactbundle');
    final rtFile = paths.join(
      sdkBundle,
      'Developer',
      'Toolchains',
      'XcodeDefault.xctoolchain',
      'usr',
      'lib',
      'clang',
      '21',
      'lib',
      'darwin',
      'libclang_rt.ios.a',
    );
    File(rtFile)
      ..createSync(recursive: true)
      ..writeAsStringSync('rt');
    final resolvedRt = darwinCompilerRtLibrary(sdkBundle, files: fs);
    expect(resolvedRt, paths.normalize(rtFile));
    expect(resolvedRt, isNot(startsWith(_extendedPrefix)));

    // 2) SwiftBuildHelpers.expandSearchPaths (recursive /**)
    final vendorSub = paths.join(root.path, 'proj', 'Vendor', 'Sub');
    Directory(vendorSub).createSync(recursive: true);
    final expanded = SwiftBuildHelpers.expandSearchPaths(
      [paths.join(root.path, 'proj', 'Vendor', '**')],
      fileSystem: fs,
      paths: paths,
      baseDir: paths.join(root.path, 'proj'),
    );
    expect(expanded, [
      paths.normalize(paths.join(root.path, 'proj', 'Vendor')),
      paths.normalize(vendorSub),
    ]);
    for (final entry in expanded) {
      expect(entry, isNot(startsWith(_extendedPrefix)));
    }

    // 3) SwiftProjectDiscovery (xcodeproj and versioned Package@swift-*.swift)
    final xcRoot = paths.join(root.path, 'xc-proj');
    final xcProj = paths.join(xcRoot, 'Demo.xcodeproj');
    Directory(
      paths.join(xcProj, 'xcshareddata', 'xcschemes'),
    ).createSync(recursive: true);
    File(paths.join(xcProj, 'project.pbxproj')).writeAsStringSync(r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  rootObject = PROJ;
  objects = {
    PROJ = { isa = PBXProject; buildConfigurationList = P_CFGS; targets = (APP_TGT); };
    APP_TGT = {
      isa = PBXNativeTarget;
      name = Demo;
      productName = Demo;
      productType = "com.apple.product-type.application";
      buildConfigurationList = T_CFGS;
      buildPhases = ();
    };
    P_CFGS = { isa = XCConfigurationList; buildConfigurations = (P_DBG); };
    T_CFGS = { isa = XCConfigurationList; buildConfigurations = (T_DBG); };
    P_DBG = { isa = XCBuildConfiguration; name = Debug; buildSettings = {}; };
    T_DBG = { isa = XCBuildConfiguration; name = Debug; buildSettings = { PRODUCT_BUNDLE_IDENTIFIER = "com.acme.demo"; }; };
  };
}
''');
    File(
      paths.join(xcProj, 'xcshareddata', 'xcschemes', 'Demo.xcscheme'),
    ).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
  <LaunchAction buildConfiguration="Debug"/>
</Scheme>
''');
    final discoveredXc = SwiftProjectDiscovery(fs, paths).discover(xcRoot);
    expect(discoveredXc.kind, SwiftProjectKind.xcodeProject);
    expect(discoveredXc.containerPath, paths.normalize(xcProj));
    expect(discoveredXc.containerPath, isNot(startsWith(_extendedPrefix)));

    // 4) XcschemeReader
    final schemes = XcschemeReader(fs, paths).readSchemesInContainer(xcProj);
    expect(schemes, hasLength(1));
    expect(schemes.single.path, isNot(startsWith(_extendedPrefix)));

    // 5) XcodeBuildSettingsEvaluator (PROJECT_NAME / PROJECT_DIR)
    final pbx = PbxProject.parse(
      File(paths.join(xcProj, 'project.pbxproj')).readAsStringSync(),
      projectDirectory: xcRoot,
    );
    final simTarget = SimulatorSwiftAppTarget(SimulatorTarget(host));
    final eval = await XcodeBuildSettingsEvaluator(fileSystem: fs, paths: paths)
        .evaluate(
          project: pbx,
          target: pbx.targetById('APP_TGT')!,
          targetPolicy: simTarget,
          configurationName: 'Debug',
          builtProductsDir: paths.join(xcRoot, 'built'),
          derivedDir: paths.join(xcRoot, 'derived'),
          sdkPath: sdkBundle,
        );
    expect(eval.string('PROJECT_NAME'), 'Demo');
    expect(eval.string('PROJECT_DIR'), paths.normalize(xcRoot));

    // Versioned Package@swift-*.swift discovery
    final verPkgRoot = paths.join(root.path, 'ver-pkg');
    Directory(verPkgRoot).createSync(recursive: true);
    File(
      paths.join(verPkgRoot, 'Package@swift-6.0.swift'),
    ).writeAsStringSync('// swift-tools-version: 6.0\n');
    final discoveredVer = SwiftProjectDiscovery(fs, paths).discover(verPkgRoot);
    expect(
      discoveredVer.containerPath,
      paths.normalize(paths.join(verPkgRoot, 'Package@swift-6.0.swift')),
    );

    // 6) SwiftSourceWatcher
    final watchDir = paths.join(root.path, 'watched');
    final watchedSwift = paths.join(watchDir, 'Sources', 'App.swift');
    File(watchedSwift)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('v1');
    final watcher = SwiftSourceWatcher(watchDir, fileSystem: fs, paths: paths);
    expect(watcher.sourceFiles(), [paths.normalize(watchedSwift)]);
    watcher.snapshot();
    File(watchedSwift).writeAsStringSync('v2');
    expect(watcher.changedFiles(), [paths.normalize(watchedSwift)]);
    watcher.invalidate([watchedSwift]);
    expect(watcher.changedFiles(), [paths.normalize(watchedSwift)]);

    // 7) AppleResourceStager.compileNestedResourceBundle + AdHocBundleSigner + AdHocSignatureRefresher
    final appDir = paths.join(root.path, 'Bundle.app');
    final nestedBundle = paths.join(appDir, 'Mod_Mod.bundle');
    final fwDir = paths.join(appDir, 'Frameworks', 'Kit.framework');
    Directory(nestedBundle).createSync(recursive: true);
    Directory(fwDir).createSync(recursive: true);
    File(paths.join(nestedBundle, 'Local.xcstrings')).writeAsStringSync(
      jsonEncode({
        'sourceLanguage': 'en',
        'version': '1.0',
        'strings': {
          'hi': {
            'localizations': {
              'en': {
                'stringUnit': {'state': 'translated', 'value': 'Hi'},
              },
            },
          },
        },
      }),
    );
    File(paths.join(appDir, 'Info.plist')).writeAsStringSync(
      PropertyListSerialization.stringWithPropertyList({
        'CFBundleIdentifier': 'com.acme.bundle',
        'CFBundleExecutable': 'Runner',
      }),
    );
    File(paths.join(fwDir, 'Info.plist')).writeAsStringSync(
      PropertyListSerialization.stringWithPropertyList({
        'CFBundleIdentifier': 'com.acme.kit',
        'CFBundleExecutable': 'Kit',
      }),
    );
    File(paths.join(appDir, 'Runner')).writeAsBytesSync(linkableMachO());
    final dylib = linkableMachO();
    ByteData.sublistView(dylib).setUint32(12, 0x6, Endian.little);
    File(paths.join(fwDir, 'Kit')).writeAsBytesSync(dylib);

    await AppleResourceStager(
      fileSystem: fs,
      paths: paths,
    ).compileNestedResourceBundle(
      nestedBundle,
      moduleName: 'Mod',
      minimumOsVersion: '17.0',
    );
    expect(
      File(paths.join(nestedBundle, 'en.lproj', 'Local.strings')).existsSync(),
      isTrue,
    );

    await AdHocBundleSigner(
      fileSystem: fs,
      paths: paths,
      log: fixtureLog(),
    ).signAppBundle(appDir, fallbackBundleId: 'com.acme.bundle');
    expect(
      MachOFile.parse(
        File(paths.join(appDir, 'Runner')).readAsBytesSync(),
        invalid: (msg) => throw StateError(msg),
      ).commands.any((c) => c.type == 0x1d),
      isTrue,
    );

    final refreshed = await AdHocSignatureRefresher(fs, paths).refresh(appDir);
    for (final rel in refreshed) {
      expect(rel, isNot(contains(_extendedPrefix)));
      expect(paths.isRelative(rel), isTrue);
    }
  });
}
