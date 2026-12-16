// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/dartnative/dartnative_compiler.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/build/runner_shim.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

import '../../host_operations_fixtures.dart';
import 'support/native_asset_framework_fixtures.dart';

void main() {
  final fixtureHost = LinuxHost();
  final frameworkService = nativeFrameworkService(
    fixtureRunner(fixtureHost, log: fixtureLog()),
  );

  Uint8List image(int type, int uuid) =>
      (ByteData(56)
            ..setUint32(0, 0xfeedfacf, Endian.little)
            ..setUint32(4, 0x0100000c, Endian.little)
            ..setUint32(12, type, Endian.little)
            ..setUint32(16, 1, Endian.little)
            ..setUint32(20, 24, Endian.little)
            ..setUint32(32, 0x1b, Endian.little)
            ..setUint32(36, 24, Endian.little)
            ..setUint8(55, uuid))
          .buffer
          .asUint8List();

  test('dn defaults only for valid settings and never reports credentials', () {
    String root(String settings) =>
        dartNativeAssetsRoot(fixtureHost, settings, '/project');
    expect(root('{}'), '/project/build/native_assets/ios');
    for (final settings in [
      '{"license-key":"secret"',
      '[]',
      '{"build-dir":"/secret"}',
      '{"build-dir":42}',
    ]) {
      expect(
        () => root(settings),
        throwsA(
          isA<XcrossBuildError>().having(
            (e) => e.toString(),
            'message',
            isNot(contains('secret')),
          ),
        ),
      );
    }
  });

  test(
    'dn stages only the configured hook UUID, never stale output',
    testOn: '!windows',
    () async {
      final project = Directory.systemTemp.createTempSync('dn-hooks-');
      addTearDown(() => project.deleteSync(recursive: true));
      final output = '${project.path}/assemble';
      final root = dartNativeAssetsRoot(
        fixtureHost,
        '{"build-dir":"custom"}',
        project.path,
      );
      File binary(String directory) =>
          File('$directory/foo.framework/foo')..createSync(recursive: true);
      final fresh = binary(root)..writeAsBytesSync(image(6, 2));
      List<String> collect() => frameworkService.collect(
        '{"native-assets":{"ios_arm64":{"foo":["absolute","@rpath/foo.framework/foo"]}}}',
        output,
        projectRoot: project.path,
        nativeAssetsRoot: root,
      );
      expect(collect(), [fresh.parent.path]);
      binary(
        '${project.path}/build/native_assets/ios',
      ).writeAsBytesSync(image(6, 1));
      binary('$output/native_assets').writeAsBytesSync(image(6, 1));
      final staged = (await frameworkService.stage(collect(), output)).single;
      expect(File('$staged/foo').readAsBytesSync(), image(6, 2));
      fresh.deleteSync();
      expect(collect, throwsA(isA<XcrossBuildError>()));
      fresh.parent.deleteSync();
      expect(collect, throwsA(isA<XcrossBuildError>()));
    },
  );

  test(
    'only stages safe active dSYMs matching the thin arm64 slice',
    testOn: '!windows',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross-dsym-');
      addTearDown(() => root.deleteSync(recursive: true));
      final source = p.join(root.path, 'native_assets', 'foo.framework');
      Directory(source).createSync(recursive: true);
      File('$source/foo').writeAsBytesSync([0xca, 0xfe, 0xba, 0xbe]);
      final staged = (await frameworkService.stage([source], root.path)).single;
      final binary = File('$staged/foo');
      const suffix = '.dSYM/Contents/Resources/DWARF/foo';
      final dwarf = File('$source$suffix');
      Future<bool> reuse() =>
          frameworkService.stageMatchingDsym(source, staged, root.path);
      binary.writeAsBytesSync(image(6, 0));
      expect(await reuse(), isFalse);
      dwarf.parent.createSync(recursive: true);
      dwarf.writeAsBytesSync(image(10, 0));
      expect(await reuse(), isFalse);
      binary.writeAsBytesSync(image(6, 1));
      dwarf.writeAsBytesSync(image(10, 2));
      expect(await reuse(), isFalse);
      dwarf.writeAsBytesSync(image(6, 1));
      expect(await reuse(), isFalse);
      dwarf.writeAsBytesSync(image(10, 1));
      expect(
        await frameworkService.stageMatchingDsym(
          source,
          staged,
          '${root.path}/other',
        ),
        isFalse,
      );
      final escape = Link('$source.dSYM/escape')..createSync(binary.path);
      await expectLater(reuse(), throwsA(isA<XcrossBuildError>()));
      escape.deleteSync();
      expect(Directory('$staged.dSYM').existsSync(), isFalse);
      expect(await reuse(), isTrue);
      expect(File('$staged$suffix').readAsBytesSync(), image(10, 1));
      expect(binary.readAsBytesSync(), image(6, 1));
    },
  );

  test(
    'excludes only proven lazy-only plugin bindings',
    testOn: '!windows',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross-bindings-');
      addTearDown(() => root.deleteSync(recursive: true));
      final provider = p.join(root.path, 'provider.framework');
      Directory(provider).createSync();
      _writeMachO(
        p.join(provider, 'provider'),
        '_needed',
        undefined: false,
        fileSystem: frameworkService.fileSystem,
      );
      final plugin = p.join(root.path, 'plugin.dylib');
      List<int> bind(String name) => [
        0x72,
        0x80,
        1,
        0x3e,
        0x40,
        ...name.codeUnits,
        0,
        0x90,
        0,
      ];
      final needed = bind('_needed');
      final other = bind('_other');
      Future<List<String>> requiredFor({
        List<int> eager = const [],
        List<int> weak = const [],
        List<int>? lazy,
        bool chained = false,
        int command = 0x80000022,
      }) {
        _writeMachO(
          plugin,
          '_needed',
          undefined: true,
          ordinal: 0xfe,
          fileSystem: frameworkService.fileSystem,
          trieExport: '',
          chained: chained,
          dyldCommand: command,
          bindings: [eager, weak, lazy ?? needed],
        );
        return frameworkService.requiredByPlugins([provider], [plugin]);
      }

      expect(
        await requiredFor(
          command: 0x22,
          eager: other,
          lazy: [...other, ...needed, 0, 0],
        ),
        isEmpty,
      );
      expect(await requiredFor(eager: needed), [provider]);
      expect(await requiredFor(weak: needed), [provider]);
      expect(await requiredFor(lazy: other), [provider]);
      expect(await requiredFor(chained: true), [provider]);
      expect(await requiredFor(), isEmpty);
      final truncated = File(plugin).readAsBytesSync();
      File(plugin).writeAsBytesSync(truncated.sublist(0, truncated.length - 1));
      expect(await frameworkService.requiredByPlugins([provider], [plugin]), [
        provider,
      ]);
      for (final malformed in [
        [0xd0, 0],
        [0x70, 0x80],
        [0x40, 65],
        [0x90, 0],
        [...other, 0x90],
        [0x20, ...List.filled(11, 0xff)],
      ]) {
        expect(await requiredFor(eager: malformed), [provider]);
        expect(await requiredFor(weak: malformed), [provider]);
        expect(await requiredFor(lazy: [...needed, ...malformed]), [provider]);
      }
      expect(await requiredFor(lazy: needed.sublist(0, needed.length - 1)), [
        provider,
      ]);
      expect(await requiredFor(lazy: [...needed.take(needed.length - 2), 0]), [
        provider,
      ]);
    },
  );

  test(
    testOn: '!windows',

    'links only native frameworks needed by SwiftPM plugin symbols',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross-native-links-');
      addTearDown(() => root.deleteSync(recursive: true));
      final provider = p.join(root.path, 'flutter_soloud_plugin.framework');
      final unused = p.join(root.path, 'objective_c.framework');
      Directory(provider).createSync();
      Directory(unused).createSync();
      _writeMachO(
        p.join(provider, 'flutter_soloud_plugin'),
        '_clearDartCallbackRegistrationsForEngine',
        undefined: false,
        fileSystem: frameworkService.fileSystem,
      );
      _writeMachO(
        p.join(unused, 'objective_c'),
        '_unrelated',
        undefined: false,
        fileSystem: frameworkService.fileSystem,
      );
      final plugin = p.join(root.path, 'libflutter-soloud.dylib');
      _writeMachO(
        plugin,
        '_clearDartCallbackRegistrationsForEngine',
        undefined: true,
        fileSystem: frameworkService.fileSystem,
      );

      final required = await frameworkService.requiredByPlugins(
        [provider, unused],
        [plugin],
      );
      expect(required, [provider]);
      final arguments = RunnerShim.linkArguments(
        objectPath: 'Runner.o',
        outputPath: 'Runner',
        iosSdk: '/sdk',
        flutterSlice: '/engine',
        subframeworks: '/subframeworks',
        sdkVersion: '26.0',
        deploymentTarget: const IosDeploymentTarget(
          '17.0',
          platform: IPhoneBuildPlatform(),
        ),
        nativeAssetFrameworks: required,
      );
      expect(
        arguments,
        containsAllInOrder(['-needed_framework', 'flutter_soloud_plugin']),
      );
      expect(arguments, isNot(contains('objective_c')));
      expect(
        await frameworkService.requiredByPlugins([provider, unused], const []),
        isEmpty,
      );
    },
  );

  test(
    testOn: '!windows',
    'ignores imports already bound to another dylib',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross-bound-import-');
      addTearDown(() => root.deleteSync(recursive: true));
      final framework = p.join(root.path, 'unrelated.framework');
      Directory(framework).createSync();
      _writeMachO(
        p.join(framework, 'unrelated'),
        '_shared',
        undefined: false,
        fileSystem: frameworkService.fileSystem,
      );
      final boundPlugin = p.join(root.path, 'bound.dylib');
      _writeMachO(
        boundPlugin,
        '_shared',
        undefined: true,
        ordinal: 1,
        fileSystem: frameworkService.fileSystem,
      );
      final boundBytes = ByteData.sublistView(
        File(boundPlugin).readAsBytesSync(),
      );
      expect(boundBytes.getUint32(24, Endian.little), 0x80);
      expect(boundBytes.getUint16(32 + 24 + 6, Endian.little), 0x100);
      expect(
        await frameworkService.requiredByPlugins([framework], [boundPlugin]),
        isEmpty,
      );

      final flatPlugin = p.join(root.path, 'flat.dylib');
      _writeMachO(
        flatPlugin,
        '_shared',
        undefined: true,
        ordinal: 0xfe,
        fileSystem: frameworkService.fileSystem,
      );
      expect(
        await frameworkService.requiredByPlugins([framework], [flatPlugin]),
        [framework],
      );
    },
  );

  test(
    testOn: '!windows',
    'does not eagerly link frameworks for weak plugin imports',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross-weak-import-');
      addTearDown(() => root.deleteSync(recursive: true));
      final framework = p.join(root.path, 'optional.framework');
      Directory(framework).createSync();
      _writeMachO(
        p.join(framework, 'optional'),
        '_optional',
        undefined: false,
        fileSystem: frameworkService.fileSystem,
      );
      final plugin = p.join(root.path, 'plugin.dylib');
      _writeMachO(
        plugin,
        '_optional',
        undefined: true,
        ordinal: 0xfe,
        weakReference: true,
        fileSystem: frameworkService.fileSystem,
      );
      expect(
        await frameworkService.requiredByPlugins([framework], [plugin]),
        isEmpty,
      );
      _writeMachO(
        plugin,
        '_optional',
        undefined: true,
        ordinal: 0xfe,
        fileSystem: frameworkService.fileSystem,
      );
      expect(await frameworkService.requiredByPlugins([framework], [plugin]), [
        framework,
      ]);
    },
  );

  test(
    testOn: '!windows',

    'uses public export trie aliases but not private nlist symbols',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross-export-trie-');
      addTearDown(() => root.deleteSync(recursive: true));
      final alias = p.join(root.path, 'alias.framework');
      final hidden = p.join(root.path, 'hidden.framework');
      Directory(alias).createSync();
      Directory(hidden).createSync();
      _writeMachO(
        p.join(alias, 'alias'),
        '_needed',
        undefined: false,
        symbolType: 0x0b, // N_INDR | N_EXT
        trieExport: '_needed',
        separateTrieCommand: true,
        fileSystem: frameworkService.fileSystem,
      );
      _writeMachO(
        p.join(hidden, 'hidden'),
        '_needed',
        undefined: false,
        symbolType: 0x1f, // N_SECT | N_EXT | N_PEXT
        trieExport: '',
        fileSystem: frameworkService.fileSystem,
      );
      final plugin = p.join(root.path, 'plugin.dylib');
      _writeMachO(
        plugin,
        '_needed',
        undefined: true,
        ordinal: 0xfe,
        fileSystem: frameworkService.fileSystem,
      );
      expect(
        await frameworkService.requiredByPlugins([hidden, alias], [plugin]),
        [alias],
      );

      // Older dylibs may lack an export trie; their public N_INDR aliases
      // remain valid while private nlist entries are not usable exports.
      _writeMachO(
        p.join(alias, 'alias'),
        '_needed',
        undefined: false,
        symbolType: 0x0b,
        fileSystem: frameworkService.fileSystem,
      );
      _writeMachO(
        p.join(hidden, 'hidden'),
        '_needed',
        undefined: false,
        symbolType: 0x1f,
        fileSystem: frameworkService.fileSystem,
      );
      expect(
        await frameworkService.requiredByPlugins([hidden, alias], [plugin]),
        [alias],
      );
    },
  );

  test(
    testOn: '!windows',
    'collects only frameworks referenced by the active manifest',
    () {
      final root = Directory.systemTemp.createTempSync('xcross-hook-products-');
      addTearDown(() => root.deleteSync(recursive: true));
      final output = p.join(root.path, 'assemble');
      final assembled = p.join(output, 'native_assets', 'First.framework');
      final hooked = p.join(
        root.path,
        'build',
        'native_assets',
        'ios',
        'Second.framework',
      );
      Directory(assembled).createSync(recursive: true);
      Directory(hooked).createSync(recursive: true);
      final stale = p.join(output, 'native_assets', 'Stale.framework');
      Directory(stale).createSync(recursive: true);
      final manifest = jsonEncode({
        'native-assets': {
          'ios_arm64': {
            'first': ['absolute', 'First.framework/First'],
            'second': ['relative', 'Second.framework/Second'],
          },
          'ios_x64': {
            'simulator': ['absolute', 'Stale.framework/Stale'],
          },
        },
      });
      final frameworks = frameworkService.collect(
        manifest,
        output,
        projectRoot: root.path,
      );
      expect(frameworks, unorderedEquals([assembled, hooked]));
      expect(frameworks, isNot(contains(stale)));
      final arguments = RunnerShim.linkArguments(
        objectPath: 'Runner.o',
        outputPath: 'Runner',
        iosSdk: '/sdk',
        flutterSlice: '/engine',
        subframeworks: '/subframeworks',
        sdkVersion: '26.0',
        deploymentTarget: const IosDeploymentTarget(
          '17.0',
          platform: IPhoneBuildPlatform(),
        ),
        nativeAssetFrameworks: frameworks,
      );
      for (final framework in frameworks) {
        expect(
          arguments,
          containsAllInOrder([
            '-F',
            p.dirname(framework),
            '-needed_framework',
            p.basenameWithoutExtension(framework),
          ]),
        );
      }
      expect(arguments, isNot(contains('Stale')));
    },
  );

  test(
    testOn: '!windows',
    'rejects missing manifest frameworks and prefers current outputs',
    () {
      final root = Directory.systemTemp.createTempSync(
        'xcross-asset-conflict-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final output = p.join(root.path, 'assemble');
      final manifest = jsonEncode({
        'native-assets': {
          'ios_arm64': {
            'asset': ['absolute', 'Shared.framework/Shared'],
          },
        },
      });
      expect(
        () =>
            frameworkService.collect(manifest, output, projectRoot: root.path),
        throwsA(isA<XcrossBuildError>()),
      );
      final current = p.join(output, 'native_assets', 'Shared.framework');
      final stale = p.join(
        root.path,
        'build',
        'native_assets',
        'ios',
        'Shared.framework',
      );
      Directory(current).createSync(recursive: true);
      Directory(stale).createSync(recursive: true);
      File(p.join(current, 'Shared')).writeAsStringSync('current');
      File(p.join(stale, 'Shared')).writeAsStringSync('stale');
      final selected = frameworkService.collect(
        manifest,
        output,
        projectRoot: root.path,
      );
      expect(selected, [current]);
      expect(
        File(p.join(selected.single, 'Shared')).readAsStringSync(),
        'current',
      );
    },
  );
  test('mapped reader selects only required logical framework paths', () async {
    final root = Directory.systemTemp.createTempSync('mapped-native-linkage-');
    addTearDown(() => root.deleteSync(recursive: true));
    final mapped = FixtureMappedFileSystem(root);
    final host = LinuxHost(fileSystem: mapped);
    final service = nativeFrameworkService(
      fixtureRunner(host, log: fixtureLog()),
    );
    const provider = '/xcross-native-linkage-fixture/Provider.framework';
    const unused = '/xcross-native-linkage-fixture/Unused.framework';
    const plugin = '/xcross-native-linkage-fixture/plugin.dylib';
    mapped.directory(provider).createSync(recursive: true);
    mapped.directory(unused).createSync(recursive: true);
    _writeMachO(
      '$provider/Provider',
      '_needed',
      undefined: false,
      fileSystem: mapped,
    );
    _writeMachO(
      '$unused/Unused',
      '_unused',
      undefined: false,
      fileSystem: mapped,
    );
    _writeMachO(plugin, '_needed', undefined: true, fileSystem: mapped);
    final original = mapped.file('$provider/Provider').readAsBytesSync();
    expect(File(plugin).existsSync(), isFalse);
    await expectLater(
      File(plugin).readAsBytes(),
      throwsA(isA<FileSystemException>()),
    );
    expect(await service.requiredByPlugins([provider, unused], [plugin]), [
      provider,
    ]);
    expect(
      mapped.touched,
      containsAll([plugin, '$provider/Provider', '$unused/Unused']),
    );
    expect(mapped.file('$provider/Provider').readAsBytesSync(), original);
    mapped.touched.clear();
    expect(await service.requiredByPlugins([provider], const []), isEmpty);
    expect(mapped.touched, isEmpty);
    mapped.file(plugin).writeAsBytesSync([0, 1, 2]);
    await expectLater(
      service.requiredByPlugins([provider], [plugin]),
      throwsA(
        isA<XcrossBuildError>().having(
          (e) => e.message,
          'message',
          contains(plugin),
        ),
      ),
    );
  });
}

