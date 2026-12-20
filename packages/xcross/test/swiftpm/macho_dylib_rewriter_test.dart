// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_artifact_filesystem.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/swiftpm/assembly.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/macho_dylib_rewriter.dart';
import 'package:xcross/src/shared/swiftpm/product_layout.dart';

const _idDylib = 0x0d;
const _loadDylib = 0x0c;
const _loadWeakDylib = 0x80000018;
const _reexportDylib = 0x8000001f;
const _loadUpwardDylib = 0x80000023;

@internal
final class TestRewriteServices
    implements SwiftPmHostBuildServices<PlatformHostInterface> {
  @override
  Future<void> rewriteDylib(String path, Set<String> names) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const rpath = 0x8000001c;
  const swift = '/usr/lib/swift';
  const sibling = '@rpath/Sibling.framework/Sibling';
  bool normalize(Uint8List bytes) => MachODylibRewriter.rewriteBytes(
    bytes,
    dylibName: 'libNative.dylib',
    producedDylibNames: const {},
    producedInstallNames: const {'libSibling.dylib': sibling},
    omitUnusedSwiftRpath: true,
  );

  test('omits only the unused Swift runpath in a native product', () {
    final bytes = _macho([
      (_idDylib, '@rpath/libNative.dylib'),
      (rpath, swift),
      (rpath, '@loader_path'),
      (_loadDylib, sibling),
    ]);
    ByteData.sublistView(bytes).setUint32(12, 6, Endian.little);
    expect(normalize(bytes), isTrue);
    expect(_dylibNames(bytes), [
      '@rpath/libNative.dylib',
      '@loader_path',
      sibling,
    ]);
    expect(normalize(bytes), isFalse);
  });

  test('preserves Swift metadata even without a runtime load', () {
    final header = _macho([(rpath, swift)]);
    final bytes = Uint8List(header.length + 152)..setAll(0, header);
    ByteData.sublistView(bytes)
      ..setUint32(12, 6, Endian.little)
      ..setUint32(16, 2, Endian.little)
      ..setUint32(20, bytes.length - 32, Endian.little);
    _putSegment(
      bytes,
      header.length,
      segment: '__TEXT',
      vmAddress: 0,
      fileOffset: 0,
      fileSize: bytes.length,
      sections: [('__swift5_types', 0, 0, 0)],
    );
    expect(normalize(bytes), isFalse);
  });

  test('leaves executable runpaths alone', () {
    final bytes = _macho([(rpath, swift)]);
    ByteData.sublistView(bytes).setUint32(12, 2, Endian.little);
    expect(normalize(bytes), isFalse);
  });

  for (final load in [
    (_loadDylib, '@rpath/libswiftCore.dylib'),
    (_loadWeakDylib, '/usr/lib/swift/libswiftCore.dylib'),
    (_reexportDylib, '@rpath/Unknown.framework/Unknown'),
  ]) {
    test('preserves Swift search path for $load', () {
      final bytes = _macho([(rpath, swift), load]);
      ByteData.sublistView(bytes).setUint32(12, 6, Endian.little);
      expect(normalize(bytes), isFalse);
      expect(_dylibNames(bytes), [swift, load.$2]);
    });
  }

  for (final (enabled, mapped) in [
    (true, true),
    (false, true),
    (true, false),
  ]) {
    test(
      'framework ID and load with promotion=$enabled identity=$mapped',
      () async {
        final root = await Directory.systemTemp.createTemp();
        addTearDown(() => root.delete(recursive: true));
        final dir = await Directory(
          p.join(root.path, 'target', 'debug'),
        ).create(recursive: true);
        const dylib = 'libFlutterFramework.dylib';
        const original = '@rpath/$dylib';
        Future<File> write(String filename, int command) {
          final bytes = _macho([(command, original)]);
          return File(
            p.join(dir.path, filename),
          ).writeAsBytes([...bytes, ...Uint8List(88)]);
        }

        final library = await write(dylib, _idDylib);
        final consumer = await write('libApp.dylib', _loadDylib);
        final assembly = SwiftPmAssembly(
          hostBuildServices: TestRewriteServices(),
          fileSystem: PosixSwiftPmArtifactFileSystem(detectPlatformHost()),
        );
        final result = await assembly.discoverAndRewriteDylibs(
          dir.path,
          layout: const NativeProductLayout(),
          productName: 'App',
          promotedProducts: {if (enabled) 'FlutterFramework'},
          packageIdentities: {
            if (mapped) 'flutterframework': 'flutterframework',
          },
        );
        final product = result.dynamicProducts.last;
        final name = enabled && mapped
            ? 'FlutterFramework_-35AC8DEE1728A85C_PackageProduct'
            : 'FlutterFramework';
        expect(product.frameworkName, '$name.framework');
        expect(product.bundleIdentifier, 'flutterframework.FlutterFramework');
        final plist = swiftPmDynamicProductInfoPlist(
          product,
          deploymentTarget: '15.0',
          device: true,
        );
        for (final key in ['CFBundleExecutable', 'CFBundleName']) {
          expect(plist, contains('<key>$key</key>\n\t<string>$name</string>'));
        }
        expect(
          plist,
          contains('<string>flutterframework.FlutterFramework</string>'),
        );
        for (final file in [library, consumer]) {
          expect(_dylibNames(await file.readAsBytes()), [
            '@rpath/$name.framework/$name',
          ]);
        }
      },
    );
  }

  test('rewrites the dylib ID and produced dylib dependencies', () {
    final bytes = _macho([
      (_idDylib, '/private/tmp/build/libAggregate.dylib'),
      (_loadDylib, '/private/tmp/build/libDirect.dylib'),
      (_loadWeakDylib, '/private/tmp/build/libWeak.dylib'),
      (_reexportDylib, '/private/tmp/build/libReexport.dylib'),
      (_loadUpwardDylib, '/private/tmp/build/libUpward.dylib'),
      (_loadDylib, '/usr/lib/libSystem.B.dylib'),
    ]);

    expect(
      MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: 'libAggregate.dylib',
        producedDylibNames: {
          'libAggregate.dylib',
          'libDirect.dylib',
          'libWeak.dylib',
          'libReexport.dylib',
          'libUpward.dylib',
        },
      ),
      isTrue,
    );

    expect(_dylibNames(bytes), [
      '@rpath/libAggregate.dylib',
      '@rpath/libDirect.dylib',
      '@rpath/libWeak.dylib',
      '@rpath/libReexport.dylib',
      '@rpath/libUpward.dylib',
      '/usr/lib/libSystem.B.dylib',
    ]);
  });

  test('preserves an existing relocatable dylib ID', () {
    final bytes = _macho([(_idDylib, '@rpath/libsqlite3.dylib')]);

    expect(
      MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: 'sqlite3',
        producedDylibNames: const {},
        installName: '@rpath/sqlite3.framework/sqlite3',
      ),
      isFalse,
    );
    expect(_dylibNames(bytes), ['@rpath/libsqlite3.dylib']);
  });

  test('rewrites framework IDs and dependencies to framework paths', () {
    final bytes = _macho([
      (_idDylib, '/private/tmp/libAsset.dylib'),
      (_loadDylib, '/private/tmp/libDependency.dylib'),
    ]);

    expect(
      MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: 'Asset',
        producedDylibNames: const {},
        installName: '@rpath/Asset.framework/Asset',
        producedInstallNames: const {
          'libDependency.dylib': '@rpath/Dependency.framework/Dependency',
        },
      ),
      isTrue,
    );
    expect(_dylibNames(bytes), [
      '@rpath/Asset.framework/Asset',
      '@rpath/Dependency.framework/Dependency',
    ]);
  });

  test('grows load commands into header padding for longer names', () {
    final commands = _macho([
      (_idDylib, '@rpath/libflutter-soloud.dylib'),
      (_loadDylib, '@rpath/libFlutterPluginsGenerated.dylib'),
      (_loadDylib, '/usr/lib/libSystem.B.dylib'),
    ]);
    final bytes = Uint8List(commands.length + 256)
      ..setRange(0, commands.length, commands);

    expect(
      MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: 'libflutter-soloud.dylib',
        producedDylibNames: const {},
        installName: '@rpath/flutter-soloud.framework/flutter-soloud',
        producedInstallNames: const {
          'libFlutterPluginsGenerated.dylib':
              '@rpath/FlutterPluginsGenerated.framework/'
              'FlutterPluginsGenerated',
        },
        replaceRelocatableId: true,
      ),
      isTrue,
    );
    expect(_dylibNames(bytes), [
      '@rpath/flutter-soloud.framework/flutter-soloud',
      '@rpath/FlutterPluginsGenerated.framework/FlutterPluginsGenerated',
      '/usr/lib/libSystem.B.dylib',
    ]);
    final rewritten = Uint8List.fromList(bytes);
    expect(
      MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: 'libflutter-soloud.dylib',
        producedDylibNames: const {},
        installName: '@rpath/flutter-soloud.framework/flutter-soloud',
        replaceRelocatableId: true,
      ),
      isFalse,
    );
    expect(bytes, rewritten);
  });

  test('rejects a replacement longer than the existing string', () {
    final bytes = _macho([(_idDylib, 'x')]);

    expect(
      () => MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: 'libAggregate.dylib',
        producedDylibNames: const {},
      ),
      throwsA(
        isA<XcrossBuildError>().having(
          (error) => error.message,
          'message',
          contains('does not fit'),
        ),
      ),
    );
  });

  test('repairs a unique malformed dedicated Objective-C selref', () {
    final fixture = _objcMacho();

    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isTrue,
    );
    expect(
      ByteData.sublistView(
        fixture.bytes,
      ).getUint64(fixture.firstSelrefOffset, Endian.little),
      fixture.fooAddress,
    );

    final repaired = Uint8List.fromList(fixture.bytes);
    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isFalse,
    );
    expect(fixture.bytes, repaired);
  });

  test('preserves chained-fixup metadata when repairing a selref', () {
    // A selref slot in a chained-fixups image packs dyld's state above the
    // 36-bit target, including the 12-bit `next` delta at bit 51. Writing a
    // bare pointer there zeroed that delta, ending the page's chain early so
    // dyld left every later pointer unrebased and crashed in PrebuiltObjC
    // before main.
    const nextDelta = 2 << 51;
    final fixture = _objcMacho(chainedMetadata: nextDelta);

    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isTrue,
    );

    final repaired = ByteData.sublistView(
      fixture.bytes,
    ).getUint64(fixture.firstSelrefOffset, Endian.little);
    expect(repaired & 0xFFFFFFFFF, fixture.fooAddress);
    expect(repaired & ~0xFFFFFFFFF, nextDelta);
  });

  test('repairs a sole-reader selref in place instead of adopting another '
      'matching selref', () {
    final fixture = _objcMacho(hasMatchingSelref: true);
    final data = ByteData.sublistView(fixture.bytes);
    final oldAdrp = data.getUint32(fixture.stubOffset, Endian.little);
    final oldLdr = data.getUint32(fixture.stubOffset + 4, Endian.little);

    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isTrue,
    );
    expect(
      (
        data.getUint32(fixture.stubOffset, Endian.little),
        data.getUint32(fixture.stubOffset + 4, Endian.little),
      ),
      (oldAdrp, oldLdr),
    );
    expect(
      data.getUint64(fixture.firstSelrefOffset, Endian.little),
      fixture.fooAddress,
    );
    expect(
      data.getUint64(fixture.firstSelrefOffset + 8, Endian.little),
      fixture.fooAddress,
    );
  });

  test('never adopts a selref that another stub repairs in place', () {
    // "foo" reads a garbage ref; "bar" reads a ref that happens to name
    // "foo". Adopting bar's ref for foo and then fixing it for bar would
    // leave foo calling the wrong selector, and the next pass would find
    // two stubs disagreeing on one ref.
    final fixture = _objcMacho(separateSelrefs: true);
    final data = ByteData.sublistView(fixture.bytes);
    final oldStubs = Uint8List.fromList(
      fixture.bytes.sublist(fixture.stubOffset, fixture.stubOffset + 24),
    );

    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isTrue,
    );
    expect(
      fixture.bytes.sublist(fixture.stubOffset, fixture.stubOffset + 24),
      oldStubs,
    );
    expect(
      data.getUint64(fixture.firstSelrefOffset, Endian.little),
      fixture.fooAddress,
    );
    expect(
      data.getUint64(fixture.firstSelrefOffset + 8, Endian.little),
      fixture.barAddress,
    );

    final repaired = Uint8List.fromList(fixture.bytes);
    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isFalse,
    );
    expect(fixture.bytes, repaired);
  });

  test('repairs a malformed selref shared by fast stubs when one can '
      'relocate to a free existing ref', () {
    final fixture = _objcMacho(sharedMalformedSelref: true);
    final data = ByteData.sublistView(fixture.bytes);

    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isTrue,
    );
    // "bar" already has a valid ref elsewhere, so it relocates there,
    // freeing the shared ref for "foo" to claim in place.
    expect(
      data.getUint64(fixture.firstSelrefOffset, Endian.little),
      fixture.fooAddress,
    );
    expect(
      data.getUint64(fixture.firstSelrefOffset + 8, Endian.little),
      fixture.barAddress,
    );
  });

  test('rejects repair of a malformed selref shared by fast stubs with no '
      'free fallback ref', () {
    final fixture = _objcMacho(
      sharedMalformedSelref: true,
      sharedSelrefFallbackAvailable: false,
    );
    final original = Uint8List.fromList(fixture.bytes);

    expect(
      () => MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      throwsA(
        isA<XcrossBuildError>().having(
          (error) => error.message,
          'message',
          contains('no safe selref repair'),
        ),
      ),
    );
    expect(fixture.bytes, original);
  });

  test('leaves Objective-C fast stubs unchanged by default', () {
    final fixture = _objcMacho();
    final original = Uint8List.fromList(fixture.bytes);

    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
      ),
      isFalse,
    );
    expect(fixture.bytes, original);
  });

  test('ignores Objective-C data in non-ARM64 Mach-O files', () {
    final fixture = _objcMacho();
    ByteData.sublistView(fixture.bytes).setUint32(4, 0x01000007, Endian.little);
    final original = Uint8List.fromList(fixture.bytes);

    expect(
      MachODylibRewriter.rewriteBytes(
        fixture.bytes,
        dylibName: 'libPlugin.dylib',
        producedDylibNames: const {},
        repairObjCFastStubs: true,
      ),
      isFalse,
    );
    expect(fixture.bytes, original);
  });

  test('rejects load commands outside the declared command bounds', () {
    final bytes = Uint8List(40);
    final data = ByteData.sublistView(bytes);
    data
      ..setUint32(0, 0xfeedfacf, Endian.little)
      ..setUint32(16, 1, Endian.little)
      ..setUint32(20, 8, Endian.little)
      ..setUint32(32, _idDylib, Endian.little)
      ..setUint32(36, 24, Endian.little);

    expect(
      () => MachODylibRewriter.rewriteBytes(
        bytes,
        dylibName: 'libAggregate.dylib',
        producedDylibNames: const {},
      ),
      throwsA(isA<XcrossBuildError>()),
    );
  });
}

