// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/compose/kotlin_native_class_patches.dart';
import 'package:xcross/src/shared/compose/kotlin_native_entries.dart';
import 'package:xcross/src/shared/compose/toolchain/host_manager_patcher.dart';

import 'support/class_file_builder.dart';
import 'support/class_file_inspector.dart';
import 'support/compose_platforms.dart';
import 'support/fake_classes.dart';

// JVM opcode aliases — only where a name clearly aids reading.
@internal
const int iconst1 = 0x04; // ICONST_1
@internal
const int ireturn = 0xAC; // IRETURN
@internal
const int aload0 = 0x2A; // ALOAD_0
@internal
const int invokeVirtual = 0xB6; // INVOKEVIRTUAL
@internal
const int areturn = 0xB0; // ARETURN
@internal
const int vreturn = 0xB1; // RETURN (void)
@internal
const int invokeSpecial = 0xB7; // INVOKESPECIAL

void main() {
  late ComposeTestSession session;
  setUp(() {
    session = createComposeTestSession();
  });
  tearDown(() => session.dispose());
  test(
    'jar patch streams and publishes through selected remapped file paths',
    () {
      final root = Directory.systemTemp.createTempSync('compose-remapped-jar-');
      addTearDown(() => root.deleteSync(recursive: true));
      final files = RemappedComposeFileSystem(root.path);
      final jar = files.file('/virtual-compose/compiler.jar')
        ..createSync(recursive: true)
        ..writeAsBytesSync(
          buildJar({
            hostManagerClassEntry: buildFakeHostManagerClass().toList(),
          }),
        );
      expect(
        KotlinNativeJarPatcher(files).patch('/virtual-compose/compiler.jar'),
        isTrue,
      );
      final archive = ZipDecoder().decodeBytes(jar.readAsBytesSync());
      expect(archive.files.any((entry) => entry.name == jarMarkerPath), isTrue);
      expect(
        files.file('/virtual-compose/compiler.jar.xcross-tmp').existsSync(),
        isFalse,
      );
      expect(
        KotlinNativeJarPatcher(files).patch('/virtual-compose/compiler.jar'),
        isFalse,
      );
    },
  );

  // ── CP parser: Long/Double consume two slots ──────────────────────────────

  group('CP double-slot (Long/Double)', () {
    test('Long entry in CP does not corrupt subsequent index', () {
      // The HostManager fake class has a Long at CP slot 14/15.
      // If the patcher mishandles double-slot entries it throws or fails to
      // find the Methodref at slot 10.  Successful completion is the assertion.
      expect(
        () => patchHostManagerClassBytes(buildFakeHostManagerClass()),
        returnsNormally,
      );
    });

    test('Double entry in CP does not corrupt subsequent index', () {
      expect(
        () => patchHostManagerClassBytes(buildFakeHostManagerClassWithDouble()),
        returnsNormally,
      );
    });

    test('patched class round-trips magic and version unchanged', () {
      final patched = patchHostManagerClassBytes(buildFakeHostManagerClass());
      expect(patched.sublist(0, 4), equals([0xCA, 0xFE, 0xBA, 0xBE]));
      expect(patched[4], equals(0x00)); // minor high
      expect(patched[5], equals(0x00)); // minor low
      expect(patched[6], equals(0x00)); // major high
      expect(patched[7], equals(0x41)); // major 65 = Java 21
    });
  });

  // ── replaceMethodCode: code_length preserved, StackMapTable stripped ──────

  group('patchHostManagerClassBytes bytecode rewriting', () {
    late Uint8List patched;

    setUp(() {
      patched = patchHostManagerClassBytes(buildFakeHostManagerClass());
    });

    test('patched bytes differ from original', () {
      expect(patched, isNot(equals(buildFakeHostManagerClass())));
    });

    test('isEnabled Code has ICONST_1 + IRETURN as last two bytes', () {
      // Original code_length=10, new code is 2 bytes → padded with 8 NOPs.
      final cf = parseForInspection(patched);
      expect(cf.isEnabledCodeBody[8], equals(iconst1)); // ICONST_1
      expect(cf.isEnabledCodeBody[9], equals(ireturn)); // IRETURN
    });

    test('isEnabled Code preserves code_length = 10', () {
      expect(parseForInspection(patched).isEnabledCodeLength, equals(10));
    });

    test('isEnabled Code exception table is emptied', () {
      expect(parseForInspection(patched).isEnabledExceptionCount, equals(0));
    });

    test('isEnabled Code has no StackMapTable inner attribute', () {
      expect(
        parseForInspection(patched).isEnabledInnerAttrNames,
        isNot(contains('StackMapTable')),
      );
    });

    test('getEnabled Code has ALOAD_0 + INVOKEVIRTUAL + ARETURN tail', () {
      // New code is 5 bytes: [ALOAD_0, INVOKEVIRTUAL, hi, lo, ARETURN]
      // padded with 5 NOPs at the front (code_length=10).
      final body = parseForInspection(patched).getEnabledCodeBody;
      expect(body[5], equals(aload0)); // ALOAD_0
      expect(body[6], equals(invokeVirtual)); // INVOKEVIRTUAL
      expect(body[7], equals(0x00)); // Methodref index high byte
      expect(body[8], equals(0x0A)); // Methodref index low byte (= 10)
      expect(body[9], equals(areturn)); // ARETURN
    });
  });

  // ── getTargetValues Methodref index resolution ────────────────────────────

  group('getTargetValues Methodref resolution', () {
    test('resolves Methodref at CP index 10 in fake class', () {
      final patched = patchHostManagerClassBytes(buildFakeHostManagerClass());
      final body = parseForInspection(patched).getEnabledCodeBody;
      final invokeIdx = (body[7] << 8) | body[8];
      expect(invokeIdx, equals(10));
    });

    test('throws StateError when getTargetValues Methodref is missing', () {
      // Class has the right method names but no Methodref for getTargetValues.
      final cpEntries = [
        cpUtf8('Code'), // 1
        cpUtf8('isEnabled'), // 2
        cpUtf8('(Lorg/jetbrains/kotlin/konan/target/KonanTarget;)Z'), // 3
        cpUtf8('getEnabled'), // 4
        cpUtf8('()Ljava/util/List;'), // 5
        cpUtf8('SomeClass'), // 6
        cpClass(6), // 7
        cpUtf8('java/lang/Object'), // 8
        cpClass(8), // 9
      ];
      final body = codeBody(
        maxStack: 1,
        maxLocals: 1,
        code: List<int>.filled(5, 0),
      );
      final raw = Uint8List.fromList([
        ...classFileHeader,
        ...cpSection(cpEntries),
        ...u2(0x0021),
        ...u2(7), // this = SomeClass
        ...u2(9), // super = Object
        ...u2(0), // interfaces
        ...u2(0), // fields
        ...u2(2), // methods
        ...member(nameIdx: 2, descIdx: 3, codeAttrBytes: codeAttr(body)),
        ...member(nameIdx: 4, descIdx: 5, codeAttrBytes: codeAttr(body)),
        ...u2(0), // class attrs
      ]);
      expect(() => patchHostManagerClassBytes(raw), throwsA(isA<StateError>()));
    });
  });

  // ── AppleConfigurablesImpl.getDependencies patch ──────────────────────────
  //
  // KONAN_USE_INTERNAL_SERVER=1 (required for cross-host compilation with no
  // local Xcode) forces AppleConfigurablesImpl.getDependencies() to append
  // the literal targetSysRoot/targetToolchain/additionalToolsDir override
  // VALUES to the dependency list as downloadable dependency names. Dependency
  // Processor then fetches
  // "<basename>.tar.gz" from JetBrains' server, which 404s because those
  // basenames are xcross's local SDK shim paths, not real hosted artifacts.
  // Drop just that InternalServer-only addition; the actual absolute-path
  // resolution used during linking (getAbsoluteTargetSysRoot etc.) already
  // special-cases absolute paths and does not need it. Crucially, keep the
  // leading super.getDependencies() call: that base-class call is what
  // declares the compiler's own LLVM toolchain dependency
  // (KonanPropertiesLoader.getDependencies() resolves llvmHome.<host>'s
  // predefined distribution name), so replacing the whole method body with
  // `emptyList()` (as an earlier version of this patch did) silently drops
  // that declaration and makes DependencyProcessor later throw
  // "<llvm package> not declared as dependency" once the compiler resolves
  // absoluteLlvmHome.

  group('patchAppleConfigurablesImplClassBytes', () {
    test('returns non-null for class with getDependencies', () {
      expect(
        patchAppleConfigurablesImplClassBytes(
          buildFakeAppleConfigurablesImplClass(),
        ),
        isNotNull,
      );
    });

    test('returns null for class without getDependencies', () {
      final cpEntries = [
        cpUtf8('Code'), // 1
        cpUtf8('someOtherMethod'), // 2
        cpUtf8('()V'), // 3
        cpUtf8('Foo'), // 4
        cpClass(4), // 5
        cpUtf8('java/lang/Object'), // 6
        cpClass(6), // 7
      ];
      final body = codeBody(maxStack: 0, maxLocals: 0, code: [vreturn]);
      final raw = Uint8List.fromList([
        ...classFileHeader,
        ...cpSection(cpEntries),
        ...u2(0x0021),
        ...u2(5), // this = Foo
        ...u2(7), // super = Object
        ...u2(0), // interfaces
        ...u2(0), // fields
        ...u2(1), // 1 method
        ...member(nameIdx: 2, descIdx: 3, codeAttrBytes: codeAttr(body)),
        ...u2(0), // class attrs
      ]);
      expect(patchAppleConfigurablesImplClassBytes(raw), isNull);
    });

    test(
      'throws StateError when superclass getDependencies Methodref is missing',
      () {
        final cpEntries = [
          cpUtf8('Code'), // 1
          cpUtf8('getDependencies'), // 2
          cpUtf8('()Ljava/util/List;'), // 3
          cpUtf8('SomeClass'), // 4
          cpClass(4), // 5
          cpUtf8('java/lang/Object'), // 6
          cpClass(6), // 7
        ];
        final body = codeBody(
          maxStack: 1,
          maxLocals: 1,
          code: List<int>.filled(5, 0),
        );
        final raw = Uint8List.fromList([
          ...classFileHeader,
          ...cpSection(cpEntries),
          ...u2(0x0021),
          ...u2(5), // this = SomeClass
          ...u2(7), // super = Object
          ...u2(0), // interfaces
          ...u2(0), // fields
          ...u2(1), // methods
          ...member(nameIdx: 2, descIdx: 3, codeAttrBytes: codeAttr(body)),
          ...u2(0), // class attrs
        ]);
        expect(
          () => patchAppleConfigurablesImplClassBytes(raw),
          throwsA(isA<StateError>()),
        );
      },
    );

    test('patched method code ends with ARETURN (0xB0)', () {
      final patched = patchAppleConfigurablesImplClassBytes(
        buildFakeAppleConfigurablesImplClass(),
      )!;
      expect(findLastCodeByte(patched), equals(areturn));
    });

    test(
      'patched getDependencies body invokes super.getDependencies then returns',
      () {
        final patched = patchAppleConfigurablesImplClassBytes(
          buildFakeAppleConfigurablesImplClass(),
        )!;
        // New code is 5 bytes: [ALOAD_0, INVOKESPECIAL, hi, lo, ARETURN],
        // padded with 7 NOPs at the front (original code_length=12).
        final body = lastMethodCodeBody(patched);
        expect(body[7], equals(aload0));
        expect(body[8], equals(invokeSpecial));
        expect(body[9], equals(0x00)); // Methodref index high byte
        expect(body[10], equals(0x0F)); // Methodref index low byte (= 15)
        expect(body[11], equals(areturn));
      },
    );
  });

  // ── ObjCExport patch ──────────────────────────────────────────────────────

  group('patchObjCExportClassBytes', () {
    test('returns non-null for class with target method', () {
      expect(patchObjCExportClassBytes(buildFakeObjCExportClass()), isNotNull);
    });

    test('returns null for class without target method', () {
      final cpEntries = [
        cpUtf8('Code'), // 1
        cpUtf8('someOtherMethod'), // 2
        cpUtf8('()V'), // 3
        cpUtf8('Foo'), // 4
        cpClass(4), // 5
        cpUtf8('java/lang/Object'), // 6
        cpClass(6), // 7
      ];
      final body = codeBody(maxStack: 0, maxLocals: 0, code: [vreturn]);
      final raw = Uint8List.fromList([
        ...classFileHeader,
        ...cpSection(cpEntries),
        ...u2(0x0021),
        ...u2(5), // this = Foo
        ...u2(7), // super = Object
        ...u2(0), // interfaces
        ...u2(0), // fields
        ...u2(1), // 1 method
        ...member(nameIdx: 2, descIdx: 3, codeAttrBytes: codeAttr(body)),
        ...u2(0), // class attrs
      ]);
      expect(patchObjCExportClassBytes(raw), isNull);
    });

    test('patched method code ends with RETURN (0xB1)', () {
      // code_length=5, new code=[RETURN] → last byte of the code array is 0xB1.
      final patched = patchObjCExportClassBytes(buildFakeObjCExportClass())!;
      expect(findLastCodeByte(patched), equals(vreturn));
    });
  });

  // ── JAR-level patch (in-memory) ───────────────────────────────────────────

  group('patchKotlinNativeJar', () {
    late Directory tmpDir;

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('patcher_test_');
    });

    tearDown(() async {
      await tmpDir.delete(recursive: true);
    });

    test('returns false when marker already present', () async {
      final jar = File('${tmpDir.path}/test.jar');
      await jar.writeAsBytes(
        buildJar({
          jarMarkerPath: [112, 97, 116, 99, 104, 101, 100, 10],
          hostManagerClassEntry: buildFakeHostManagerClass().toList(),
        }),
      );
      expect(
        KotlinNativeJarPatcher(
          session.fixtureRunner.host.fileSystem,
        ).patch(jar.path),
        isFalse,
      );
    });

    test('returns false when no patchable classes in JAR', () async {
      final jar = File('${tmpDir.path}/test.jar');
      await jar.writeAsBytes(
        buildJar({
          'some/other/Class.class': [0xCA, 0xFE, 0xBA, 0xBE],
        }),
      );
      expect(
        KotlinNativeJarPatcher(
          session.fixtureRunner.host.fileSystem,
        ).patch(jar.path),
        isFalse,
      );
    });

    test(
      testOn: '!windows',
      'rejects duplicate archive entries before patching',
      () async {
        final jar = File('${tmpDir.path}/test.jar');
        final archive = Archive()
          ..addFile(ArchiveFile('dup/A.class', 1, [0]))
          ..addFile(ArchiveFile('dup/B.class', 1, [1]));
        final bytes = ZipEncoder().encode(archive);
        final from = 'dup/B.class'.codeUnits;
        final to = 'dup/A.class'.codeUnits;
        for (var i = 0; i <= bytes.length - from.length; i++) {
          var matches = true;
          for (var j = 0; j < from.length; j++) {
            if (bytes[i + j] != from[j]) {
              matches = false;
              break;
            }
          }
          if (matches) {
            bytes.setRange(i, i + to.length, to);
          }
        }
        await jar.writeAsBytes(bytes);

        expect(
          () => KotlinNativeJarPatcher(
            session.fixtureRunner.host.fileSystem,
          ).patch(jar.path),
          throwsA(isA<StateError>()),
        );
      },
    );

    test(
      testOn: '!windows',

      'ignores central-directory signature bytes in normal entry payload',
      () async {
        final jar = File('${tmpDir.path}/test.jar');
        final payload = <int>[
          0x50,
          0x4B,
          0x01,
          0x02,
          ...List<int>.filled(24, 0),
          ...u2('normal.bin'.length),
          ...u2(0),
          ...u2(0),
          ...List<int>.filled(12, 0),
          ...'normal.bin'.codeUnits,
        ];
        await jar.writeAsBytes(
          buildJar({
            'normal.bin': payload,
            hostManagerClassEntry: buildFakeHostManagerClass().toList(),
          }),
        );

        expect(
          KotlinNativeJarPatcher(
            session.fixtureRunner.host.fileSystem,
          ).patch(jar.path),
          isTrue,
        );
      },
    );

    test('unmodified entries preserve decoded payload and metadata', () async {
      final jar = File('${tmpDir.path}/test.jar');
      final payload = [9, 8, 7, 6, 5];
      final manifest =
          ArchiveFile('META-INF/MANIFEST.MF', payload.length, payload)
            ..mode = 0x1ed
            ..lastModTime = 0x5A4884C0
            ..comment = 'keep metadata';
      final archive = Archive()
        ..addFile(
          ArchiveFile(
            hostManagerClassEntry,
            buildFakeHostManagerClass().length,
            buildFakeHostManagerClass(),
          ),
        )
        ..addFile(manifest);
      await jar.writeAsBytes(ZipEncoder().encode(archive));
      final original = ZipDecoder().decodeBytes(await jar.readAsBytes());
      final originalManifest = original.files.firstWhere(
        (f) => f.name == 'META-INF/MANIFEST.MF',
      );

      KotlinNativeJarPatcher(
        session.fixtureRunner.host.fileSystem,
      ).patch(jar.path);

      final updated = ZipDecoder().decodeBytes(await jar.readAsBytes());
      final updatedManifest = updated.files.firstWhere(
        (f) => f.name == 'META-INF/MANIFEST.MF',
      );
      expect((updatedManifest.content as List).toList(), equals(payload));
      expect(updatedManifest.mode, equals(originalManifest.mode));
      expect(updatedManifest.lastModTime, equals(originalManifest.lastModTime));
      expect(updatedManifest.comment, equals(originalManifest.comment));
    });

    test(
      testOn: '!windows',
      'returns true and adds marker when HostManager present',
      () async {
        final jar = File('${tmpDir.path}/test.jar');
        await jar.writeAsBytes(
          buildJar({
            hostManagerClassEntry: buildFakeHostManagerClass().toList(),
            'other/Entry.class': [1, 2, 3, 4],
          }),
        );

        expect(
          KotlinNativeJarPatcher(
            session.fixtureRunner.host.fileSystem,
          ).patch(jar.path),
          isTrue,
        );

        final updated = ZipDecoder().decodeBytes(await jar.readAsBytes());
        expect(
          updated.files.map((f) => f.name).toSet(),
          contains(jarMarkerPath),
        );
      },
    );

    test(
      testOn: '!windows',
      'is idempotent: second call returns false',
      () async {
        final jar = File('${tmpDir.path}/test.jar');
        await jar.writeAsBytes(
          buildJar({
            hostManagerClassEntry: buildFakeHostManagerClass().toList(),
          }),
        );

        expect(
          KotlinNativeJarPatcher(
            session.fixtureRunner.host.fileSystem,
          ).patch(jar.path),
          isTrue,
        );
        expect(
          KotlinNativeJarPatcher(
            session.fixtureRunner.host.fileSystem,
          ).patch(jar.path),
          isFalse,
        );
      },
    );

    test('returns false for non-existent file', () {
      expect(
        KotlinNativeJarPatcher(
          session.fixtureRunner.host.fileSystem,
        ).patch('${tmpDir.path}/missing.jar'),
        isFalse,
      );
    });

    test('non-patchable entries are copied unchanged', () async {
      final jar = File('${tmpDir.path}/test.jar');
      final payload = [9, 8, 7, 6, 5];
      await jar.writeAsBytes(
        buildJar({
          hostManagerClassEntry: buildFakeHostManagerClass().toList(),
          'META-INF/MANIFEST.MF': payload,
        }),
      );

      KotlinNativeJarPatcher(
        session.fixtureRunner.host.fileSystem,
      ).patch(jar.path);

      final updated = ZipDecoder().decodeBytes(await jar.readAsBytes());
      final manifest = updated.files.firstWhere(
        (f) => f.name == 'META-INF/MANIFEST.MF',
      );
      expect((manifest.content as List).toList(), equals(payload));
    });

    test(
      testOn: '!windows',

      'patches AppleConfigurablesImpl when present alongside HostManager',
      () async {
        final jar = File('${tmpDir.path}/test.jar');
        await jar.writeAsBytes(
          buildJar({
            hostManagerClassEntry: buildFakeHostManagerClass().toList(),
            appleConfigurablesImplClassEntry:
                buildFakeAppleConfigurablesImplClass().toList(),
          }),
        );

        expect(
          KotlinNativeJarPatcher(
            session.fixtureRunner.host.fileSystem,
          ).patch(jar.path),
          isTrue,
        );

        final updated = ZipDecoder().decodeBytes(await jar.readAsBytes());
        final patchedEntry = updated.files.firstWhere(
          (f) => f.name == appleConfigurablesImplClassEntry,
        );
        final patchedBytes = Uint8List.fromList(
          (patchedEntry.content as List).cast<int>(),
        );
        expect(findLastCodeByte(patchedBytes), equals(areturn));
      },
    );

    test(
      testOn: '!windows',

      'patches AppleConfigurablesImpl alone even without HostManager/ObjCExport',
      () async {
        final jar = File('${tmpDir.path}/test.jar');
        await jar.writeAsBytes(
          buildJar({
            appleConfigurablesImplClassEntry:
                buildFakeAppleConfigurablesImplClass().toList(),
          }),
        );

        expect(
          KotlinNativeJarPatcher(
            session.fixtureRunner.host.fileSystem,
          ).patch(jar.path),
          isTrue,
        );
      },
    );
  });
}