void _writeMachO(
  String path,
  String symbol, {
  required bool undefined,
  required HostFileSystemInterface fileSystem,
  int? ordinal,
  bool weakReference = false,
  int? symbolType,
  String? trieExport,
  bool separateTrieCommand = false,
  bool chained = false,
  int dyldCommand = 0x80000022,
  List<List<int>> bindings = const [],
}) {
  const headerSize = 32;
  const commandSize = 24;
  const dyldCommandSize = 48;
  const exportsCommandSize = 16;
  const symbolSize = 16;
  final strings = [0, ...symbol.codeUnits, 0];
  final trie = trieExport == null
      ? <int>[]
      : trieExport.isEmpty
      ? <int>[0, 0]
      : <int>[
          0,
          1,
          ...trieExport.codeUnits,
          0,
          trieExport.length + 4,
          2,
          0,
          0,
          0,
        ];
  final commandsSize =
      commandSize +
      (chained ? 16 : 0) +
      (trieExport == null
          ? 0
          : separateTrieCommand
          ? exportsCommandSize
          : dyldCommandSize);
  final symbolOffset = headerSize + commandsSize;
  final stringsOffset = symbolOffset + symbolSize;
  final trieOffset = stringsOffset + strings.length;
  final bytes = Uint8List(
    trieOffset + trie.length + bindings.expand((stream) => stream).length,
  );
  final data = ByteData.sublistView(bytes);
  data.setUint32(0, 0xFEED_FACF, Endian.little);
  data.setUint32(4, 0x0100_000c, Endian.little);
  data.setUint32(12, 0x6, Endian.little);
  data.setUint32(
    16,
    trieExport == null
        ? 1
        : chained
        ? 3
        : 2,
    Endian.little,
  );
  data.setUint32(20, commandsSize, Endian.little);
  if (ordinal != null) data.setUint32(24, 0x80, Endian.little);
  data.setUint32(headerSize, 0x2, Endian.little);
  data.setUint32(headerSize + 4, commandSize, Endian.little);
  data.setUint32(headerSize + 8, symbolOffset, Endian.little);
  data.setUint32(headerSize + 12, 1, Endian.little);
  data.setUint32(headerSize + 16, stringsOffset, Endian.little);
  data.setUint32(headerSize + 20, strings.length, Endian.little);
  data.setUint32(symbolOffset, 1, Endian.little);
  bytes[symbolOffset + 4] = symbolType ?? (undefined ? 0x01 : 0x0f);
  bytes[symbolOffset + 5] = undefined ? 0 : 1;
  if (ordinal != null) {
    data.setUint16(
      symbolOffset + 6,
      (ordinal << 8) | (weakReference ? 0x40 : 0),
      Endian.little,
    );
  }
  bytes.setRange(stringsOffset, stringsOffset + strings.length, strings);
  if (trieExport != null) {
    const dyld = headerSize + commandSize;
    data.setUint32(
      dyld,
      separateTrieCommand ? 0x80000033 : dyldCommand,
      Endian.little,
    );
    data.setUint32(
      dyld + 4,
      separateTrieCommand ? exportsCommandSize : dyldCommandSize,
      Endian.little,
    );
    data.setUint32(
      dyld + (separateTrieCommand ? 8 : 40),
      trieOffset,
      Endian.little,
    );
    data.setUint32(
      dyld + (separateTrieCommand ? 12 : 44),
      trie.length,
      Endian.little,
    );
    bytes.setRange(trieOffset, trieOffset + trie.length, trie);
    var offset = trieOffset + trie.length;
    for (final (index, stream) in bindings.indexed) {
      final field = dyld + 16 + index * 8;
      data.setUint32(field, offset, Endian.little);
      data.setUint32(field + 4, stream.length, Endian.little);
      bytes.setAll(offset, stream);
      offset += stream.length;
    }
    if (chained) {
      data.setUint32(dyld + dyldCommandSize, 0x80000034, Endian.little);
      data.setUint32(dyld + dyldCommandSize + 4, 16, Endian.little);
    }
  }
  fileSystem.file(path).writeAsBytesSync(bytes);
}