Uint8List _macho(List<(int, String)> commands) {
  final encodedNames = [
    for (final command in commands) utf8.encode(command.$2),
  ];
  final commandSizes = [
    for (final name in encodedNames) (24 + name.length + 1 + 7) & ~7,
  ];
  final commandsSize = commandSizes.fold(0, (sum, size) => sum + size);
  final bytes = Uint8List(32 + commandsSize);
  final data = ByteData.sublistView(bytes);
  data
    ..setUint32(0, 0xfeedfacf, Endian.little)
    ..setUint32(16, commands.length, Endian.little)
    ..setUint32(20, commandsSize, Endian.little);

  var offset = 32;
  for (var index = 0; index < commands.length; index++) {
    data
      ..setUint32(offset, commands[index].$1, Endian.little)
      ..setUint32(offset + 4, commandSizes[index], Endian.little)
      ..setUint32(offset + 8, 24, Endian.little);
    bytes.setRange(
      offset + 24,
      offset + 24 + encodedNames[index].length,
      encodedNames[index],
    );
    offset += commandSizes[index];
  }
  return bytes;
}

({
  Uint8List bytes,
  int stubOffset,
  int firstSelrefOffset,
  int fooAddress,
  int barAddress,
})
_objcMacho({
  bool hasMatchingSelref = false,
  bool sharedMalformedSelref = false,
  bool sharedSelrefFallbackAvailable = true,
  bool separateSelrefs = false,
  int chainedMetadata = 0,
}) {
  const textVm = 0x100000000;
  const dataVm = 0x100002000;
  const stubOffset = 0x1000;
  const namesOffset = 0x1040;
  const selrefsOffset = 0x2000;
  const symbolsOffset = 0x2080;
  const stringsOffset = 0x20c0;
  const fooAddress = textVm + namesOffset;
  const barAddress = fooAddress + 4;
  final stubCount = sharedMalformedSelref || separateSelrefs ? 2 : 1;
  final symbolNames = stubCount == 2
      ? [r'_objc_msgSend$foo', r'_objc_msgSend$bar']
      : [r'_objc_msgSend$foo'];
  final stringTable = <int>[0];
  final stringIndexes = <int>[];
  for (final name in symbolNames) {
    stringIndexes.add(stringTable.length);
    stringTable
      ..addAll(utf8.encode(name))
      ..add(0);
  }

  const segmentCommandSize = 72 + 2 * 80;
  const commandSize = segmentCommandSize * 2 + 24;
  final bytes = Uint8List(0x2100);
  final data = ByteData.sublistView(bytes);
  data
    ..setUint32(0, 0xfeedfacf, Endian.little)
    ..setUint32(4, 0x0100000c, Endian.little)
    ..setUint32(12, 6, Endian.little)
    ..setUint32(16, 3, Endian.little)
    ..setUint32(20, commandSize, Endian.little);

  var commandOffset = 32;
  _putSegment(
    bytes,
    commandOffset,
    segment: '__TEXT',
    vmAddress: textVm,
    fileOffset: 0,
    fileSize: 0x2000,
    sections: const [
      ('__objc_stubs', stubOffset, stubOffset, 24),
      ('__objc_methname', namesOffset, namesOffset, 8),
    ],
  );
  commandOffset += segmentCommandSize;
  _putSegment(
    bytes,
    commandOffset,
    segment: '__DATA',
    vmAddress: dataVm,
    fileOffset: 0x2000,
    fileSize: 0x100,
    sections: const [
      ('__objc_selrefs', 0, selrefsOffset, 16),
      ('__unused', 0x10, selrefsOffset + 0x10, 0),
    ],
  );
  commandOffset += segmentCommandSize;
  data
    ..setUint32(commandOffset, 2, Endian.little)
    ..setUint32(commandOffset + 4, 24, Endian.little)
    ..setUint32(commandOffset + 8, symbolsOffset, Endian.little)
    ..setUint32(commandOffset + 12, stubCount, Endian.little)
    ..setUint32(commandOffset + 16, stringsOffset, Endian.little)
    ..setUint32(commandOffset + 20, stringTable.length, Endian.little);

  bytes.setRange(namesOffset, namesOffset + 8, utf8.encode('foo\x00bar\x00'));
  final secondSelrefValue = hasMatchingSelref || separateSelrefs
      ? fooAddress
      : sharedMalformedSelref && !sharedSelrefFallbackAvailable
      ? 0xbaadf00d
      : barAddress;
  data
    ..setUint64(
      selrefsOffset,
      chainedMetadata | (hasMatchingSelref ? barAddress : 0xdeadbeef),
      Endian.little,
    )
    ..setUint64(
      selrefsOffset + 8,
      chainedMetadata | secondSelrefValue,
      Endian.little,
    );
  for (var index = 0; index < stubCount; index++) {
    final address = textVm + stubOffset + index * 12;
    _putStub(
      data,
      stubOffset + index * 12,
      address,
      dataVm + (separateSelrefs ? index * 8 : 0),
    );
    final symbolOffset = symbolsOffset + index * 16;
    data
      ..setUint32(symbolOffset, stringIndexes[index], Endian.little)
      ..setUint8(symbolOffset + 4, 0x0e)
      ..setUint8(symbolOffset + 5, 1)
      ..setUint64(symbolOffset + 8, address, Endian.little);
  }
  bytes.setRange(
    stringsOffset,
    stringsOffset + stringTable.length,
    stringTable,
  );
  return (
    bytes: bytes,
    stubOffset: stubOffset,
    firstSelrefOffset: selrefsOffset,
    fooAddress: fooAddress,
    barAddress: barAddress,
  );
}

void _putSegment(
  Uint8List bytes,
  int offset, {
  required String segment,
  required int vmAddress,
  required int fileOffset,
  required int fileSize,
  required List<(String, int, int, int)> sections,
}) {
  final data = ByteData.sublistView(bytes);
  data
    ..setUint32(offset, 0x19, Endian.little)
    ..setUint32(offset + 4, 72 + sections.length * 80, Endian.little)
    ..setUint64(offset + 24, vmAddress, Endian.little)
    ..setUint64(offset + 32, fileSize, Endian.little)
    ..setUint64(offset + 40, fileOffset, Endian.little)
    ..setUint64(offset + 48, fileSize, Endian.little)
    ..setUint32(offset + 64, sections.length, Endian.little);
  _putName(bytes, offset + 8, segment);
  for (var index = 0; index < sections.length; index++) {
    final section = sections[index];
    final sectionOffset = offset + 72 + index * 80;
    _putName(bytes, sectionOffset, section.$1);
    _putName(bytes, sectionOffset + 16, segment);
    data
      ..setUint64(sectionOffset + 32, vmAddress + section.$2, Endian.little)
      ..setUint64(sectionOffset + 40, section.$4, Endian.little)
      ..setUint32(sectionOffset + 48, section.$3, Endian.little);
  }
}

void _putName(Uint8List bytes, int offset, String name) {
  final encoded = ascii.encode(name);
  bytes.setRange(offset, offset + encoded.length, encoded);
}

void _putStub(ByteData data, int offset, int address, int refAddress) {
  final pageDelta = ((refAddress & ~0xfff) - (address & ~0xfff)) ~/ 0x1000;
  final immediate = pageDelta & 0x1fffff;
  data
    ..setUint32(
      offset,
      0x90000001 | (immediate & 3) << 29 | ((immediate >> 2) & 0x7ffff) << 5,
      Endian.little,
    )
    ..setUint32(
      offset + 4,
      0xf9400021 | ((refAddress & 0xfff) ~/ 8) << 10,
      Endian.little,
    )
    ..setUint32(offset + 8, 0x14000000, Endian.little);
}

List<String> _dylibNames(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final count = data.getUint32(16, Endian.little);
  final names = <String>[];
  var offset = 32;
  for (var index = 0; index < count; index++) {
    final size = data.getUint32(offset + 4, Endian.little);
    final nameOffset = data.getUint32(offset + 8, Endian.little);
    final start = offset + nameOffset;
    var end = start;
    while (bytes[end] != 0) {
      end++;
    }
    names.add(utf8.decode(bytes.sublist(start, end)));
    offset += size;
  }
  return names;
}
